import AppKit
import QuartzCore

struct WeatherDetail: Codable, Equatable, Sendable {
    var style: SnowStyle = .flakes
    var opacity = 1.0
    var depth = 1.0
    var swirl = 1.0
    var dropLength = 1.0
    var flicker = 0.8
    var flight = 1.0

    var normalized: Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double = 1) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        return Self(style: style, opacity: clamp(opacity, 0...1), depth: clamp(depth, 0...1.5),
                    swirl: clamp(swirl, 0...2), dropLength: clamp(dropLength, 0.25...2.5),
                    flicker: clamp(flicker, 0...1, 0.8), flight: clamp(flight, 0...2))
    }

    func drift(wind: CGFloat) -> CGFloat {
        wind * (style == .blizzard ? 1.35 : 0.72)
    }
}

struct WeatherSettings: Codable, Equatable, Sendable {
    var wind = 0.0
    var tempo = 1.0
    var size = 1.0
    // Older per-wallpaper settings had only wind, tempo and size.
    var custom: WeatherDetail?
    var tint: StudioColor? = nil
    var seed: UInt32? = nil
    var detail: WeatherDetail {
        get { custom ?? .init() }
        set { custom = newValue == .init() ? nil : newValue }
    }

    var normalized: Self {
        Self(wind: wind.isFinite ? min(1, max(-1, wind)) : 0,
             tempo: tempo.isFinite ? min(2, max(0.25, tempo)) : 1,
             size: size.isFinite ? min(2, max(0.5, size)) : 1, custom: custom?.normalized,
             tint: tint?.normalized, seed: seed)
    }
}

// One compositor timeline, deterministic paths in viewport units. The same
// particles occupy the same plane on the desktop and in the scaled editor.
// No timer, per-frame Swift callback, full-screen texture or CPU simulation.
@MainActor
final class WeatherField {
    let root = CALayer()
    private let mode: Ambience
    private let options: WeatherSettings
    private let bounds: CGSize
    private let limit: Int
    private let frameRate: CAFrameRateRange
    private typealias Sprite = (layer: CALayer, original: CGImage)
    private var sprites = [Sprite]()
    private var tint: StudioColor?
    private var textures = [ObjectIdentifier: CGImage]()
    private var powder = [CAEmitterLayer]()

    init(mode: Ambience, size: CGSize, options: WeatherSettings) {
        self.mode = mode
        frameRate = GraphicsSettings.rate(automatic: mode == .rain ? 60 : 30)
        self.options = options.normalized
        tint = self.options.tint
        self.bounds = size
        let capacity = switch mode {
        case .rain: 295
        case .snow: options.detail.style == .calm ? 84 : options.detail.style == .flakes ? 184 : 270
        case .fireflies: 72
        case .stars: 196
        default: 0
        }
        limit = Int(Double(capacity) * min(1.35, max(0.7, size.width / max(1, size.height) / 1.6)))
        root.name = "Weather.\(mode.rawValue)"
        root.frame = CGRect(origin: .zero, size: size)
        root.masksToBounds = true
        root.opacity = Float(self.options.detail.opacity)
        root.zPosition = 1
        if mode == .snow {
            let emitter = SnowEmitter(size: size, settings: self.options)
            for i in 0..<3 {
                let plane = emitter.createBaseLayer(plane: i, powder: Self.flake, rate: frameRate)
                powder.append(plane)
                root.addSublayer(plane)
            }
        }
        root.beginTime = CACurrentMediaTime()
    }

    func setDensity(_ intensity: Double) {
        let strength = intensity.isFinite ? max(0, min(1, intensity)) : 0
        for plane in powder { plane.birthRate = Float(strength) }
        let count = Int((Double(limit) * strength).rounded(.up))
        while sprites.count > count { sprites.removeLast().layer.removeFromSuperlayer() }
        while sprites.count < count {
            let sprite = make(index: sprites.count)
            root.addSublayer(sprite.layer)
            sprites.append(sprite)
        }
    }

    func setTint(_ value: StudioColor?) {
        let color = value?.normalized
        guard tint != color else { return }
        tint = color
        textures.removeAll(keepingCapacity: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for plane in powder { SnowEmitter.setTint(color, on: plane) }
        for sprite in sprites { sprite.layer.contents = texture(for: sprite.original) }
        CATransaction.commit()
    }

    // Recolour each small texture once, irrespective of how many sprites use
    // it. Keep the original alpha profile, crystal facets and bright glow core.
    private func texture(for source: CGImage) -> CGImage {
        guard let tint else { return source }
        let key = ObjectIdentifier(source)
        if let texture = textures[key] { return texture }
        let width = source.width, height = source.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return source }
        canvas.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        let r = Int((tint.red * 255).rounded()), g = Int((tint.green * 255).rounded())
        let b = Int((tint.blue * 255).rounded())
        let firefly = mode == .fireflies
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            let light = Int(max(pixels[i], pixels[i + 1], pixels[i + 2]))
            let core = firefly ? max(0, light - 100) : 0
            let energy = light - core
            pixels[i] = UInt8(core + (energy * r + 127) / 255)
            pixels[i + 1] = UInt8(core + (energy * g + 127) / 255)
            pixels[i + 2] = UInt8(core + (energy * b + 127) / 255)
        }
        let result = canvas.makeImage() ?? source
        textures[key] = result
        return result
    }

    private func make(index: Int) -> Sprite {
        var seed = UInt64(index + 124) &* 0x9e3779b97f4a7c15
        if let variant = options.seed { seed ^= (UInt64(variant) + 1) &* 0xd6e8feb86659fd93 }
        func sample() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 40) / CGFloat(1 << 24)
        }
        let w = bounds.width, h = bounds.height
        let unit = min(w, h) / 960
        let layer = CALayer()
        let detail = options.detail
        let z = min(1.0, max(0.0, 0.4 + (pow(sample(), 1.75) - 0.4) * detail.depth))
        var rotation: CABasicAnimation?
        let phase = sample() * .pi * 2
        let scale = unit * options.size
        let x = sample(), y = sample()
        let rate = 0.84 + sample() * 0.32
        var duration = 1.0
        var path = [CGPoint]()
        var alpha: [CGFloat] = []
        var alphaTimes: [NSNumber]?
        var dimension = CGSize.zero
        let color: CGImage
        switch mode {
        case .rain:
            // Project the whole trajectory along one wind vector. The head
            // of each drop sits at the leading end of its motion blur.
            let slope = options.wind * 0.48 + (sample() - 0.5) * 0.012
            let length = max(1.5, (14 + z * 36) * scale * rate * detail.dropLength)
            let start = x * (w + abs(slope) * h) - max(0, slope * h)
            let top = h + length
            path = [CGPoint(x: start, y: top), CGPoint(x: start + (top + length) * slope, y: -length)]
            duration = (1.45 - z * 0.88) / rate
            dimension = CGSize(width: max(0.95, (1.65 + z * 2.6) * scale), height: length)
            layer.setAffineTransform(CGAffineTransform(rotationAngle: atan(slope)))
            let opacity = 0.31 + z * 0.48
            alpha = [0, opacity, opacity * 0.87, 0]
            alphaTimes = [0, 0.045, 0.92, 1]
            color = Self.drop
        case .snow:
            // The emitter carries the distant powder. Only close, tumbling
            // flakes need individual curves. Their loops have distinct lengths.
            let storm = detail.style == .blizzard
            let quiet = detail.style == .calm
            let crystal = !quiet && sample() < (storm ? 0.12 : 0.30)
            let outOfFocus = z > 0.84 && !crystal
            let diameter: CGFloat
            if crystal {
                diameter = (14 + 22 * z + 6 * sample()) * scale
            } else if outOfFocus {
                diameter = (14 + 17 * sample()) * scale
            } else {
                diameter = (5 + 9 * z + 3 * sample()) * scale
            }
            dimension = CGSize(width: diameter, height: diameter)
            duration = (14.3 - z * 9.0) / (rate * detail.style.speed)
            let slope = detail.drift(wind: options.wind) + 0.05 * (sample() - 0.5) * detail.swirl
            let start = x * (w + abs(slope) * h) - max(0, slope * h)
            let amplitude = h * (0.008 + sample() * 0.019) * detail.swirl * (storm ? 1.5 : 1)
            let loops = 1.2 + sample() * 1.7
            let period = 1.55 + sample() * 0.58
            for i in 0...44 {
                let t = CGFloat(i) / 44
                let a = phase + t * loops * 2 * .pi
                let drift = amplitude * (sin(a) + 0.28 * sin(a * period))
                let fall = (1.10 * t - 0.05) * h + 0.18 * amplitude * cos(a)
                path.append(CGPoint(x: start + fall * slope + drift, y: h - fall))
            }
            let opacity = outOfFocus ? 0.32 : 0.61 + sample() * 0.36
            alpha = [0, opacity, opacity * 0.66, opacity, opacity * 0.83, opacity, 0]
            alphaTimes = [0, 0.056, 0.23, 0.41, 0.70, 0.94, 1]
            if crystal, !SnowEmitter.crystals.isEmpty {
                color = SnowEmitter.crystals[Int(sample() * CGFloat(SnowEmitter.crystals.count))]
            } else {
                color = outOfFocus ? Self.soft : Self.clump
            }
            if !outOfFocus {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = phase
                spin.toValue = phase + (sample() < 0.5 ? -1 : 1) * (1.9 + sample() * 5.2)
                spin.duration = duration
                rotation = spin
                layer.minificationFilter = .trilinear
            }
        case .fireflies:
            let diameter = (12 + z * 34) * scale
            dimension = CGSize(width: diameter, height: diameter)
            duration = 5 + sample() * 5
            for i in 0...28 {
                let a = phase + CGFloat(i) * .pi / 14
                path.append(CGPoint(x: x * w + h * detail.flight * (0.047 * sin(a) + 0.012 * sin(3 * a)),
                                    y: y * h + h * detail.flight * (0.055 * cos(a) + 0.014 * cos(2 * a))))
            }
            alpha = [0, 0.31, 0.86, 0.28, 0.1, 0.89, 0.65, 0]
            color = Self.glow
        default:
            let star = z > 0.8
            let diameter = (star ? 13 + 19 * sample() : 3.2 + 5.8 * z) * scale
            dimension = CGSize(width: diameter, height: diameter)
            duration = 2.7 + sample() * 4.2
            path = [CGPoint(x: x * w, y: y * h)]
            alpha = [0.26, 0.46, 0.38, 0.9, 0.52, 0.26]
            color = star ? Self.star : Self.flake
        }
        if mode == .stars || mode == .fireflies {
            alpha = alpha.map { 0.65 + ($0 - 0.65) * detail.flicker }
        }
        layer.contents = texture(for: color)
        layer.bounds = CGRect(origin: .zero, size: dimension)
        layer.position = path[0]
        layer.zPosition = z
        layer.opacity = Float(alpha[0])
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = alpha.map { NSNumber(value: Double($0)) }
        opacity.keyTimes = alphaTimes
        opacity.duration = duration
        var animations: [CAAnimation] = [opacity]
        if path.count > 1 {
            let movement = CAKeyframeAnimation(keyPath: "position")
            movement.values = path.map { NSValue(point: $0) }
            movement.duration = duration
            movement.calculationMode = .linear
            animations.append(movement)
        }
        if let rotation { animations.append(rotation) }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.repeatCount = .infinity
        group.speed = Float(options.tempo)
        group.timeOffset = sample() * duration
        group.beginTime = 0.00001
        group.preferredFrameRateRange = frameRate
        layer.add(group, forKey: "flight")
        return (layer, color)
    }

    // Premultiplied procedural sprites with smooth falloff. Drawn once for
    // all screens. A drop tapers toward its tail and glints close to the head.
    private static let drop = texture(16, 96) { x, y in
        let t = (y + 1) / 2
        let v = exp(-x * x * (6 + t * 9)) * pow(1 - t, 1.25) * min(1, 22 * t)
        return (0.81, 0.90, 1.0, v)
    }
    private static let flake = texture(32, 32) { x, y in
        let r = x * x + y * y
        return (0.95, 0.98, 1, min(1, 1.48 * exp(-6 * r)))
    }
    private static let clump = texture(48, 48) { x, y in
        let r = x * x + y * y
        let theta = atan2(y, x)
        let profile = 1 + sin(5 * theta) * 0.24 + cos(3 * theta + 0.7) * 0.13
        return (0.97, 0.985, 1, min(1, exp(-3.9 * r) * 0.46 + 1.4 * exp(-10 * r * profile)))
    }
    private static let soft = texture(48, 48) { x, y in
        (0.90, 0.94, 1, exp(-3.9 * (x * x + y * y)))
    }
    private static let glow = texture(64, 64) { x, y in
        let r = x * x + y * y
        let light = exp(-65 * r)
        return (1, 0.78 + 0.21 * light, 0.22 + 0.55 * light, min(1, 1.35 * exp(-190 * r) + 0.42 * exp(-5 * r)))
    }
    private static let star = texture(64, 64) { x, y in
        let r = x*x + y*y
        let flare = exp(-abs(x) * 46 - abs(y) * 3) + exp(-abs(y) * 46 - abs(x) * 3)
        return (0.88, 0.94, 1, min(1, exp(-80 * r) + 0.85 * flare + 0.27 * exp(-7 * r)))
    }

    private static func texture(_ width: Int, _ height: Int,
                                _ sample: (Double, Double) -> (Double, Double, Double, Double)) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            for col in 0..<width {
                let x = (Double(col) + 0.5) * 2 / Double(width) - 1
                let y = 1 - (Double(row) + 0.5) * 2 / Double(height)
                let (r, g, b, a) = sample(x, y)
                let base = 4 * (row * width + col)
                for (offset, channel) in [r*a, g*a, b*a, a].enumerated() {
                    bytes[base+offset] = UInt8(min(255, max(0, (255 * channel).rounded())))
                }
            }
        }
        return context.makeImage()!
    }
}
