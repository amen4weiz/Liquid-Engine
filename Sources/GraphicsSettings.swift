import Foundation
import QuartzCore
import os

struct AdvancedGraphics: Codable, Hashable, Sendable {
    // -1 inherits the main setting. Zero leaves timing up to the source.
    var videoFPS = -1
    var animationFPS = -1
    var batteryFPS = 0
    var pointerHz = 30
    var photoSize = 8192
    var particlePercent = 100
    var waterQuality = 2

    static let photoSizes = [1920, 2560, 3840, 5120, 6144, 8192]
    static let economical = Self(videoFPS: 0, animationFPS: 20, batteryFPS: 15,
                                pointerHz: 15, photoSize: 2560, particlePercent: 35, waterQuality: 1)
    static let balanced = Self(videoFPS: 0, animationFPS: 30, batteryFPS: 24,
                              pointerHz: 30, photoSize: 3840, particlePercent: 70, waterQuality: 1)

    var validated: Self {
        var copy = self
        func valid(_ value: Int) -> Bool { (5...120).contains(value) }
        if !valid(videoFPS) && videoFPS != 0 { copy.videoFPS = -1 }
        if !valid(animationFPS) && animationFPS != 0 { copy.animationFPS = -1 }
        if !valid(batteryFPS) { copy.batteryFPS = 0 }
        if !valid(pointerHz) && pointerHz != 0 { copy.pointerHz = 30 }
        if !Self.photoSizes.contains(photoSize) { copy.photoSize = 8192 }
        copy.particlePercent = max(0, min(particlePercent, 100))
        if !(0...2).contains(waterQuality) { copy.waterQuality = 2 }
        return copy
    }

    func limit(_ rate: Int, onBattery: Bool) -> Int {
        guard onBattery, batteryFPS > 0 else { return rate }
        return rate > 0 ? min(rate, batteryFPS) : batteryFPS
    }
}

enum GraphicsSettings {
    static let rates = [0, 10, 12, 15, 20, 24, 25, 30, 40, 48, 50, 60, 90, 120]
    static var fps: Int {
        let n = UserDefaults.standard.integer(forKey: "renderFPS")
        return rates.contains(n) ? n : 0
    }

    // Metal workers and Core Animation share a snapshot. Avoid decoding
    // preferences on each scene layer, mouse event or timer tick.
    private static let key = "advancedGraphics"
    private static let state = OSAllocatedUnfairLock(initialState: (
        options: UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(AdvancedGraphics.self, from: $0) }?.validated ?? AdvancedGraphics(),
        battery: false
    ))
    static var advanced: AdvancedGraphics {
        get { state.withLock { $0.options } }
        set {
            let options = newValue.validated
            state.withLock { $0.options = options }
            UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: key)
        }
    }

    @discardableResult
    static func setBattery(_ battery: Bool) -> Bool {
        state.withLock { state in
            let changed = state.battery != battery
            state.battery = battery
            return changed && state.options.batteryFPS > 0
        }
    }

    static var videoFPS: Int {
        let (options, battery) = state.withLock { $0 }
        return options.limit(options.videoFPS < 0 ? fps : options.videoFPS, onBattery: battery)
    }
    static var pointerHz: Int {
        let (options, battery) = state.withLock { $0 }
        guard options.pointerHz > 0 else { return 0 }
        return options.limit(options.pointerHz, onBattery: battery)
    }
    static var particleScale: Double { Double(advanced.particlePercent) / 100 }
    static var waterQuality: Int { advanced.waterQuality }

    static func animationRate(automatic: Float) -> Float {
        let (options, battery) = state.withLock { $0 }
        let rate = options.animationFPS < 0 ? fps : options.animationFPS
        let target = rate == 0 ? automatic : Float(rate)
        return battery && options.batteryFPS > 0 ? min(target, Float(options.batteryFPS)) : target
    }

    static func rate(automatic: Float) -> CAFrameRateRange {
        let target = animationRate(automatic: automatic)
        return CAFrameRateRange(minimum: min(12, target), maximum: target, preferred: target)
    }

    // Only resampling of image layers and anti-aliasing for their transformed
    // edges. Never force offscreen rasterization of the entire desktop.
    static func smooth(_ layer: CALayer) {
        let style = UserDefaults.standard.string(forKey: "renderFilter") ?? "linear"
        let enabled = style != "nearest"
        layer.magnificationFilter = enabled ? .linear : .nearest
        layer.minificationFilter = style == "trilinear" ? .trilinear : layer.magnificationFilter
        layer.allowsEdgeAntialiasing = enabled
    }
}
