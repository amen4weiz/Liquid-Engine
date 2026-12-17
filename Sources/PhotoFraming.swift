import AppKit
import CoreImage
import ImageIO

enum NotchShading {
    static let stops: [(location: CGFloat, opacity: Double)] = [
        (0, 1), (0.25, 1), (0.48, 0.54), (0.74, 0.13), (1, 0)
    ]

    @MainActor static func heightFraction(for screen: NSScreen) -> CGFloat {
        guard screen.frame.height > 0 else { return 0 }
        return max(0, min(1, screen.safeAreaInsets.top * 4 / screen.frame.height))
    }
}

// Both the SwiftUI editor and the desktop use top-left coordinates, with
// clockwise angles in degrees. Only the final AppKit transform changes axes.
struct PhotoLayout: Equatable, Sendable {
    let size: CGSize
    let center: CGPoint
    let rotation: Double

    // Unflipped AppKit and Core Image use the lower-left corner as origin.
    func transform(in viewport: CGSize) -> CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: viewport.height - center.y)
            .rotated(by: -rotation * .pi / 180)
            .translatedBy(x: -size.width / 2, y: -size.height / 2)
    }
}

struct PhotoFraming: Codable, Equatable, Sendable {
    var rotation: Double = 0
    var zoom: Double = 1
    var offsetX: Double = 0
    var offsetY: Double = 0
    var upscale: Bool = false
    var neural: Bool? = nil

    var normalized: Self {
        Self(rotation: rotation.isFinite ? rotation.truncatingRemainder(dividingBy: 360) : 0,
             zoom: zoom.isFinite ? min(8, max(1, zoom)) : 1,
             offsetX: offsetX.isFinite ? max(-1e6, min(1e6, offsetX)) : 0,
             offsetY: offsetY.isFinite ? max(-1e6, min(1e6, offsetY)) : 0,
             upscale: upscale, neural: neural)
    }

    func clamped(image: CGSize, viewport: CGSize) -> Self {
        let placement = layout(image: image, viewport: viewport)
        var result = normalized
        if placement.size.width > 0, placement.size.height > 0 {
            result.offsetX = (placement.center.x - viewport.width / 2) / viewport.width
            result.offsetY = (placement.center.y - viewport.height / 2) / viewport.height
        }
        return result
    }

    func layout(image: CGSize, viewport: CGSize) -> PhotoLayout {
        guard [image.width, image.height, viewport.width, viewport.height].allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return PhotoLayout(size: .zero, center: .zero, rotation: 0)
        }
        let value = normalized
        let radians = value.rotation * .pi / 180
        let c = abs(cos(radians)) < 1e-12 ? 0 : cos(radians)
        let s = abs(sin(radians)) < 1e-12 ? 0 : sin(radians)
        // Rotate the viewport into the image's own coordinate system. Fitting
        // the rotated *image's* bounding box instead would leave empty corners.
        let w = viewport.width * abs(c) + viewport.height * abs(s)
        let h = viewport.height * abs(c) + viewport.width * abs(s)
        let factor = max(w / image.width, h / image.height) * value.zoom
        let size = CGSize(width: image.width * factor, height: image.height * factor)
        let dx = value.offsetX * viewport.width
        let dy = value.offsetY * viewport.height
        let maxX = max(0, (size.width - w) / 2)
        let maxY = max(0, (size.height - h) / 2)
        let x = min(maxX, max(-maxX, dx * c + dy * s))
        let y = min(maxY, max(-maxY, dy * c - dx * s))
        let center = CGPoint(x: viewport.width / 2 + x * c - y * s,
                             y: viewport.height / 2 + x * s + y * c)
        return PhotoLayout(size: size, center: center, rotation: value.rotation)
    }

    static func preview(_ url: URL, maxPixelSize: Int = 2048) async throws -> CGImage {
        try await PhotoProcessor.shared.decode(url, limit: maxPixelSize)
    }

    static func blurredBackdrop(_ source: CGImage) async throws -> CGImage {
        try await PhotoProcessor.shared.blurredBackdrop(source)
    }

    func neuralEnhanced(_ source: CGImage, viewport: CGSize) async throws -> CGImage? {
        try await PhotoProcessor.shared.neuralEnhanced(source, framing: self, viewport: viewport)
    }

    func enhanced(_ source: CGImage, viewport: CGSize) async throws -> CGImage? {
        guard upscale else { return nil }
        return try await PhotoProcessor.shared.enhance(source, framing: self, viewport: viewport)
    }
}

// Serialize expensive still-image work away from the main actor. Only one
// decode or resize can consume temporary memory at a time, across displays.
private actor PhotoProcessor {
    static let shared = PhotoProcessor()
    private lazy var context = CIContext(options: [.cacheIntermediates: false])

    private struct Failure: LocalizedError {
        var errorDescription: String? { L("Фото не удалось открыть. Проверьте формат и целостность файла.") }
    }

    func decode(_ url: URL, limit: Int) throws -> CGImage {
        try Task.checkCancellation()
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 131_072, h <= 131_072 else { throw Failure() }
        // Downsample during decoding and respect embedded camera orientation.
        // Cap the retained source to 24 MP, even for large panoramas.
        let ratio = min(1, sqrt(24_000_000 / (Double(w) * Double(h))))
        let side = min(8192, max(1, limit), max(1, Int(Double(max(w, h)) * ratio)))
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side
        ] as CFDictionary) else { throw Failure() }
        try Task.checkCancellation()
        return image
    }

    // Keep the original sharp. A single small, opaque backdrop can be shared
    // between screens of different shapes and reused on resolution changes.
    func blurredBackdrop(_ source: CGImage) throws -> CGImage {
        try Task.checkCancellation()
        let scale = min(1, 384 / Double(max(source.width, source.height)))
        let w = max(1, Int((Double(source.width) * scale).rounded()))
        let h = max(1, Int((Double(source.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure() }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        bitmap.setFillColor(CGColor(gray: 0.07, alpha: 1))
        bitmap.fill(bounds)
        bitmap.interpolationQuality = .medium
        bitmap.setAlpha(0.7)
        bitmap.draw(source, in: bounds)
        guard let small = bitmap.makeImage() else { throw Failure() }
        try Task.checkCancellation()
        let radius = max(2, Double(min(w, h)) * 0.075)
        let image = CIImage(cgImage: small).clampedToExtent()
            .applyingGaussianBlur(sigma: radius).cropped(to: bounds)
        let result = context.createCGImage(image, from: bounds, format: .RGBA8, colorSpace: space, deferred: false)
        try Task.checkCancellation()
        return result ?? small
    }

    func neuralEnhanced(_ source: CGImage, framing: PhotoFraming, viewport: CGSize) throws -> CGImage? {
        try Task.checkCancellation()
        return try NeuralUpscale.render(source, framing: framing, viewport: viewport, context: context)
    }

    func enhance(_ source: CGImage, framing: PhotoFraming, viewport target: CGSize) throws -> CGImage? {
        try Task.checkCancellation()
        let viewport = CGSize(width: target.width.rounded(), height: target.height.rounded())
        guard viewport.width > 0, viewport.height > 0, viewport.width <= 8192, viewport.height <= 8192,
              viewport.width * viewport.height <= 34_000_000 else { return nil }
        let image = CGSize(width: source.width, height: source.height)
        let placement = framing.layout(image: image, viewport: viewport)
        let scale = placement.size.width / image.width
        guard scale > 1.001 else { return nil }
        // Keep the pipeline lazy. A large crop at 8x zoom must render only
        // the visible screen pixels, never the entire scaled panorama.
        let sharpness = min(0.34, (scale - 1) * 0.3)
        let result = CIImage(cgImage: source).clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            .applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: sharpness])
            .transformed(by: placement.transform(in: viewport))
            .cropped(to: CGRect(origin: .zero, size: viewport))
        try Task.checkCancellation()
        defer { context.clearCaches() }
        let color = source.colorSpace?.model == .rgb ? source.colorSpace : CGColorSpace(name: CGColorSpace.sRGB)
        guard let color,
              let surface = CGContext(data: nil, width: Int(viewport.width), height: Int(viewport.height),
                                    bitsPerComponent: 8, bytesPerRow: 0, space: color,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = surface.data else { return nil }
        // Bound temporary filter textures even on 6K displays, and let a new
        // selection cancel the old render before the next tile.
        let tile = 1024
        for y in stride(from: 0, to: surface.height, by: tile) {
            for x in stride(from: 0, to: surface.width, by: tile) {
                try Task.checkCancellation()
                let area = CGRect(x: x, y: y, width: min(tile, surface.width - x), height: min(tile, surface.height - y))
                // CI rectangles count up from the bottom. Bitmap rows run down from the top.
                let firstRow = surface.height - Int(area.maxY)
                let address = data.advanced(by: firstRow * surface.bytesPerRow + x * 4)
                context.render(result, toBitmap: address, rowBytes: surface.bytesPerRow, bounds: area,
                               format: .RGBA8, colorSpace: color)
            }
        }
        try Task.checkCancellation()
        return surface.makeImage()
    }
}
