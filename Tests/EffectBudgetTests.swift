import AppKit

extension AppTests {
    @MainActor static func effectBudgets() throws {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("local.liquidengine.qa.") == true)
        let saved = GraphicsSettings.advanced
        defer { GraphicsSettings.advanced = saved }
        func tree(_ root: CALayer) -> [CALayer] {
            [root] + (root.sublayers ?? []).flatMap { tree($0) }
        }

        let host = CALayer()
        host.bounds = CGRect(x: 0, y: 0, width: 160, height: 100)
        let effects = WallpaperEffects(ambience: .snow, intensity: 1, layers: [
            StudioLayer(content: .particles(.init(mode: .rain, intensity: 1))),
            StudioLayer(content: .particles(.init(mode: .stars, intensity: 1))),
            StudioLayer(content: .particles(.init(mode: .fireflies, intensity: 1)))
        ])
        let preset = try JSONEncoder().encode(effects)
        let image = CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 640,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .makeImage()!
        let plane = LiveLayer(image: image, center: CGPoint(x: 80, y: 50), size: host.bounds.size,
                              rotation: 0, opacity: 1, depth: 0, blend: "normal",
                              effects: ["particles", "ripple", "cursorRipple"].map { LiveEffect(name: $0, strength: 1, speed: 1) })
        let scene = LiveScene(size: host.bounds.size, background: CGColor(gray: 0, alpha: 1),
                              layers: Array(repeating: plane, count: 4))
        let sea = SceneMotion.Settings(parameters: [:], defaults: [
            "hair": false, "tuft": false, "jacket": false, "hem": false, "lights": false
        ])

        for quality in [2, 1, 0, 2] {
            let scale = Double(quality) / 2
            GraphicsSettings.advanced = AdvancedGraphics(particlePercent: quality * 50, waterQuality: quality)
            let editor = EffectRenderer(host: host, content: CALayer())
            editor.update(effects)
            let layers = tree(host)
            let sprites = layers.filter { $0.animation(forKey: "flight") != nil }
            let powder = layers.compactMap { $0 as? CAEmitterLayer }
            let expected = [184, 295, 196, 72].map { Int(ceil(Double($0) * scale)) }.reduce(0, +)
            precondition(sprites.count == expected)
            precondition(powder.count == (quality > 0 ? 3 : 0) && powder.allSatisfy { $0.birthRate == Float(scale) })
            precondition(effects.hasMotion == (quality > 0) && effects.stack[0].animated == (quality > 0))
            editor.stop()

            let live = LiveRenderer(scene: scene, host: host)
            let nodes = tree(host)
            let sparks = nodes.compactMap { ($0 as? CAEmitterLayer)?.emitterCells?.first }
            precondition(sparks.count == (quality > 0 ? 1 : 0))
            precondition(sparks.allSatisfy { $0.birthRate == Float(6 * scale) })
            precondition(nodes.filter { $0.animation(forKey: "ripple") != nil }.count == quality * 48)
            precondition(live.needsPointer == (quality > 0))
            if quality == 0 { precondition(nodes.filter { $0.name == "Plane" && $0.contents != nil }.count == 4) }
            live.stop()
            precondition(host.sublayers?.isEmpty ?? true)

            let coast = CoastPipeline.Effects(sea, quality: quality)
            precondition(coast.needsTide == (quality == 2) && coast.animates == (quality > 0))
            precondition(coast.shore.w > 0 && coast.shore.w == sea.shore.w)
            precondition((coast.shore.x > 0) == (quality > 0) && (coast.shore.y > 0) == (quality == 2))
        }
        let restored = try JSONDecoder().decode(WallpaperEffects.self, from: preset)
        precondition(restored == effects)
        print("Graphics budgets passed. Particle counts, snow emitters, scene waves, cursor motion, tide texture and clock.")
    }
}
