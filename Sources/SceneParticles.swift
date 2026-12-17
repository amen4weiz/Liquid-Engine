import Foundation
import QuartzCore

// Decode numeric data only. Project scripts, shader code and arbitrary
// references in child systems are never executed by the particle renderer.
struct SceneParticle: Sendable {
    enum Kind: String, Sendable {
        case rain, splash, fog, snow, leaf, beam, spark, star, dust, bubble, firefly

        init(_ text: String) {
            let names: [(Kind, [String])] = [
                (.splash, ["splash"]), (.rain, ["rain", "drizzle"]), (.fog, ["fog", "smoke", "mist", "cloud"]),
                (.snow, ["snow", "flake"]), (.leaf, ["leaves", "leaf", "petal", "sakura", "blossom"]),
                (.beam, ["beam", "shootingstar", "ropetrail", "ray", "meteor"]),
                (.star, ["sparkle", "star", "glitter"]), (.firefly, ["firefl", "bokeh"]),
                (.spark, ["spark", "ember", "fire"]), (.bubble, ["bubble"])
            ]
            self = names.first { $0.1.contains(where: text.contains) }?.0 ?? .dust
        }

        // Fallbacks also cover the built-in presets omitted from some packages.
        var defaults: (rate: Double, life: Double, size: Double, vx: Double, vy: Double, alpha: Double) {
            switch self {
            case .rain: (220, 1, 4, 0, -1800, 0.4)
            case .splash: (28, 0.7, 48, 0, 0, 0.6)
            case .fog: (1.2, 6, 920, 60, 0, 0.17)
            case .snow: (36, 10, 9, -15, -165, 0.8)
            case .leaf: (9, 10, 28, -65, -152, 0.86)
            case .beam: (0.6, 4, 5, 550, 0, 0.9)
            case .spark: (8, 2, 22, 10, 86, 0.9)
            case .star: (5, 2, 48, 0, 0, 0.9)
            case .dust: (6, 8, 7, 0, 28, 0.52)
            case .bubble: (4, 8, 25, 12, 125, 0.7)
            case .firefly: (6, 5, 32, 18, 30, 0.85)
            }
        }
    }

    private struct Source: Sendable {
        let origin: CGPoint
        let radius: CGSize
        let box: Bool
        let rate: Double
    }

    let kind: Kind
    let position: CGPoint
    let scale: CGSize
    let rotation: Double
    let index: Int?
    let speed: Double
    let maximum: Double
    let color: SIMD3<Double>
    private let seed: UInt32
    private let sources: [Source]
    private let life, diameter, opacity: ClosedRange<Double>
    private let orientation, spin: ClosedRange<Double>
    private let oscillateAlpha, oscillateSize: Bool
    private let v0, v1, gravity: CGPoint
    private let fadeIn, fadeOut, startScale, endScale, length: Double

    init?(object: [String: Any], value: (Any?) -> Any?, position: CGPoint, scale: CGSize,
          alpha: Double, definition: [String: Any], rotation: Double = 0, index: Int? = nil) {
        typealias JSON = [String: Any]
        func number(_ raw: Any?, _ fallback: Double = 0) -> Double {
            let v = value(raw)
            let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
            return n.flatMap { $0.isFinite && abs($0) <= 1_000_000 ? $0 : nil } ?? fallback
        }
        func vector(_ raw: Any?) -> [Double] {
            let v = value(raw)
            if let s = v as? String, s.utf8.count < 256 {
                return s.split(whereSeparator: \.isWhitespace).prefix(3).map { number(String($0)) }
            }
            return (v as? [Any])?.prefix(3).map { number($0) } ?? []
        }
        func point(_ raw: Any?, _ fallback: CGPoint = .zero) -> CGPoint {
            let v = vector(raw)
            return v.count >= 2 ? CGPoint(x: v[0], y: v[1]) : fallback
        }
        func rows(_ key: String) -> [JSON] {
            Array(((definition[key] as? [Any]) ?? []).prefix(40).compactMap { $0 as? JSON })
        }
        let initRows = rows("initializer"), operators = rows("operator")
        func row(_ key: String) -> JSON {
            initRows.first { $0["name"] as? String == key } ?? operators.first { $0["name"] as? String == key } ?? [:]
        }
        let over = object["instanceoverride"] as? JSON ?? [:]
        func factor(_ key: String) -> Double { max(0, min(16, number(over[key], 1))) }
        let renderer = rows("renderer").first ?? [:]
        guard let path = value(object["particle"]) as? String, !path.isEmpty, path.utf8.count <= 1024,
              alpha > 0, alpha.isFinite, rotation.isFinite, abs(position.x) < 1_000_000, abs(position.y) < 1_000_000,
              abs(scale.width) <= 128, abs(scale.height) <= 128, scale.width != 0, scale.height != 0,
              factor("alpha") > 0, factor("count") > 0, factor("rate") > 0, factor("speed") > 0,
              factor("lifetime") > 0, factor("size") > 0 else { return nil }
        let hint = [path, object["name"] as? String, definition["material"] as? String, renderer["name"] as? String]
            .compactMap { $0.map { String($0.prefix(1024)) } }.joined(separator: " ").lowercased()
        let kind = Kind(hint)
        self.kind = kind
        self.position = position
        self.scale = scale
        self.rotation = rotation
        self.index = index
        seed = UInt32(truncatingIfNeeded: Int(number(object["id"]))) &* 0x9e3779b9 &+ 37
        speed = max(0.02, min(5, factor("speed")))
        maximum = min(800, number(definition["maxcount"], 256) * factor("count"))
        guard maximum > 0 else { return nil }
        let preset = kind.defaults
        func interval(_ name: String, _ fallback: Double, _ multiplier: Double, _ cap: Double) -> ClosedRange<Double> {
            let values = row(name)
            let a = number(values["min"], fallback), b = number(values["max"], a)
            func bounded(_ n: Double) -> Double { min(cap, max(0, n * multiplier)) }
            return bounded(min(a,b))...bounded(max(a,b))
        }
        life = interval("lifetimerandom", preset.life, factor("lifetime"), 30)
        diameter = interval("sizerandom", preset.size, factor("size"), 2600)
        opacity = interval("alpharandom", preset.alpha, alpha * factor("alpha"), 1)
        guard life.upperBound > 0, diameter.upperBound > 0, opacity.upperBound > 0 else { return nil }
        let velocity = row("velocityrandom")
        let fallback = definition.isEmpty ? CGPoint(x: preset.vx, y: preset.vy) : .zero
        v0 = point(velocity["min"], fallback)
        v1 = point(velocity["max"], v0)
        gravity = point(row("movement")["gravity"])
        let fade = row("alphafade")
        fadeIn = max(0.01, min(0.7, number(fade["fadeintime"], 0.12)))
        let out = number(fade["fadeouttime"], 0.8)
        fadeOut = min(0.99, max(fadeIn + 0.01, out <= fadeIn ? 1 - out : out))
        func angles(_ name: String, _ fallback: ClosedRange<Double>) -> ClosedRange<Double> {
            let values = row(name)
            let a = vector(values["min"]).last ?? fallback.lowerBound
            let b = vector(values["max"]).last ?? fallback.upperBound
            func bounded(_ value: Double) -> Double { max(-20, min(20, value)) }
            return bounded(min(a,b))...bounded(max(a,b))
        }
        let rotates = [.leaf, .star, .fog].contains(kind)
        orientation = angles("rotationrandom", rotates ? 0...(2 * Double.pi) : 0...0)
        let turn = kind == .leaf ? 2.2 : rotates ? 0.12 : 0
        spin = angles("angularvelocityrandom", -turn...turn)
        oscillateAlpha = !row("oscillatealpha").isEmpty || kind == .star || kind == .firefly
        oscillateSize = !row("oscillatesize").isEmpty
        let resize = row("sizechange")
        startScale = max(0.01, min(4, number(resize["startvalue"], kind == .splash ? 0.15 : 1)))
        endScale = max(0.01, min(4, number(resize["endvalue"], 1)))
        length = max(1, min(80, number(renderer["length"], 8)))
        func rgb(_ raw: Any?) -> SIMD3<Double>? {
            let c = vector(raw)
            guard c.count == 3 else { return nil }
            let divisor = (c.max() ?? 0) > 1 ? 255.0 : 1
            return SIMD3(c[0], c[1], c[2]) / divisor
        }
        let random = row("colorrandom")
        let base: SIMD3<Double> = kind == .leaf ? SIMD3(1, 0.68, 0.79) :
            [.spark, .firefly].contains(kind) ? SIMD3(1, 0.72, 0.27) : SIMD3(0.9, 0.96, 1)
        let low = rgb(random["min"]) ?? base, high = rgb(random["max"]) ?? low
        color = rgb(over["colorn"] ?? over["color"] ?? object["color"]) ?? (low + high) / 2

        let emitters = rows("emitter")
        let falling = [.snow, .rain, .leaf].contains(kind)
        sources = (emitters.isEmpty ? [JSON()] : Array(emitters.prefix(4))).compactMap { emitter in
            let rate = min(1200, number(emitter["rate"], preset.rate) * factor("rate"))
            guard rate > 0 else { return nil }
            let origin = point(emitter["origin"], emitters.isEmpty && falling ? CGPoint(x: 0, y: 680) : .zero)
            let box = emitter["name"] as? String == "boxrandom"
            let dist = emitter["distancemax"]
            let dir = point(emitter["directions"], CGPoint(x: 1, y: 1))
            let r = number(dist, 64)
            let radius = emitters.isEmpty ? CGPoint(x: 1050, y: falling ? 50 : 450) :
                point(dist, CGPoint(x: dir.x * r, y: dir.y * r))
            return Source(origin: origin, radius: CGSize(width: min(16384, abs(radius.x)), height: min(16384, abs(radius.y))),
                          box: box || emitters.isEmpty, rate: rate)
        }
        if sources.isEmpty { return nil }
    }

    // One finite set of reusable trajectories. Their local clocks inherit the
    // scene's speed, pause and Space transitions. No per-frame CPU simulation.
    @MainActor static func install(_ list: [Self], on stage: CALayer) {
        let scale = GraphicsSettings.particleScale
        guard scale > 0, !list.isEmpty else { return }
        let planes = (stage.sublayers ?? []).filter { $0.name == "Plane" }
        let systems = list.prefix(24)
        let demands = systems.map { system -> Double in
            let rate = system.sources.reduce(0.0) { $0 + $1.rate }
            let life = 0.5 * (system.life.lowerBound + system.life.upperBound)
            let cap = system.kind == .fog ? 10.0 : system.diameter.upperBound > 400 ? 24.0 : 240.0
            return min(cap, system.maximum, rate * life)
        }
        let total = demands.reduce(0,+)
        let fraction = scale * min(1, 336 / max(1, total))
        for (i, system) in systems.enumerated() {
            let count = Int(ceil(demands[i] * fraction))
            guard count > 0, let texture = system.texture() else { continue }
            let field = CALayer()
            field.name = "SceneParticles." + system.kind.rawValue
            field.position = system.position
            field.setAffineTransform(CGAffineTransform(rotationAngle: system.rotation)
                .scaledBy(x: system.scale.width, y: system.scale.height))
            field.speed = Float(system.speed)
            field.allowsGroupOpacity = false
            if let order = system.index, planes.indices.contains(order) {
                stage.insertSublayer(field, below: planes[order])
            } else { stage.addSublayer(field) }
            system.populate(field, texture: texture, count: count, density: fraction)
        }
    }

    @MainActor private func populate(_ field: CALayer, texture: CGImage, count: Int, density: Double) {
        var state = seed
        func sample() -> Double {
            state = state &* 1664525 &+ 1013904223
            return Double(state) / 4294967296
        }
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * sample() }
        func pick(_ r: ClosedRange<Double>) -> Double { mix(r.lowerBound, r.upperBound) }
        let rate = sources.reduce(0) { $0 + $1.rate }
        let cadence = GraphicsSettings.rate(automatic: kind == .rain ? 60 : 24)
        for i in 0..<count {
            var n = (Double(i) + 0.5) * rate / Double(count)
            let src = sources.first { n -= $0.rate; return n <= 0 } ?? sources[0]
            let angle = sample() * 2 * .pi, distance = sqrt(sample())
            let x = src.origin.x + src.radius.width * (src.box ? mix(-1, 1) : cos(angle) * distance)
            let y = src.origin.y + src.radius.height * (src.box ? mix(-1, 1) : sin(angle) * distance)
            let vx = mix(v0.x, v1.x), vy = mix(v0.y, v1.y)
            let lifetime = max(0.08, pick(life))
            let cycle = min(120, max(lifetime, Double(count) / max(0.001, rate * density)))
            let limit = 8192 / (max(1, abs(scale.width), abs(scale.height)) * max(1, startScale, endScale))
            let size = min(limit, max(0.1, pick(diameter)))
            let sprite = CALayer()
            sprite.contents = texture
            sprite.opacity = 0
            sprite.position = CGPoint(x: x, y: y)
            let extent: CGSize
            switch kind {
            case .rain: extent = CGSize(width: size, height: min(200, size * 10))
            case .beam: extent = CGSize(width: min(960, size * length * 5), height: size * 3)
            case .splash: extent = CGSize(width: size, height: size * 0.34)
            default: extent = CGSize(width: size, height: size)
            }
            sprite.bounds = CGRect(origin: .zero, size: extent)
            field.addSublayer(sprite)
            var animation = [CAAnimation]()
            func frames(_ key: String, _ values: [Any], times: [Double]? = nil) {
                let frame = CAKeyframeAnimation(keyPath: key)
                frame.values = values
                frame.duration = lifetime
                frame.keyTimes = times?.map { NSNumber(value: $0) }
                animation.append(frame)
            }
            let peak = pick(opacity)
            if oscillateAlpha {
                frames("opacity", [0.0, peak, 0.3 * peak, 0.8 * peak, 0.0])
            } else {
                frames("opacity", [0.0, peak, peak, 0.0], times: [0, fadeIn, fadeOut, 1])
            }
            if oscillateSize {
                frames("transform.scale", [startScale, 0.4, 1, 0.2, 0.7, endScale])
            } else if startScale != endScale { frames("transform.scale", [startScale, endScale]) }
            let floats = kind == .leaf || kind == .snow || kind == .firefly
            if floats || vx != 0 || vy != 0 || gravity != .zero {
                let steps = floats ? 20 : gravity == .zero ? 1 : 8
                var path = [NSValue]()
                for j in 0...steps {
                    let t = lifetime * Double(j) / Double(steps)
                    let drift = floats ? sin(t * 2.3 + angle) * min(40, size) : 0
                    path.append(NSValue(point: CGPoint(x: x + vx*t + gravity.x*t*t/2 + drift,
                                                       y: y + vy*t + gravity.y*t*t/2)))
                }
                frames("position", path)
            }
            if kind == .rain || kind == .beam {
                let offset = kind == .rain ? Double.pi / 2 : 0
                let direction = atan2(vy, vx) + offset
                if gravity == .zero {
                    sprite.setAffineTransform(CGAffineTransform(rotationAngle: direction))
                } else {
                    frames("transform.rotation.z", (0...8).map { step in
                        let t = lifetime * Double(step) / 8
                        return atan2(vy + t*gravity.y, vx + t*gravity.x) + offset
                    })
                }
            } else if kind != .splash {
                let initial = pick(orientation), velocity = pick(spin)
                if velocity != 0 { frames("transform.rotation.z", [initial, initial + velocity * lifetime]) }
                else if initial != 0 { sprite.setAffineTransform(CGAffineTransform(rotationAngle: initial)) }
            }
            let group = CAAnimationGroup()
            group.animations = animation
            group.duration = cycle
            group.timeOffset = (Double(i) + sample()) / Double(count) * cycle
            group.repeatCount = .infinity
            group.preferredFrameRateRange = cadence
            group.beginTime = 0.00001
            sprite.add(group, forKey: "flight")
        }
    }

    // Original premultiplied sprites, one bitmap shared by the whole emitter.
    private func texture() -> CGImage? {
        let n = kind == .fog ? 128 : 64
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for j in 0..<n {
            for i in 0..<n {
                let x = 2 * (Double(i) + 0.5) / Double(n) - 1
                let y = 2 * (Double(j) + 0.5) / Double(n) - 1
                let r = x*x + y*y
                let a: Double
                switch kind {
                case .rain: a = exp(-12*x*x) * pow((1+y)/2, 1.4) * min(1, (1-y)*12)
                case .splash: a = exp(-190 * pow(r - 0.71, 2)) * (0.7 - 0.3 * y)
                case .fog:
                    let turbulence = sin(6*x + 3*y) * sin(7*y - 2*x) + 0.32 * sin(19*x + 22*y)
                    a = pow(max(0, 1-r), 2) * (0.76 + 0.18*turbulence)
                case .leaf:
                    let d = x - 0.19 * y*y
                    a = min(1, max(0, 7 * (0.72 - 2.8*d*d - abs(y*y*y)))) * (0.83 + d*0.3)
                case .beam: a = (exp(-200*y*y) + 0.24 * exp(-12*y*y)) * (1 - abs(x))
                case .star, .spark:
                    let rays = exp(-abs(x)*80 - abs(y)*6) + exp(-abs(y)*80 - abs(x)*6)
                    a = rays + exp(-180*r) + 0.25*exp(-7*r)
                case .bubble: a = 0.52 * exp(-120*pow(r-0.7,2)) + exp(-90*pow(x+0.4,2) - 90*pow(y+0.55,2))
                case .snow: a = exp(-5*r) * 0.7 + exp(-18*r)
                case .dust: a = exp(-9*r)
                case .firefly: a = exp(-100*r) + 0.44 * exp(-6*r)
                }
                let intensity = 255 * min(1, max(0, a))
                let offset = 4 * (j*n + i)
                for k in 0..<3 { data[offset+k] = UInt8(intensity * max(0, min(1, color[k]))) }
                data[offset+3] = UInt8(intensity)
            }
        }
        return ctx.makeImage()
    }
}
