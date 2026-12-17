import Foundation
import CoreImage

/// A bounded set of native equivalents for image effects. Only the resolved
/// numbers survive decoding. Scene-supplied shader names never reach Core Image.
struct SceneFilter: Sendable {
    private typealias RGB = SIMD3<Double>
    private enum Operation: Sendable {
        case blur(Double, Double, RGB)
        case bloom(Double, Double, Double, RGB)
        case multiply(RGB, Double)
        case controls(Double, Double, Double)
        case sharpen(Double), hue(Double), exposure(Double), gamma(Double)
        case vignette(Double, Double), sepia(Double), invert, pixelate(Double)
    }

    private let operation: Operation
    private let mix: Double
    var mask: CGImage?

    init?(name: String, parameters: [String: Any], value: (Any?) -> Any?) {
        guard name.utf8.count <= 1024 else { return nil }
        var path = name.lowercased().split { $0 == "/" || $0 == "\\" }
        if path.last == "effect.json" { path.removeLast() }
        guard let last = path.last else { return nil }
        let key = last.split(separator: ".").first?.filter(\.isLetter) ?? ""
        var inputs = [String: Any]()
        for (k, v) in parameters.prefix(128) where k.utf8.count <= 80 {
            inputs[k.lowercased().filter(\.isLetter)] = v
        }
        func vector(_ names: [String]) -> [Double]? {
            for name in names {
                guard let raw = inputs[name] ?? inputs["g" + name], let x = value(raw) else { continue }
                let numbers: [Double]
                if let scalar = x as? NSNumber {
                    numbers = [scalar.doubleValue]
                } else if let text = x as? String, text.utf8.count <= 256 {
                    let parts = text.split { $0.isWhitespace || $0 == "," }
                    guard parts.count <= 4 else { continue }
                    numbers = parts.compactMap { Double($0) }
                    guard numbers.count == parts.count else { continue }
                } else if let array = x as? [Any], array.count <= 4 {
                    numbers = array.compactMap { (value($0) as? NSNumber)?.doubleValue }
                    guard numbers.count == array.count else { continue }
                } else { continue }
                if !numbers.isEmpty, numbers.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }) { return numbers }
            }
            return nil
        }
        func scalar(_ names: [String], _ fallback: Double, _ range: ClosedRange<Double> = 0...1) -> Double {
            min(range.upperBound, max(range.lowerBound, vector(names)?.first ?? fallback))
        }
        func color(_ names: [String]) -> RGB {
            guard let c = vector(names), c.count >= 3 else { return RGB(repeating: 1) }
            return RGB(c.prefix(3).map { min(4, max(0, $0)) })
        }
        mix = scalar(["compositealpha", "mix", "blendamount"], 1)
        switch key {
        case "blur", "blurgaussian", "gaussianblur", "blurprecise", "blurprecisegaussian", "preciseblur":
            // The standard effect runs its Gaussian passes at quarter resolution.
            let unit: Double = key.contains("precise") ? 1.5 : 6
            let scale = vector(["scale", "blurscale", "strength", "amount"]) ?? [1]
            let x = scalar(["radius", "blurradius"], unit * abs(scale[0]), 0...40)
            let y = scalar(["radius", "blurradius"], unit * abs(scale.dropFirst().first ?? scale[0]), 0...40)
            operation = .blur(x, y, color(["compositecolor"]))
        case "bloom", "glow":
            operation = .bloom(scalar(["radius", "bloomradius", "size"], 12, 0...48),
                               scalar(["bloomstrength", "strength", "intensity", "amount"], 1, 0...4),
                               scalar(["bloomthreshold", "threshold"], 0.6),
                               color(["bloomtint", "tint", "color"]))
        case "opacity", "alpha":
            operation = .multiply(RGB(repeating: 1), scalar(["alpha", "opacity", "amount"], 1))
        case "tint", "colorize", "colourize", "colortint", "colorblend":
            let rgb = color(["color", "tint", "tintcolor", "blendcolor", "compositecolor"])
            operation = .multiply(1 + (rgb - 1) * scalar(["strength", "intensity", "amount", "alpha"], 1), 1)
        case "coloradjustment", "coloradjustments", "colorcorrection", "brightnesscontrast",
             "brightness", "contrast", "saturation":
            operation = .controls(scalar(["brightness", "brightnessadjust"], 0, -1...1),
                                  scalar(["contrast"], 1, 0...4), scalar(["saturation"], 1, 0...4))
        case "grayscale", "greyscale", "blackwhite", "blackandwhite", "desaturate":
            operation = .controls(0, 1, 1 - scalar(["strength", "amount", "intensity"], 1))
        case "sharpen", "sharpness":
            operation = .sharpen(scalar(["sharpness", "strength", "amount", "intensity"], 0.5, 0...2))
        case "hue", "hueshift", "huerotate":
            operation = .hue(scalar(["angle", "hue", "hueshift"], 0, -360...360) * .pi / 180)
        case "exposure": operation = .exposure(scalar(["exposure", "ev", "amount"], 0, -5...5))
        case "gamma": operation = .gamma(scalar(["gamma", "power"], 1, 0.1...4))
        case "vignette":
            operation = .vignette(scalar(["intensity", "strength", "amount"], 0.8, 0...2),
                                   scalar(["radius", "size"], 0.75, 0...2))
        case "sepia": operation = .sepia(scalar(["intensity", "strength", "amount"], 1))
        case "invert", "invertcolors", "negative": operation = .invert
        case "pixelate", "pixellate", "pixelation", "pixelart":
            operation = .pixelate(scalar(["pixelsize", "scale", "size"], 8, 1...128))
        default: return nil
        }
    }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])

    private static func valid(_ image: CGImage) -> Bool {
        (1...8192).contains(image.width) && (1...8192).contains(image.height) &&
            image.width * image.height <= 24 * 1024 * 1024
    }

    static func alphaMask(_ image: CGImage, vector: Bool = false) -> CGImage? {
        guard valid(image), !Task.isCancelled else { return nil }
        // In a two-component displacement map, neutral gray means no
        // motion. Convert distance from that neutral vector to coverage.
        if vector {
            let w = image.width, h = image.height
            guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let buffer = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            for i in stride(from: 0, to: w * h * 4, by: 4) {
                let x = abs(2 * Int(buffer[i]) - 255)
                let y = abs(2 * Int(buffer[i+1]) - 255)
                let coverage = UInt8(min(255, max(0, max(x, y) - 1) * 2))
                buffer[i] = coverage
                buffer[i+1] = coverage
                buffer[i+2] = coverage
                buffer[i+3] = coverage
            }
            return bitmap.makeImage()
        }
        let source = CIImage(cgImage: image)
        return context.createCGImage(source.applyingFilter("CIMaskToAlpha"), from: source.extent,
                                     format: .RGBA8, colorSpace: space, deferred: false)
    }

    /// Build a single lazy filter chain and materialize it once per layer.
    static func apply(_ filters: [SceneFilter], to image: CGImage) -> CGImage {
        guard !filters.isEmpty, valid(image) else { return image }
        return autoreleasepool {
            let source = CIImage(cgImage: image)
            let bounds = source.extent
            var result = source
            for filter in filters.prefix(12) where filter.mix > 0 {
                if Task.isCancelled { return image }
                var next = filter.process(result).cropped(to: bounds)
                if filter.mix < 1 {
                    next = result.applyingFilter("CIDissolveTransition", parameters: [
                        kCIInputTargetImageKey: next, kCIInputTimeKey: filter.mix])
                }
                if let mask = filter.mask {
                    guard valid(mask) else { continue }
                    let weight = CIImage(cgImage: mask).transformed(by: .init(
                        scaleX: bounds.width / CGFloat(mask.width), y: bounds.height / CGFloat(mask.height)))
                    next = next.applyingFilter("CIBlendWithMask", parameters: [
                        kCIInputBackgroundImageKey: result, kCIInputMaskImageKey: weight])
                }
                result = next.cropped(to: bounds)
            }
            guard result !== source, !Task.isCancelled else { return image }
            return context.createCGImage(result, from: bounds, format: .RGBA8, colorSpace: space, deferred: false) ?? image
        }
    }

    private func process(_ image: CIImage) -> CIImage {
        func multiply(_ input: CIImage, rgb: RGB, alpha: CIVector, bias: Double = 0) -> CIImage {
            input.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: rgb.x, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: rgb.y, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: rgb.z, w: 0),
                "inputAVector": alpha, "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: bias)])
        }
        switch operation {
        case let .blur(x, y, tint):
            let radius = max(x, y)
            guard radius > 0 else { return image }
            let source = image.clampedToExtent()
            let blurred: CIImage
            if abs(x - y) < 0.1 {
                blurred = source.applyingGaussianBlur(sigma: radius)
            } else if min(x, y) < 0.1 {
                blurred = source.applyingFilter("CIMotionBlur", parameters: [
                    kCIInputRadiusKey: radius, kCIInputAngleKey: x > y ? 0 : Double.pi / 2])
            } else {
                // Shrink the axis with the larger radius before an isotropic pass.
                let sigma = min(x, y)
                let transform = CGAffineTransform(scaleX: sigma / x, y: sigma / y)
                blurred = source.transformed(by: transform).applyingGaussianBlur(sigma: sigma)
                    .transformed(by: transform.inverted())
            }
            if tint == RGB(repeating: 1) { return blurred }
            return multiply(blurred, rgb: tint, alpha: CIVector(x: 0, y: 0, z: 0, w: 1))
        case let .bloom(radius, strength, threshold, tint):
            guard strength > 0, threshold < 1 else { return image }
            let gain = 1 / max(0.01, 1 - threshold)
            let luma = CIVector(x: 0.2126 * gain, y: 0.7152 * gain, z: 0.0722 * gain, w: 1)
            let highlights = multiply(image, rgb: tint * strength, alpha: luma, bias: -1 - threshold * gain)
                .applyingFilter("CIColorClamp").clampedToExtent().applyingGaussianBlur(sigma: radius)
            return highlights.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        case let .multiply(rgb, alpha):
            return multiply(image, rgb: rgb, alpha: CIVector(x: 0, y: 0, z: 0, w: alpha))
        case let .controls(brightness, contrast, saturation):
            return image.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: brightness,
                kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation])
        case let .vignette(intensity, radius):
            return image.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: intensity, kCIInputRadiusKey: radius])
        case let .sharpen(n): return image.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: n])
        case let .hue(n): return image.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: n])
        case let .exposure(n): return image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: n])
        case let .gamma(n): return image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": n])
        case let .sepia(n): return image.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: n])
        case .invert: return image.applyingFilter("CIColorInvert")
        case let .pixelate(n):
            return image.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: n, kCIInputCenterKey: CIVector(x: image.extent.midX, y: image.extent.midY)])
        }
    }
}
