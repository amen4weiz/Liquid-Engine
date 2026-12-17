import AppKit
import CoreImage
import QuartzCore

enum Ambience: String, Codable, CaseIterable, Sendable {
    case none, snow, rain, fireflies, stars
}

struct WallpaperEffects: Codable, Equatable, Sendable {
    var brightness: Double = 0
    var saturation: Double = 1
    var contrast: Double = 1
    var speed: Double = 1
    var parallax: Double = 0
    var ambience: Ambience = .none
    var intensity: Double = 0.5
    var vignette: Double = 0
    var weather: WeatherSettings? = nil
    var framing: PhotoFraming? = nil
    var overlay: WallpaperOverlay? = nil
    var layers: [StudioLayer]? = nil
    var vignetteTint: StudioColor? = nil
    var hue: Double? = nil
    var temperature: Double? = nil

    var normalized: Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double = 0) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        var seen = Set<UUID>()
        let stack = layers?.filter { seen.insert($0.id).inserted }.map(\.normalized)
        return Self(brightness: clamp(brightness, -0.5...0.5),
                    saturation: clamp(saturation, 0...2, 1),
                    contrast: clamp(contrast, 0.5...1.5, 1),
                    speed: clamp(speed, 0.25...2, 1),
                    parallax: clamp(parallax, 0...1),
                    ambience: ambience, intensity: clamp(intensity, 0...1, 0.5),
                    vignette: clamp(vignette, 0...1), weather: weather?.normalized, framing: framing?.normalized,
                    overlay: overlay?.normalized, layers: stack?.isEmpty == true ? nil : stack,
                    vignetteTint: vignetteTint?.normalized, hue: hue.map { clamp($0, -180...180) },
                    temperature: temperature.map { clamp($0, -1...1) })
    }

    // Suppress pointer-only zoom and layers on the desktop without changing
    // the saved design or the editable preview.
    var desktopStyle: Self {
        guard GraphicsSettings.pointerHz == 0 else { return self }
        var copy = self
        copy.parallax = 0
        copy.overlay?.cursor = .none
        if hasPointerLayers {
            copy.layers = stack.map { layer in
                var stationary = layer
                stationary.depth = 0
                return stationary
            }
        }
        return copy
    }

    fileprivate var hasColorAdjustments: Bool {
        brightness != 0 || saturation != 1 || contrast != 1
    }
}

@MainActor
final class EffectRenderer {
    private let host: CALayer
    private let content: CALayer
    private let originalTransform: CATransform3D
    private var settings = WallpaperEffects()
    private var running = true
    private var pointer = CGPoint.zero
    private var size = CGSize.zero
    private let particles = WeatherTrack()
    private let studio = StudioRenderer()
    private var overlay: OverlayRenderer?
    private var displayScale: CGFloat = 1
    private var vignette: CALayer?
    private weak var filterHost: NSView?

    init(host: CALayer, content: CALayer) {
        self.host = host
        self.content = content
        originalTransform = content.transform
    }

    func update(_ options: WallpaperEffects) {
        let resized = size != host.bounds.size
        let scaleChanged = displayScale != host.contentsScale
        // Pointer moves are frequent. Skip normalization of the whole stack
        // when only the live pointer position changed.
        guard settings != options || resized || scaleChanged else { return }
        let next = options.normalized
        withoutAnimation {
            let previous = settings
            settings = next
            size = host.bounds.size
            displayScale = host.contentsScale
            if previous.brightness != next.brightness || previous.saturation != next.saturation || previous.contrast != next.contrast
                || previous.hue != next.hue || previous.temperature != next.temperature {
                setColor()
            }
            if previous.parallax != next.parallax || ((resized || scaleChanged) && next.parallax > 0) {
                transform()
            }
            if next.ambience != .none || previous.ambience != .none {
                let field = StudioParticles(mode: next.ambience, intensity: next.intensity, settings: next.weather ?? .init())
                particles.update(field, in: host, running: running)
            }
            if previous.layers != next.layers || resized || scaleChanged {
                studio.update(next.stack, in: host)
            }
            if previous.overlay != next.overlay || resized || scaleChanged {
                if let value = next.overlay, value.clock != .off || value.needsPointer {
                    if overlay == nil { overlay = OverlayRenderer(host: host, running: running) }
                    overlay?.update(value)
                } else {
                    overlay?.stop()
                    overlay = nil
                }
            }
            if next.vignette > 0 {
                if vignette == nil {
                    let layer = CALayer()
                    layer.name = "Vignette"
                    layer.zPosition = 2
                    layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                    layer.mask = CALayer()
                    layer.mask?.contents = Self.shade
                    layer.mask?.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                    host.addSublayer(layer)
                    vignette = layer
                }
                vignette?.frame = host.bounds
                if let vignette {
                    vignette.mask?.frame = vignette.bounds
                    vignette.backgroundColor = (next.vignetteTint ?? .black).cgColor
                }
                vignette?.opacity = Float(next.vignette)
            } else {
                vignette?.removeFromSuperlayer()
                vignette = nil
            }
        }
    }

    func setRunning(_ value: Bool) {
        guard running != value else { return }
        running = value
        overlay?.setRunning(value)
        withoutAnimation { studio.setRunning(value) }
        guard let emitter = particles.root else { return }
        // Freeze the emitter's local clock (both existing and new particles).
        // On resume anchor the clock at exactly the same local time.
        withoutAnimation {
            let now = host.convertTime(CACurrentMediaTime(), from: nil)
            let local = emitter.convertTime(now, from: host)
            emitter.speed = value ? 1 : 0
            emitter.beginTime = value ? now - local : 0
            emitter.timeOffset = value ? 0 : local
        }
    }

    func setPointer(x: CGFloat, y: CGFloat, cursorVisible: Bool = true) {
        guard running, x.isFinite, y.isFinite else { return }
        let next = CGPoint(x: min(1, max(-1, x)), y: min(1, max(-1, y)))
        let moveContent = settings.parallax > 0 && next != pointer
        let moveLayers = settings.hasPointerLayers
        guard moveContent || moveLayers || settings.overlay?.needsPointer == true else { return }
        withoutAnimation {
            overlay?.move(next, visible: cursorVisible)
            if moveLayers { studio.move(next) }
            if moveContent {
                pointer = next
                transform()
            }
        }
    }

    func stop() {
        update(WallpaperEffects())
        studio.stop()
        pointer = .zero
        running = false
    }

    private func transform() {
        let margin = 0.04 * CGFloat(settings.parallax)
        let shortSide = min(size.width, size.height)
        guard margin > 0, shortSide > 0 else {
            content.transform = originalTransform
            return
        }
        // AppKit backs NSViews with a corner anchor. Center the extra area
        // around the viewport without changing AppKit's anchor or position.
        // Reserve one physical pixel past the travel limit for rounding.
        let extra = 2 * (margin + 1 / (max(1, displayScale) * shortSide))
        let zoom = 1 + extra
        let anchor = content.anchorPoint
        var transform = CATransform3DMakeScale(zoom, zoom, 1)
        transform.m41 = ((anchor.x - 0.5) * extra - pointer.x * margin) * size.width
        transform.m42 = ((anchor.y - 0.5) * extra - pointer.y * margin) * size.height
        content.transform = CATransform3DConcat(originalTransform, transform)
    }

    private func setColor() {
        // AppKit selects the rendering mode for an NSView-backed layer. Explicit
        // sublayers need the same opt-in on their owner while the filter exists.
        var filters = [CIFilter]()
        if settings.hasColorAdjustments, let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(settings.brightness, forKey: kCIInputBrightnessKey)
            filter.setValue(settings.contrast, forKey: kCIInputContrastKey)
            filter.setValue(settings.saturation, forKey: kCIInputSaturationKey)
            filters = [filter]
        }
        if let hue = settings.hue, hue != 0, let filter = CIFilter(name: "CIHueAdjust") {
            filter.setValue(hue * .pi / 180, forKey: kCIInputAngleKey)
            filters.append(filter)
        }
        if let warmth = settings.temperature, warmth != 0, let filter = CIFilter(name: "CITemperatureAndTint") {
            filter.setValue(CIVector(x: 6500 + 3000 * warmth, y: 0), forKey: "inputNeutral")
            filter.setValue(CIVector(x: 6500, y: 0), forKey: "inputTargetNeutral")
            filters.append(filter)
        }
        if let view = content.delegate as? NSView, view.layer === content {
            view.contentFilters = filters
        } else if filters.isEmpty {
            content.filters = nil
            filterHost?.layerUsesCoreImageFilters = false
            filterHost = nil
        } else {
            if let view = host.delegate as? NSView, !view.layerUsesCoreImageFilters {
                view.layerUsesCoreImageFilters = true
                filterHost = view
            }
            content.filters = filters
        }
    }

    private func withoutAnimation(_ action: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        action()
        CATransaction.commit()
    }

    // Generated once on demand and reused across displays. The compositor
    // renders particle instances and scales a single static vignette texture.
    private static let shade = texture(256) { c in
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.10),
            CGColor(gray: 0, alpha: 0.43), CGColor(gray: 0, alpha: 0.91)
        ] as CFArray, locations: [0.20, 0.49, 0.74, 1.0])!
        let center = CGPoint(x: 128, y: 128)
        c.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                             endRadius: 181, options: [.drawsAfterEndLocation])
    }

    private static func texture(_ size: Int, draw: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(c)
        return c.makeImage()!
    }
}
