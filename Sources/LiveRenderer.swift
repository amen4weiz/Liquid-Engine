import AppKit
import CoreImage
import QuartzCore

// The viewport follows its host via Core Animation's autoresizing mask. Keep
// layer positions in the original Y-up scene coordinate system on every screen.
private final class SceneViewport: CALayer {
    override func layoutSublayers() {
        super.layoutSublayers()
        guard let scene = sublayers?.first, !bounds.isEmpty else { return }
        let scale = max(bounds.width / scene.bounds.width, bounds.height / scene.bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scene.position = CGPoint(x: bounds.midX, y: bounds.midY)
        scene.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }
}

// Keep observers scoped to active scenes. A system time jump may cross any
// number of boundaries, even when an expired countdown has no pending timer.
private final class SceneTimeObserver {
    private let tokens: [NSObjectProtocol]

    init(_ changed: @escaping @MainActor @Sendable () -> Void) {
        let names: [Notification.Name] = [.NSSystemClockDidChange, .NSSystemTimeZoneDidChange]
        tokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { changed() }
            }
        }
    }

    deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }
}

// Translates a limited subset of Wallpaper Engine effects to native animations.
// Core Animation handles repeating transforms. Clocks sample the wall clock
// separately, and pointer-based effects only respond to pointer movement.
@MainActor
final class LiveRenderer {
    private struct Plane {
        let layer: CALayer
        let origin: CGPoint
        let distance: CGFloat
    }

    private let viewport = SceneViewport()
    private let ticker = SceneTextTicker()
    private var timeObserver: SceneTimeObserver?
    private var coast: CoastRenderer?
    private var ripple: CursorRipple?
    private var planes: [Plane] = []
    private var lastPointer = CGPoint.zero
    private var running = false
    private var playbackSpeed: Float = 1
    private weak var filterHost: NSView?
    var needsPointer: Bool { !planes.isEmpty || ripple != nil }

    init(scene: LiveScene, host: CALayer, pointerEnabled: Bool = true) {
        let size = scene.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        viewport.name = "LiveScene"
        viewport.frame = host.bounds
        viewport.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        viewport.masksToBounds = true
        viewport.speed = 0
        host.addSublayer(viewport)
        let stage = CALayer()
        stage.bounds = CGRect(origin: .zero, size: size)
        stage.backgroundColor = scene.background
        viewport.addSublayer(stage)
        var particles: LiveEffect?
        // The same CGImage backs all wave strips. Bound the total strip count
        // even for projects specifying a displacement effect on every layer.
        let waterQuality = GraphicsSettings.waterQuality
        let bandLimit = waterQuality == 2 ? 32 : waterQuality == 1 ? 16 : 0
        var bandBudget = 3 * bandLimit
        for item in scene.layers {
            guard item.opacity > 0, item.size.width > 0, item.size.height > 0,
                  item.size.width.isFinite, item.size.height.isFinite,
                  item.center.x.isFinite, item.center.y.isFinite, item.rotation.isFinite else { continue }
            let effects = item.effects.filter {
                $0.strength.isFinite && $0.speed.isFinite && $0.strength > 0 && ($0.speed > 0 || ($0.name == "light" && $0.speed == 0))
            }
            if particles == nil { particles = effects.first { $0.name == "particles" } }
            let plane = CALayer()
            plane.name = "Plane"
            GraphicsSettings.smooth(plane)
            plane.position = item.center
            plane.bounds = CGRect(origin: .zero, size: item.size)
            plane.opacity = min(1, item.opacity)
            plane.allowsGroupOpacity = false
            let blend: String?
            switch item.blend {
            case "additive": blend = "CIAdditionCompositing"
            case "screen": blend = "CIScreenBlendMode"
            case "multiply": blend = "CIMultiplyBlendMode"
            default: blend = nil
            }
            if let blend, let filter = CIFilter(name: blend) {
                if let view = host.delegate as? NSView, !view.layerUsesCoreImageFilters {
                    view.layerUsesCoreImageFilters = true
                    filterHost = view
                }
                plane.compositingFilter = filter
            }
            let depth = pointerEnabled && item.depth.isFinite ? min(1, max(0, item.depth)) : 0
            let distance = min(size.width, size.height) * 0.024 * depth
            if distance > 0 {
                planes.append(Plane(layer: plane, origin: item.center, distance: distance))
            }
            // Overscan only edge-to-edge backdrops. A small foreground sprite
            // retains its exact size and authored rotation.
            var padding: CGFloat = 0
            if item.size.width >= size.width && item.size.height >= size.height {
                padding = distance
                if effects.contains(where: { $0.name == "shake" }) {
                    padding += min(item.size.width, item.size.height) * 0.015
                }
            }
            let zoom = 1 + 2 * padding / min(item.size.width, item.size.height)
            plane.setAffineTransform(CGAffineTransform(rotationAngle: item.rotation).scaledBy(x: zoom, y: zoom))
            stage.addSublayer(plane)
            if let accent = item.accent {
                accent.install(on: plane)
            } else {
                Self.populate(plane, source: item, effects: effects, limit: bandLimit, budget: &bandBudget, ticker: ticker)
            }
            if coast == nil, let spec = effects.compactMap(\.custom).first {
                coast = CoastRenderer(spec, on: plane)
            }
            if pointerEnabled, waterQuality > 0, ripple == nil, item.text == nil,
               let effect = effects.first(where: { $0.name == "cursorRipple" }) {
                ripple = CursorRipple(plane: plane, source: item.image, effect: effect, reduced: waterQuality == 1)
            }
        }
        if !scene.particles.isEmpty { SceneParticle.install(scene.particles, on: stage) }
        else if let particles { Self.addParticles(to: stage, effect: particles) }
        viewport.setNeedsLayout()
        viewport.layoutIfNeeded()
    }

    func setRunning(_ value: Bool) {
        guard running != value else { return }
        running = value
        if value, ticker.hasEntries || coast?.hasClock == true {
            timeObserver = SceneTimeObserver { [weak self] in
                guard let self, self.running else { return }
                self.ticker.setRunning(true)
                self.coast?.synchronizeClock()
            }
        } else {
            timeObserver = nil
        }
        ticker.setRunning(value)
        coast?.setRunning(value)
        retime()
    }

    func setSpeed(_ value: Double) {
        let next = Float(value.isFinite ? min(2, max(0.25, value)) : 1)
        guard next != playbackSpeed else { return }
        playbackSpeed = next
        coast?.setSpeed(Double(next))
        if running { retime() }
    }

    private func retime() {
        guard let parent = viewport.superlayer else { return }
        let now = parent.convertTime(CACurrentMediaTime(), from: nil)
        let at = viewport.convertTime(now, from: parent)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        viewport.beginTime = running ? now - at / Double(playbackSpeed) : 0
        viewport.timeOffset = running ? 0 : at
        viewport.speed = running ? playbackSpeed : 0
        CATransaction.commit()
    }

    func setPointer(x: CGFloat, y: CGFloat) {
        guard running, needsPointer, x.isFinite, y.isFinite else { return }
        let pointer = CGPoint(x: min(1, max(-1, x)), y: min(1, max(-1, y)))
        guard abs(pointer.x - lastPointer.x) + abs(pointer.y - lastPointer.y) > 0.002 else { return }
        lastPointer = pointer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ripple?.update(pointer, from: viewport)
        for plane in planes {
            let point = CGPoint(x: plane.origin.x - pointer.x * plane.distance,
                                y: plane.origin.y - pointer.y * plane.distance)
            let motion = CABasicAnimation(keyPath: "position")
            motion.fromValue = plane.layer.presentation()?.position ?? plane.layer.position
            motion.toValue = point
            motion.duration = 0.20
            motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
            motion.preferredFrameRateRange = Self.rate
            plane.layer.position = point
            plane.layer.add(motion, forKey: "parallax")
        }
        CATransaction.commit()
    }

    func stop() {
        running = false
        timeObserver = nil
        ticker.stop()
        ripple = nil
        coast?.setRunning(false)
        coast = nil
        planes.removeAll()
        viewport.removeFromSuperlayer()
        viewport.sublayers = nil
        filterHost?.layerUsesCoreImageFilters = false
        filterHost = nil
    }

    private static var rate: CAFrameRateRange { GraphicsSettings.rate(automatic: 24) }

    private static func loop(_ layer: CALayer, key: String, path: String, values: [Any],
                             seconds: Double, speed: Double, smooth: Bool = false) {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.duration = seconds / max(0.05, min(2, speed))
        animation.calculationMode = smooth ? .cubic : .linear
        animation.preferredFrameRateRange = rate
        animation.repeatCount = .infinity
        layer.add(animation, forKey: key)
    }

    private static func populate(_ plane: CALayer, source: LiveLayer, effects: [LiveEffect],
                                 limit: Int, budget: inout Int, ticker: SceneTextTicker) {
        // Independent local coordinate systems let multiple transforms coexist
        // without keyframe animations overwriting one another.
        var node = plane
        var seen = Set<String>()
        let bounds = plane.bounds
        let unit = min(bounds.width, bounds.height)
        for effect in effects where seen.insert(effect.name).inserted {
            let name = effect.name
            let a = min(2, effect.strength)
            let speed = effect.speed
            if name == "glitter" {
                addGlitter(to: node, effect: effect)
                continue
            }
            if name == "cloud" || name == "iris" || (name == "shake" && effect.mask != nil) {
                // Keep the stationary original below the displaced region.
                // Reuse its CGImage rather than redrawing the whole wallpaper.
                let area = CALayer()
                area.frame = bounds
                area.masksToBounds = true
                area.zPosition = 0.5
                if let mask = effect.mask { area.mask = maskLayer(mask, bounds: bounds) }
                node.addSublayer(area)
                let texture = CALayer()
                GraphicsSettings.smooth(texture)
                texture.contents = source.image
                area.addSublayer(texture)
                let offset = name == "cloud" ? unit * min(0.055, a) : unit * min(0.015, 0.008 * a)
                texture.frame = bounds.insetBy(dx: -offset, dy: -offset)
                let angle = effect.direction
                let samples = (0...16).map { i -> CGPoint in
                    let phase = Double(i) * .pi / 8
                    let u = sin(phase), v = cos(phase * 2) * 0.27
                    return CGPoint(x: bounds.midX + offset * (u * cos(angle) - v * sin(angle)),
                                   y: bounds.midY + offset * (u * sin(angle) + v * cos(angle)))
                }
                let duration = name == "cloud" ? 2.4 : name == "iris" ? 4.1 : 1.7
                loop(texture, key: name, path: "position", values: samples, seconds: duration, speed: speed, smooth: true)
                continue
            }
            guard ["shake", "pulse", "flicker", "light", "sway", "spin"].contains(name) else { continue }
            let child = CALayer()
            child.anchorPoint = CGPoint(x: 0.5, y: name == "sway" ? 0 : 0.5)
            child.frame = bounds
            child.allowsGroupOpacity = false
            node.addSublayer(child)
            node = child
            switch name {
            case "shake":
                let points: [(Double, Double)] = [(0,0), (-0.5,0.3), (0.82,0.54), (0.37,-0.43),
                    (-0.4,-0.83), (0.78,0.25), (-0.64,0.5), (-0.75,-0.22), (0.21,-0.61), (0,0)]
                let values = points.map { CGPoint(x: bounds.midX + unit * 0.006 * a * $0.0,
                                                  y: bounds.midY + unit * 0.006 * a * $0.1) }
                loop(node, key: name, path: "position", values: values, seconds: 1.7, speed: speed, smooth: true)
            case "pulse":
                loop(node, key: name, path: "transform.scale", values: [1, 1 + 0.025*a, 1],
                     seconds: 4.8, speed: speed, smooth: true)
            case "flicker":
                let dim = [0.0, 0.07, 0.03, 0.25, 0.09, 0.10, 0.02, 0.06, 0.19, 0.04, 0.0]
                loop(node, key: name, path: "opacity", values: dim.map { 1 - $0 * a },
                     seconds: 2.2, speed: speed, smooth: true)
            case "light":
                guard let light = effect.light ?? SceneLight.standard else { continue }
                let beams = CALayer()
                beams.name = "LightShafts"
                beams.frame = light.frame(in: bounds)
                beams.contents = light.image
                beams.magnificationFilter = .linear
                if let mask = effect.mask ?? (source.image.width > 1 ? source.image : nil) {
                    // Masks still span the original plane, not the cropped light texture.
                    let area = bounds.offsetBy(dx: -beams.frame.minX, dy: -beams.frame.minY)
                    beams.mask = maskLayer(mask, bounds: area)
                }
                beams.zPosition = 1
                node.addSublayer(beams)
                if speed > 0 {
                    loop(beams, key: name, path: "opacity", values: [0.96, 1, 0.94, 0.98, 0.92, 0.96],
                         seconds: 6, speed: speed, smooth: true)
                }
            case "sway":
                loop(node, key: name, path: "transform.rotation.z", values: [-0.038*a, 0.038*a, -0.038*a],
                     seconds: 5.2, speed: speed, smooth: true)
            case "spin":
                loop(node, key: name, path: "transform.rotation.z", values: [0, Double.pi * 2],
                     seconds: 18, speed: speed * a)
            default: break
            }
        }
        if let scroll = effects.first(where: { $0.name == "scroll" }) {
            node.masksToBounds = true
            let repeated = CAReplicatorLayer()
            repeated.frame = bounds
            repeated.instanceCount = 2
            repeated.instanceTransform = CATransform3DMakeTranslation(bounds.width, 0, 0)
            node.addSublayer(repeated)
            let texture = CALayer()
            texture.frame = bounds
            repeated.addSublayer(texture)
            loop(texture, key: "scroll", path: "position.x", values: [bounds.midX, -bounds.midX],
                 seconds: 27, speed: scroll.speed * scroll.strength)
            node = texture
        }
        if node !== plane { GraphicsSettings.smooth(node) }
        if let text = source.text {
            node.contents = source.image
            let filters = effects.compactMap(\.filter)
            if filters.isEmpty { ticker.add(text, to: node) }
            else { ticker.add(text, to: node) { SceneFilter.apply(filters, to: $0) } }
        } else if let effect = effects.first(where: { ["water","ripple","wave"].contains($0.name) }),
           budget >= 16, source.image.height >= 32 {
            let count = min(source.image.height / 2, limit, budget)
            budget -= count
            addWater(to: node, image: source.image, effect: effect, count: count)
        } else {
            node.contents = source.image
        }
    }

    // Sample a slightly magnified copy of the original texture through a
    // moving annulus. At rest the effect has no active animations or timer.
    @MainActor private final class CursorRipple {
        private let plane: CALayer
        private let image: CGImage
        private let effect: LiveEffect
        private let capacity: Int
        private var samples = [CALayer]()
        private var previous: CFTimeInterval = -1

        init(plane: CALayer, source: CGImage, effect: LiveEffect, reduced: Bool) {
            self.plane = plane
            image = source
            self.effect = effect
            capacity = reduced ? 3 : 6
        }

        func update(_ point: CGPoint, from viewport: CALayer) {
            let now = plane.convertTime(CACurrentMediaTime(), from: nil)
            guard now - previous >= 0.84 / Double(capacity) else { return }
            let local = plane.convert(CGPoint(x: (1 + point.x) * viewport.bounds.width / 2,
                                              y: (1 + point.y) * viewport.bounds.height / 2), from: viewport)
            let bounds = plane.bounds
            guard bounds.contains(local) else { return }
            previous = now
            if samples.count == capacity { samples.removeFirst().removeFromSuperlayer() }
            let radius = min(320, min(bounds.width, bounds.height) * 0.10)
            let size = CGSize(width: radius * 2, height: radius * 2)
            let sample = CALayer()
            sample.name = "CursorRipple"
            GraphicsSettings.smooth(sample)
            sample.bounds = CGRect(origin: .zero, size: size)
            sample.position = local
            sample.contents = image
            sample.contentsRect = CGRect(x: (local.x - radius) / bounds.width, y: (local.y - radius) / bounds.height,
                                         width: size.width / bounds.width, height: size.height / bounds.height)
            sample.opacity = 0
            let ring = CAShapeLayer()
            ring.frame = sample.bounds
            ring.path = CGPath(ellipseIn: sample.bounds.insetBy(dx: radius * 0.09, dy: radius * 0.09), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = CGColor(gray: 1, alpha: 1)
            ring.lineWidth = radius * 0.15
            sample.mask = ring
            plane.addSublayer(sample)
            samples.append(sample)
            func animate(_ node: CALayer, key: String, values: [Double]) {
                let motion = CAKeyframeAnimation(keyPath: key)
                motion.values = values
                motion.duration = min(1.2, 0.84 / max(0.1, effect.speed))
                motion.preferredFrameRateRange = LiveRenderer.rate
                node.add(motion, forKey: key)
            }
            let gain = 0.14 * min(effect.strength, 2)
            animate(ring, key: "transform.scale", values: [0.1, 0.63, 1])
            animate(sample, key: "opacity", values: [0, 0.88, 0.52, 0])
            animate(sample, key: "transform.scale", values: [1 + gain, 1 - gain / 2, 1 + gain / 4, 1])
        }
    }

    // Piecewise-linear displacement: neighboring strips use the same boundary
    // positions at each keyframe. The result is a continuous wave instead of
    // independently sliding tiles, with no CPU work per frame.
    private static func addWater(to layer: CALayer, image: CGImage, effect: LiveEffect, count: Int) {
        let bounds = layer.bounds
        layer.masksToBounds = true
        let h = bounds.height / CGFloat(count)
        let amplitude = min(bounds.width, bounds.height) * min(2, effect.strength) * 0.011
        let inset = amplitude * 1.5
        let span = effect.name == "water" ? 2.2 : 1.7
        func displacement(_ i: Int, _ phase: Double) -> Double {
            let y = Double(i) / Double(count)
            let angle = span * 2 * Double.pi * y
            let envelope = effect.name == "water" ? min(1, max(0, (0.57 - y) * 5.0)) : sin(Double.pi * y)
            return amplitude * envelope * (sin(angle - phase) + 0.28 * sin(angle * 2 + phase * 2))
        }
        let animated = effect.name == "water" ? Int(ceil(Double(count) * 0.57)) : count
        // Everything above the waterline can stay in a single static layer.
        for i in 0..<min(count, animated + 1) {
            let rows = i < animated ? 1 : count - animated
            let band = CALayer()
            GraphicsSettings.smooth(band)
            band.anchorPoint = CGPoint(x: 0.5, y: 0)
            band.bounds = CGRect(x: 0, y: 0, width: bounds.width + inset * 2, height: h * CGFloat(rows))
            band.position = CGPoint(x: bounds.midX, y: CGFloat(i) * h)
            band.contents = image
            band.contentsRect = CGRect(x: 0, y: Double(i) / Double(count), width: 1, height: Double(rows) / Double(count))
            band.edgeAntialiasingMask = []
            layer.addSublayer(band)
            if i == animated { continue }
            let values = (0...24).map { frame -> NSValue in
                let phase = Double(frame) * Double.pi / 12
                let low = displacement(i, phase)
                var transform = CATransform3DIdentity
                transform.m21 = (displacement(i + 1, phase) - low) / h
                transform.m41 = low
                return NSValue(caTransform3D: transform)
            }
            loop(band, key: effect.name, path: "transform", values: values, seconds: 5.7, speed: effect.speed)
        }
    }

    private static func maskLayer(_ image: CGImage, bounds: CGRect) -> CALayer {
        let mask = CALayer()
        GraphicsSettings.smooth(mask)
        mask.frame = bounds
        mask.contents = image
        return mask
    }

    private static func addGlitter(to layer: CALayer, effect: LiveEffect) {
        let scale = GraphicsSettings.particleScale
        guard scale > 0, effect.density > 0, let spark else { return }
        let emitter = CAEmitterLayer()
        emitter.name = "Glitter"
        emitter.frame = layer.bounds
        emitter.zPosition = 1
        emitter.emitterShape = .rectangle
        emitter.emitterPosition = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        emitter.emitterSize = layer.bounds.size
        emitter.renderMode = .additive
        if let mask = effect.mask { emitter.mask = maskLayer(mask, bounds: layer.bounds) }
        let cell = CAEmitterCell()
        cell.contents = spark
        cell.lifetime = Float(min(3, max(0.45, 0.42 / effect.speed)))
        cell.birthRate = Float(min(40, effect.density * 420) * scale) / cell.lifetime
        cell.scale = max(0.12, min(1.3, min(layer.bounds.width, layer.bounds.height) / 1800))
        cell.scaleRange = cell.scale * 0.45
        cell.color = (effect.tint ?? CGColor(gray: 1, alpha: 1)).copy(alpha: min(1, effect.strength))
        cell.alphaSpeed = -1 / cell.lifetime
        emitter.emitterCells = [cell]
        layer.addSublayer(emitter)
    }

    private static func addParticles(to stage: CALayer, effect: LiveEffect) {
        let scale = GraphicsSettings.particleScale
        guard scale > 0, let spark else { return }
        let size = stage.bounds.size
        let unit = min(size.width, size.height)
        let emitter = CAEmitterLayer()
        emitter.frame = stage.bounds
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .volume
        emitter.emitterPosition = CGPoint(x: size.width / 2, y: size.height * 0.4)
        emitter.emitterSize = size
        emitter.renderMode = .additive
        emitter.seed = 49
        let cell = CAEmitterCell()
        cell.contents = spark
        cell.birthRate = Float(6 * min(2, effect.strength) * scale)
        cell.lifetime = 8
        cell.lifetimeRange = 1.5
        cell.velocity = unit * 0.032 * min(2, effect.speed)
        cell.velocityRange = cell.velocity * 0.55
        cell.emissionLongitude = .pi / 2
        cell.emissionRange = 1.25
        cell.scale = unit / 1800
        cell.scaleRange = cell.scale * 0.67
        cell.alphaSpeed = -0.1
        cell.color = CGColor(red: 1, green: 0.88, blue: 0.64, alpha: 0.85)
        emitter.emitterCells = [cell]
        stage.addSublayer(emitter)
    }

    private static let spark: CGImage? = {
        guard let context = CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8,
               bytesPerRow: 96, space: CGColorSpaceCreateDeviceRGB(),
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.25),
                         CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 0.23, 1]) else { return nil }
        let center = CGPoint(x: 12, y: 12)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: 12, options: [])
        return context.makeImage()
    }()
}
