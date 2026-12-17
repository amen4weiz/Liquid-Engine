import AppKit
import QuartzCore

@main @MainActor
struct LiveTests {
    private static let size = CGSize(width: 160, height: 100)
    private static let origin = CGPoint(x: 80, y: 50)

    private static func context() -> CGContext {
        CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 640,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func allLayers(_ root: CALayer) -> [CALayer] {
        [root] + (root.sublayers ?? []).flatMap { allLayers($0) }
    }

    private static func source() -> CGImage {
        let drawing = context()
        drawing.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        drawing.fill(CGRect(x: 0, y: 0, width: 160, height: 50))
        drawing.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        drawing.fill(CGRect(x: 0, y: 50, width: 160, height: 50))
        return drawing.makeImage()!
    }

    private static func layer(_ names: [String], blend: String = "normal", depth: CGFloat = 0) -> LiveLayer {
        LiveLayer(image: source(), center: origin, size: size, rotation: 0,
                  opacity: 1, depth: depth, blend: blend,
                  effects: names.map { LiveEffect(name: $0, strength: 1, speed: 1) })
    }

    static func main() {
        let host = CALayer()
        host.bounds = CGRect(origin: .zero, size: size)
        let black = CGColor(gray: 0, alpha: 1)
        let scene = LiveScene(size: size, background: black, layers: [
            layer(["water"]), layer(["ripple", "particles"], blend: "additive", depth: 1),
            layer(["pulse", "shake", "spin", "sway", "scroll"], blend: "screen"),
            layer(["particles","flicker","light"], blend: "multiply")
        ])
        let renderer = LiveRenderer(scene: scene, host: host)
        let viewport = host.sublayers!.first!
        let stage = viewport.sublayers!.first!
        let planes = stage.sublayers!.filter { $0.name == "Plane" }
        precondition(planes.count == 4 && renderer.needsPointer)
        precondition(planes.dropFirst().allSatisfy { $0.compositingFilter != nil })
        let tree = allLayers(viewport)
        precondition(tree.filter { $0 is CAEmitterLayer }.count == 1)
        precondition(tree.filter { $0 is CAReplicatorLayer }.count == 1)
        let animations = Set(tree.flatMap { $0.animationKeys() ?? [] })
        let expected = ["water", "ripple", "pulse", "shake", "spin", "sway", "scroll", "flicker", "light"]
        precondition(expected.allSatisfy { animations.contains($0) })

        let beam = tree.first { $0.name == "LightShafts" }!
        precondition(beam.contents != nil && beam.frame.width < size.width && beam.frame.height < size.height)
        precondition(beam.mask?.frame.size == size && beam.mask?.frame.minX == -beam.frame.minX)
        precondition((beam.animation(forKey: "light") as? CAKeyframeAnimation)?.keyPath == "opacity")

        // The root clock remains fixed across pauses, even when changing speed.
        let now = CACurrentMediaTime()
        precondition(viewport.convertTime(now, from: nil) == viewport.convertTime(now + 4, from: nil))
        renderer.setPointer(x: 0.6, y: -0.5)
        precondition(planes[1].position == origin)
        renderer.setSpeed(0.5)
        renderer.setRunning(true)
        let t1 = viewport.convertTime(now, from: nil)
        precondition(abs(viewport.convertTime(now + 4, from: nil) - t1 - 2) < 0.0001)
        renderer.setPointer(x: 2, y: -2)
        precondition(planes[1].position.x < origin.x && planes[1].position.y > origin.y)
        precondition(planes[0].position == origin)
        renderer.setSpeed(2)
        precondition(viewport.speed == 2)
        renderer.setRunning(false)
        let freeze = viewport.timeOffset
        renderer.setSpeed(1.25)
        precondition(viewport.speed == 0 && viewport.convertTime(now + 2, from: nil) == freeze)
        renderer.setRunning(true)
        precondition(viewport.speed == 1.25 && abs(viewport.convertTime(CACurrentMediaTime(), from: nil) - freeze) < 0.1)

        host.bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        host.layoutIfNeeded()
        viewport.layoutIfNeeded()
        precondition(viewport.bounds == host.bounds)
        precondition(stage.frame == CGRect(x: -60, y: 0, width: 320, height: 200))
        renderer.stop()
        renderer.stop()
        precondition(host.sublayers?.isEmpty ?? true)
        precondition(!renderer.needsPointer)

        host.bounds = CGRect(origin: .zero, size: size)
        var still = layer([])
        still.effects = [LiveEffect(name: "light", strength: 1, speed: 0)]
        let lit = LiveRenderer(scene: LiveScene(size: size, background: black, layers: [still]), host: host)
        let glow = allLayers(host).first { $0.name == "LightShafts" }!
        precondition(glow.contents != nil && glow.animationKeys()?.isEmpty != false)
        lit.stop()
        for effects in [[], ["water"], ["ripple"]] {
            let item = LiveScene(size: size, background: black, layers: [layer(effects)])
            let still = LiveRenderer(scene: item, host: host)
            let image = context()
            host.render(in: image)
            let rgba = image.data!.assumingMemoryBound(to: UInt8.self)
            precondition(rgba[10 * 640 + 321] == 255, "Expected green top half")
            precondition(rgba[85 * 640 + 320] == 255, "Expected red bottom half")
            still.stop()
        }
        let many = LiveScene(size: size, background: black, layers: Array(repeating: layer(["ripple"]), count: 40))
        let limited = LiveRenderer(scene: many, host: host)
        precondition(allLayers(host).filter { $0.animation(forKey: "ripple") != nil }.count == 96)
        limited.stop()
        print("Live renderer tests passed. Layer ordering, aspect fill, wave orientation, blends, effects, parallax, speed, pause, resource bounds, stop.")
    }
}
