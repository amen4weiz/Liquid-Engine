import Foundation
import QuartzCore

/// Native approximations of the procedural, textureless foreground layers.
/// Bake each brush at load time. Core Animation moves the resulting sprites
/// under the same playback clock as the rest of the scene.
struct SceneAccent: Sendable {
    private typealias RGB = SIMD3<Double>
    private enum Art: Sendable {
        case blade(CGImage, CGPoint, CGPoint, CGPoint, Double, Double, Double)
        case dust(RGB, CGPoint, Double, Double, Double, Double, Double, Double, Double)
        case hidden
    }
    private let art: Art

    init?(path: String, parameters: [String: Any], value: (Any?) -> Any?, defaults: [String: Any],
          texture: (String) -> CGImage? = { _ in nil }) {
        guard path.utf8.count <= 512 else { return nil }
        var parts = path.lowercased().split { $0 == "/" || $0 == "\\" }
        if parts.last == "effect.json" { parts.removeLast() }
        guard let name = parts.last?.split(separator: ".").first else { return nil }
        func numbered(_ prefix: String) -> Bool {
            let suffix = name.dropFirst(prefix.count)
            return name.hasPrefix(prefix) && (1...3).contains(suffix.count) && suffix.allSatisfy(\.isNumber)
        }
        let reed = numbered("reed_")
        let dust = name == "garage_dust_drift" || numbered("garage_dust_drift_")
        guard reed || dust || numbered("strand_") || numbered("garage_strand_") else { return nil }

        func resolve(_ raw: Any?) -> Any? {
            if let binding = raw as? [String: Any], binding["user"] == nil { return binding["value"] }
            return value(raw)
        }
        func vector(_ key: String, _ fallback: [Double]) -> [Double] {
            let raw = resolve(parameters[key])
            let values: [Double]
            if let n = raw as? NSNumber { values = [n.doubleValue] }
            else if let s = raw as? String, s.utf8.count <= 256 {
                values = s.split(whereSeparator: \.isWhitespace).prefix(4).compactMap { Double($0) }
            } else if let list = raw as? [Any] { values = list.prefix(4).compactMap { ($0 as? NSNumber)?.doubleValue } }
            else { return fallback }
            return values.count >= fallback.count && values.allSatisfy({ $0.isFinite && abs($0) <= 100_000 })
                ? values : fallback
        }
        func rgb(_ key: String, _ fallback: [Double]) -> RGB {
            RGB(vector(key, fallback).prefix(3).map { min(1, max(0, $0)) })
        }
        func setting(_ key: String, _ fallback: Double = 1) -> Double {
            let raw = resolve(defaults[key])
            if let str = raw as? String, str == "false" || str == "off" { return 0 }
            guard let n = (raw as? NSNumber)?.doubleValue ?? (raw as? String).flatMap(Double.init),
                  n.isFinite else { return fallback }
            return n
        }
        if dust {
            let glow = vector("dustglow", [10, 0.4, 0.28, 0.16])
            let alpha = glow[1] * vector("dustvisibility", [1])[0]
            guard setting("dust") > 0, alpha > 0 else { art = .hidden; return }
            let drift = vector("dustdrift", [45, -35, 3, 0])
            let center = vector("dustcenter", [0, 0])
            let cycle = vector("dustcycle", [15, 0])
            // Stable sampling keeps the same subset of motes on every display.
            let hash = sin(center[0] * 12.9898 + center[1] * 78.233 + cycle[1]) * 43758.5453
            art = .dust(rgb("dusttint", [1, 0.9, 0.75]),
                        CGPoint(x: max(-240, min(240, drift[0])), y: max(-240, min(240, -drift[1]))),
                        min(16, abs(drift[2])), drift[3], min(32, max(1, glow[0])), min(1, alpha),
                        min(90, max(3, cycle[0])), cycle[1], hash - floor(hash))
            return
        }

        let garage = name.hasPrefix("garage_")
        var level = min(1, max(0, vector("level", [1])[0]))
        if reed { level *= min(1, setting("reeds")) }
        else if garage {
            switch resolve(defaults["hairamplitude"]) as? String {
            case "off": level = 0
            case "soft": level *= 0.5
            case "strong": level *= 1.5
            default: break
            }
        } else {
            level *= setting("hairenabled") > 0 ? min(2, setting("hairpower", 100) / 100) : 0
        }
        guard level > 0 else { art = .hidden; return }
        let size = vector("size", [140, 240])
        let bend = vector(garage ? "breeze" : "bend", [0, 10, 0, 0.5])
        let dir = vector("direction", [1, 0])
        let wind = CGPoint(x: max(-1, min(1, dir[0])), y: max(-1, min(1, -dir[1])))
        let ink = rgb("ink", reed ? [0.31, 0.29, 0.21] : [0.22, 0.19, 0.20])
        let glint = rgb("glint", reed ? [0.94, 0.79, 0.51] : [0.88, 0.78, 0.70])
        let slope = reed ? -0.36 - 0.16 * sin(bend[0]) : wind.y * (bend[2] > 0 ? -0.78 : 0.78)
        let rise = reed ? 0.84 : -0.76 * max(0.35, abs(wind.x))
        let root = CGPoint(x: 0.5 - slope / 2, y: (reed ? 0.46 : 0.5) - rise / 2)
        let tip = CGPoint(x: root.x + slope, y: root.y + rise)
        let strength = max(0, min(48, bend[1] * level))
        let rate = min(3, max(0, vector("windrate", [1])[0]))
        // The coastal project supplies transparent foreground sprites. Other
        // projects use data maps in those slots and require a native brush.
        let sprite = garage ? nil : texture(String(name))
        guard let brush = sprite ?? Self.brush(reed: reed, size: size, root: root, tip: tip, phase: bend[0],
                                     weight: min(1, max(0, bend[3])), ink: ink, glint: glint) else { return nil }
        art = .blade(brush, root, tip, wind, strength, bend[0], rate)
    }

    private static func brush(reed: Bool, size: [Double], root: CGPoint, tip: CGPoint, phase: Double,
                              weight: Double, ink: RGB, glint: RGB) -> CGImage? {
        let w = min(352, max(32, size[0])), h = min(400, max(32, size[1]))
        let scale = min(1.5, sqrt(64 * 1024 / (w * h)))
        guard let c = CGContext(data: nil, width: Int(ceil(w * scale)), height: Int(ceil(h * scale)),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: scale, y: scale)
        func point(_ t: Double, _ offset: Double = 0) -> CGPoint {
            let arch = sin(.pi * t) * (reed ? -0.10 : 0.13 * cos(phase + 2.4 * t))
            return CGPoint(x: (root.x + (tip.x - root.x) * t + arch) * w + offset,
                           y: (root.y + (tip.y - root.y) * t) * h)
        }
        func blade(_ start: CGPoint, _ mid: CGPoint, _ end: CGPoint, _ width: Double, _ rgb: RGB, _ alpha: Double) {
            let length = max(1, hypot(end.x - start.x, end.y - start.y))
            let x = width * (end.y - start.y) / length, y = width * (start.x - end.x) / length
            c.move(to: start)
            c.addQuadCurve(to: end, control: CGPoint(x: mid.x + x, y: mid.y + y))
            c.addQuadCurve(to: start, control: CGPoint(x: mid.x - x, y: mid.y - y))
            c.setFillColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: alpha)
            c.fillPath()
        }
        let thickness = reed ? 2.0 : 1.4 + weight * 1.6
        let mid = point(0.5)
        let control = CGPoint(x: 2 * mid.x - (point(0).x + point(1).x) / 2, y: mid.y)
        blade(point(0), control, point(1), thickness, ink, reed ? 0.6 : 0.36)
        blade(point(0, 0.7), CGPoint(x: control.x + 0.7, y: control.y), point(1, 0.7), 0.85, glint, 0.46)
        if reed {
            for i in 0..<18 {
                let t = 0.67 + 0.014 * Double(i)
                let side: Double = i.isMultiple(of: 2) ? 1 : -1
                let length = (1 - t) * 0.32
                let spread = side * (4 + 8 * sin(.pi * Double(i) / 18))
                blade(point(t), point(t + length * 0.52, spread * 0.86),
                      point(t + length, spread), 2.4, i.isMultiple(of: 3) ? ink : glint, 0.54)
            }
        }
        return c.makeImage()
    }

    @MainActor func install(on plane: CALayer) {
        let bounds = plane.bounds
        guard !bounds.isEmpty, bounds.width <= 8192, bounds.height <= 8192 else { return }
        func animate(_ layer: CALayer, _ key: String, _ duration: Double, _ offset: Double,
                     sample: (Double) -> Any) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.duration = duration
            animation.repeatCount = .infinity
            animation.timeOffset = offset.truncatingRemainder(dividingBy: duration)
            animation.values = (0...32).map { sample(Double($0) / 32) }
            animation.preferredFrameRateRange = GraphicsSettings.rate(automatic: 24)
            layer.add(animation, forKey: key)
        }
        switch art {
        case .hidden: return
        case let .dust(tint, drift, wobble, phase, radius, alpha, cycle, offset, density):
            guard density < GraphicsSettings.particleScale else { return }
            let mote = CAGradientLayer()
            mote.type = .radial
            mote.startPoint = CGPoint(x: 0.5, y: 0.5)
            mote.endPoint = CGPoint(x: 1, y: 1)
            mote.locations = [0, 0.14, 0.32, 1]
            mote.colors = [1.0, 0.75, 0.21, 0].map { CGColor(red: tint.x, green: tint.y, blue: tint.z, alpha: $0) }
            mote.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            mote.position = CGPoint(x: bounds.midX, y: bounds.midY)
            mote.opacity = Float(alpha)
            plane.addSublayer(mote)
            animate(mote, "position", cycle, offset) { t in
                let a = 2 * Double.pi * t + phase
                return NSValue(point: CGPoint(x: bounds.midX + drift.x * (t - 0.5) + wobble * sin(a * 2),
                                              y: bounds.midY + drift.y * (t - 0.5) + wobble * cos(a)))
            }
            animate(mote, "opacity", cycle, offset) { t in
                alpha * pow(sin(.pi * t), 2) * (0.9 + 0.1 * cos(phase + t * 6 * .pi))
            }
        case let .blade(image, root, tip, wind, strength, phase, rate):
            let layer = CALayer()
            layer.contents = image
            layer.anchorPoint = root
            layer.frame = bounds
            GraphicsSettings.smooth(layer)
            plane.addSublayer(layer)
            guard rate > 0, strength > 0 else { return }
            let x = (tip.x - root.x) * bounds.width, y = (tip.y - root.y) * bounds.height
            let length = max(1, hypot(x, y))
            let amplitude = min(0.24, strength / length)
            animate(layer, "transform", 6.4 / rate, 0) { t in
                let angle = t * 2 * Double.pi + phase
                let amount = amplitude * (0.75 * sin(angle) + 0.25 * sin(2 * angle + 0.8))
                let u = amount * wind.x / length, v = amount * wind.y / length
                return NSValue(caTransform3D: CATransform3DMakeAffineTransform(CGAffineTransform(
                    a: 1 + x * u, b: x * v, c: y * u, d: 1 + y * v, tx: 0, ty: 0)))
            }
        }
    }
}
