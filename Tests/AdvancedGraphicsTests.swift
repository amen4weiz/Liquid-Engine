import AppKit

extension AppTests {
    @MainActor static func advancedGraphics() throws {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("local.liquidengine.qa.") == true)
        let defaults = UserDefaults.standard
        let saved = GraphicsSettings.advanced
        let fps = defaults.object(forKey: "renderFPS")
        defer {
            GraphicsSettings.advanced = saved
            GraphicsSettings.setBattery(false)
            defaults.set(fps, forKey: "renderFPS")
        }
        let invalid = AdvancedGraphics(videoFPS: 999, animationFPS: -23, batteryFPS: -10, pointerHz: 200,
                                       photoSize: 1, particlePercent: 101, waterQuality: -10)
        GraphicsSettings.advanced = invalid
        precondition(GraphicsSettings.advanced == .init())
        defaults.set(48, forKey: "renderFPS")
        precondition(GraphicsSettings.videoFPS == 48 && GraphicsSettings.animationRate(automatic: 24) == 48)
        precondition(GraphicsSettings.pointerHz == 30 && GraphicsSettings.particleScale == 1)
        precondition(!GraphicsSettings.setBattery(true))
        precondition(GraphicsSettings.videoFPS == 48)
        GraphicsSettings.setBattery(false)
        let custom = AdvancedGraphics(videoFPS: 0, animationFPS: 27, batteryFPS: 19, pointerHz: 12,
                                      photoSize: 2560, particlePercent: 35, waterQuality: 1)
        GraphicsSettings.advanced = custom
        let savedCustom = try JSONDecoder().decode(AdvancedGraphics.self, from: defaults.data(forKey: "advancedGraphics")!)
        precondition(savedCustom == custom)
        precondition(GraphicsSettings.videoFPS == 0 && GraphicsSettings.rate(automatic: 30).maximum == 27)
        precondition(GraphicsSettings.advanced.photoSize == 2560 && GraphicsSettings.waterQuality == 1)
        precondition(GraphicsSettings.pointerHz == 12 && GraphicsSettings.particleScale == 0.35)
        precondition(GraphicsSettings.setBattery(true) && !GraphicsSettings.setBattery(true))
        precondition(GraphicsSettings.videoFPS == 19 && GraphicsSettings.rate(automatic: 30).maximum == 19)
        precondition(GraphicsSettings.pointerHz == 12)
        GraphicsSettings.advanced = AdvancedGraphics(videoFPS: 15, animationFPS: 0, batteryFPS: 30, pointerHz: 60)
        precondition(GraphicsSettings.videoFPS == 15 && GraphicsSettings.pointerHz == 30)
        precondition(GraphicsSettings.animationRate(automatic: 24) == 24)
        precondition(GraphicsSettings.animationRate(automatic: 60) == 30)
        GraphicsSettings.advanced = AdvancedGraphics(videoFPS: 0, animationFPS: 5, batteryFPS: 5, pointerHz: 0)
        precondition(GraphicsSettings.rate(automatic: 24).minimum == 5 && GraphicsSettings.pointerHz == 0)
        let original = WallpaperEffects(parallax: 0.6, overlay: .init(cursor: .glow),
                                        layers: [StudioLayer(depth: 0.3, content: .art(.init()))])
        precondition(original.hasMotion && !original.desktopStyle.hasMotion)
        precondition(original.parallax == 0.6 && original.hasPointerLayers && original.overlay?.cursor == .glow)
        precondition(GraphicsSettings.setBattery(false))
        precondition(GraphicsSettings.videoFPS == 0 && GraphicsSettings.pointerHz == 0)
        precondition(AdvancedGraphics.economical.validated == .economical)
        precondition(AdvancedGraphics.balanced.validated == .balanced)
        precondition(AdvancedGraphics.smooth.validated == .smooth)
        print("Advanced graphics passed. Validated defaults, custom rates, battery caps, disabled pointer, presets and persistence.")
    }
}
