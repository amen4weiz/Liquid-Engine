import AppKit
import QuartzCore

struct StudioParticles: Codable, Equatable, Sendable {
    var mode: Ambience
    var intensity: Double = 0.5
    var settings = WeatherSettings()

    // Keep the authored density in the document. Only the renderer and the
    // playback state use the global limit, including on legacy wallpapers.
    var renderDensity: Double {
        guard mode != .none, intensity > 0, settings.detail.opacity > 0 else { return 0 }
        return intensity * GraphicsSettings.particleScale
    }

    var normalized: Self {
        Self(mode: mode, intensity: intensity.isFinite ? min(1, max(0, intensity)) : 0.5, settings: settings.normalized)
    }
}

struct StudioLayer: Codable, Equatable, Sendable, Identifiable {
    enum Content: Codable, Equatable, Sendable {
        case text(StudioText)
        case art(StudioArt)
        case particles(StudioParticles)

        var normalized: Self {
            switch self {
            case .text(let value): .text(value.normalized)
            case .art(let value): .art(value.normalized)
            case .particles(let value): .particles(value.normalized)
            }
        }
    }

    enum Motion: String, Codable, CaseIterable, Sendable {
        case still, float, pulse, swing, spin, shimmer
        var title: String {
            switch self {
            case .still: L("Нет")
            case .float: L("Парение")
            case .pulse: L("Дыхание")
            case .swing: L("Качание")
            case .spin: L("Вращение")
            case .shimmer: L("Мерцание")
            }
        }
    }

    var id = UUID()
    var name = ""
    var visible = true
    var locked = false
    var x = 0.5
    var y = 0.5
    var zoom = 1.0
    var angle = 0.0
    var opacity = 1.0
    var motion = Motion.still
    var duration = 6.0
    var amount = 0.35
    var depth = 0.0
    var content: Content

    var canMove: Bool {
        if case .particles = content { return false }
        return true
    }
    var respondsToPointer: Bool { visible && opacity > 0 && canMove && depth != 0 }
    var animated: Bool {
        guard visible && opacity > 0 else { return false }
        if case .particles(let field) = content { return field.renderDensity > 0 }
        if motion != .still || respondsToPointer { return true }
        if case .text(let value) = content { return value.kind != .text }
        return false
    }
    var normalized: Self {
        func clamp(_ n: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            n.isFinite ? min(range.upperBound, max(range.lowerBound, n)) : fallback
        }
        var copy = self
        copy.name = String(name.prefix(80))
        copy.x = clamp(x, 0...1, 0.5)
        copy.y = clamp(y, 0...1, 0.5)
        copy.zoom = clamp(zoom, 0.1...4, 1)
        copy.angle = clamp(angle, -180...180, 0)
        copy.opacity = clamp(opacity, 0...1, 1)
        copy.duration = clamp(duration, 0.5...60, 6)
        copy.amount = clamp(amount, 0...1, 0.35)
        copy.depth = clamp(depth, -1...1, 0)
        copy.content = content.normalized
        return copy
    }

    func duplicated() -> Self {
        var copy = self
        copy.id = UUID()
        copy.locked = false
        if canMove {
            copy.x += x > 0.9 ? -0.035 : 0.035
            copy.y += y > 0.9 ? -0.05 : 0.05
        } else if case .particles(var field) = content {
            field.settings.seed = .random(in: 1...UInt32.max)
            copy.content = .particles(field)
        }
        return copy
    }

    @MainActor func size(in viewport: CGSize) -> CGSize {
        let base: CGSize
        switch content {
        case .text(let text): base = text.size(viewport: viewport)
        case .art(let art): base = art.size(in: viewport)
        case .particles: base = viewport
        }
        return CGSize(width: base.width * zoom, height: base.height * zoom)
    }

    func center(in size: CGSize, pointer: CGPoint = .zero) -> CGPoint {
        CGPoint(x: (x - pointer.x * depth * 0.07) * size.width,
                y: (y + pointer.y * depth * 0.07) * size.height)
    }

    // Top-left preview coordinates, clockwise rotation. Use the same bounds
    // for hit testing, drag handles and rendering at any monitor aspect ratio.
    @MainActor func contains(_ point: CGPoint, in viewport: CGSize, pointer: CGPoint = .zero) -> Bool {
        guard visible, opacity > 0, !locked, canMove else { return false }
        if case .art(let art) = content, art.kind == .gradient { return false }
        let offset = center(in: viewport, pointer: pointer)
        let local = CGPoint(x: point.x - offset.x, y: point.y - offset.y)
            .applying(CGAffineTransform(rotationAngle: -angle * .pi / 180))
        let box = size(in: viewport)
        return abs(local.x) <= max(6, box.width/2) && abs(local.y) <= max(6, box.height/2)
    }
}

extension WallpaperEffects {
    var stack: [StudioLayer] {
        get { layers ?? [] }
        set { layers = newValue.isEmpty ? nil : newValue }
    }
    var hasPointerLayers: Bool { layers?.contains(where: \.respondsToPointer) == true }
    var hasMotion: Bool {
        parallax > 0 || overlay?.needsPointer == true || (overlay?.clock ?? .off) != .off
        || StudioParticles(mode: ambience, intensity: intensity, settings: weather ?? .init()).renderDensity > 0
        || stack.contains(where: \.animated)
    }

    // Keep saved 1.4 projects untouched until the user actually saves an edit.
    func forEditing() -> Self {
        var value = normalized
        if value.ambience != .none {
            let field = StudioParticles(mode: value.ambience, intensity: value.intensity, settings: value.weather ?? .init())
            value.stack.append(StudioLayer(content: .particles(field)))
            value.ambience = .none
            value.weather = nil
            value.intensity = 0.5
        }
        if let legacy = value.overlay, legacy.clock != .off {
            let analog = legacy.clock == .analog
            var clock = StudioText(kind: analog ? .analog : .digital)
            clock.apply(legacy.clock == .classic ? .editorial : .clean)
            clock.seconds = legacy.seconds
            clock.showDate = legacy.date
            clock.backgroundOpacity = 0
            clock.fontSize = analog ? 69 : legacy.clock == .classic ? 130 : 114
            clock.captionSize = 21
            clock.color = .white
            clock.captionColor = .white
            value.stack.insert(StudioLayer(x: legacy.x, y: legacy.y, zoom: legacy.size, content: .text(clock)), at: 0)
            var cursor = WallpaperOverlay()
            cursor.cursor = legacy.cursor
            cursor.cursorSize = legacy.cursorSize
            cursor.cursorDuration = legacy.cursorDuration
            cursor.strength = legacy.strength
            cursor.cursorTint = legacy.cursorTint
            value.overlay = cursor == WallpaperOverlay() ? nil : cursor
        }
        return value
    }
}

// One independently timed particle field, used by both old projects and the
// layer stack. No per-frame CPU updates. Preserve trajectories during edits.
@MainActor
final class WeatherTrack {
    private var field: WeatherField?
    private var applied: StudioParticles?
    var root: CALayer? { field?.root }

    func update(_ particles: StudioParticles, in host: CALayer, running: Bool) {
        let size = host.bounds.size
        var input = particles
        input.intensity = particles.renderDensity
        guard input.intensity > 0, size.width > 0, size.height > 0 else { stop(); return }
        let current = input.settings
        let old = applied?.settings ?? .init()
        let same = applied?.mode == input.mode
        var appearance = old
        appearance.detail.opacity = current.detail.opacity
        appearance.tint = current.tint
        if let field, same, appearance == current, field.root.bounds.size == size {
            if applied?.intensity != input.intensity { field.setDensity(input.intensity) }
            if old.tint != current.tint { field.setTint(current.tint) }
        } else {
            var elapsed = running ? 0.0 : 1.0
            let now = host.convertTime(CACurrentMediaTime(), from: nil)
            if same, let root {
                elapsed = root.convertTime(now, from: host) * old.tempo / current.tempo
            }
            stop()
            let next = WeatherField(mode: input.mode, size: size, options: current)
            next.root.beginTime = running ? now - elapsed : 0
            next.root.speed = running ? 1 : 0
            next.root.timeOffset = running ? 0 : elapsed
            host.addSublayer(next.root)
            next.setDensity(input.intensity)
            field = next
        }
        root?.opacity = Float(current.detail.opacity)
        applied = input
    }
    func stop() {
        field?.root.removeFromSuperlayer()
        field = nil
        applied = nil
    }
}

@MainActor
final class StudioRenderer {
    private var nodes = [UUID: StudioNode]()
    private var pointer = CGPoint.zero
    private var running = true
    func update(_ layers: [StudioLayer], in host: CALayer) {
        let visible = layers.filter { $0.visible && $0.opacity > 0 }
        let active = Set(visible.map(\.id))
        // Share the raster allowance between visible text layers, so a busy
        // imported composition cannot allocate 48 full-resolution text cards.
        let textCount = visible.reduce(0) { count, item in
            if case .text = item.content { return count + 1 }
            return count
        }
        let textBudget = min(4_000_000, 24_000_000 / max(1, textCount))
        for key in nodes.keys where !active.contains(key) {
            nodes.removeValue(forKey: key)?.stop()
        }
        for (index, layer) in visible.enumerated() {
            let node: StudioNode
            if let existing = nodes[layer.id] { node = existing }
            else {
                node = StudioNode(host: host, id: layer.id)
                nodes[layer.id] = node
                node.setRunning(running)
            }
            node.root.zPosition = 2.25 - 0.2 * Double(index) / Double(visible.count)
            node.update(layer, viewport: host.bounds.size, scale: host.contentsScale, pointer: pointer, textBudget: textBudget)
        }
    }
    func setRunning(_ value: Bool) {
        running = value
        for node in nodes.values { node.setRunning(value) }
    }
    func move(_ value: CGPoint) {
        guard value != pointer else { return }
        pointer = value
        for node in nodes.values { node.move(value) }
    }
    func stop() {
        for node in nodes.values { node.stop() }
        nodes.removeAll()
        pointer = .zero
    }
}

@MainActor
private final class StudioNode {
    let root = CALayer()
    private var text: StudioTextRenderer?
    private var art: StudioArtRenderer?
    private var weather: WeatherTrack?
    private var current: StudioLayer?
    private var running = true

    init(host: CALayer, id: UUID) {
        root.name = "Studio." + id.uuidString
        root.anchorPoint = .zero
        root.position = .zero
        root.beginTime = host.convertTime(CACurrentMediaTime(), from: nil)
        host.addSublayer(root)
    }

    func setRunning(_ value: Bool) {
        guard running != value else { return }
        running = value
        text?.setRunning(value)
        let now = root.superlayer?.convertTime(CACurrentMediaTime(), from: nil) ?? 0
        let local = root.convertTime(now, from: root.superlayer)
        root.speed = value ? 1 : 0
        root.beginTime = value ? now - local : 0
        root.timeOffset = value ? 0 : local
    }

    func update(_ layer: StudioLayer, viewport: CGSize, scale: CGFloat, pointer: CGPoint, textBudget: Int) {
        let resize = root.bounds.size != viewport || root.contentsScale != scale
        let budgetChanged = text.map { $0.pixelBudget != textBudget } ?? false
        guard resize || current != layer || budgetChanged else { return }
        let old = current
        current = layer
        root.bounds = CGRect(origin: .zero, size: viewport)
        root.contentsScale = max(1, scale)
        root.opacity = Float(layer.opacity)
        let child: CALayer
        switch layer.content {
        case .particles(let value):
            if weather == nil { clear(); weather = WeatherTrack() }
            weather?.update(value, in: root, running: true)
            return
        case .text(let value):
            if text == nil {
                clear()
                text = StudioTextRenderer()
                text?.setRunning(running)
            }
            guard let text else { return }
            if resize || budgetChanged || old?.content != layer.content || old?.zoom != layer.zoom {
                text.pixelBudget = textBudget
                text.update(value, viewport: viewport, scale: scale * max(1, layer.zoom))
            }
            child = text.root
        case .art(let value):
            if art == nil { clear(); art = StudioArtRenderer() }
            guard let art else { return }
            if resize || old?.content != layer.content || old?.zoom != layer.zoom {
                art.update(value, viewport: viewport, scale: scale * max(1, layer.zoom))
            }
            child = art.root
        }
        if child.superlayer !== root { root.addSublayer(child) }
        child.position = .zero
        let center = layer.center(in: viewport, pointer: pointer)
        root.position = CGPoint(x: center.x, y: viewport.height - center.y)
        root.setAffineTransform(CGAffineTransform(rotationAngle: -layer.angle * .pi/180).scaledBy(x: layer.zoom, y: layer.zoom))
        if resize || old?.motion != layer.motion || old?.duration != layer.duration || old?.amount != layer.amount {
            animate(child, layer: layer, viewport: viewport)
        }
    }

    func move(_ pointer: CGPoint) {
        guard let current, current.respondsToPointer else { return }
        let center = current.center(in: root.bounds.size, pointer: pointer)
        root.position = CGPoint(x: center.x, y: root.bounds.height - center.y)
    }

    private func animate(_ child: CALayer, layer: StudioLayer, viewport: CGSize) {
        child.removeAnimation(forKey: "studio.motion")
        let strength = layer.amount
        let duration = layer.duration
        let animation: CABasicAnimation
        switch layer.motion {
        case .still: return
        case .float:
            let travel = min(viewport.height, viewport.width) * 0.07 * strength
            animation = CABasicAnimation(keyPath: "transform.translation.y")
            animation.fromValue = -travel
            animation.toValue = travel
        case .pulse:
            animation = CABasicAnimation(keyPath: "transform.scale")
            animation.fromValue = 1 - strength * 0.23
            animation.toValue = 1 + strength * 0.23
        case .swing:
            animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = -strength * 0.5
            animation.toValue = strength * 0.5
        case .spin:
            animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = 0
            animation.toValue = -2 * Double.pi
        case .shimmer:
            animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 1
            animation.toValue = 1 - strength
        }
        let spin = layer.motion == .spin
        animation.duration = duration / (spin ? 1 : 2)
        animation.autoreverses = !spin
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: spin ? .linear : .easeInEaseOut)
        animation.preferredFrameRateRange = GraphicsSettings.rate(automatic: 30)
        child.add(animation, forKey: "studio.motion")
    }

    private func clear() {
        text?.stop()
        art?.stop()
        weather?.stop()
        text = nil
        art = nil
        weather = nil
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    func stop() { clear(); root.removeFromSuperlayer() }
}
