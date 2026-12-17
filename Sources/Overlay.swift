import AppKit
import QuartzCore

enum OverlayClock: String, Codable, CaseIterable, Sendable {
    case off, digital, classic, analog
}

enum CursorStyle: String, Codable, CaseIterable, Sendable {
    case none, glow, ripples, trail
}

struct WallpaperOverlay: Codable, Equatable, Sendable {
    var clock: OverlayClock = .off
    var seconds = false
    var date = true
    var x = 0.5
    var y = 0.25
    var size = 1.0
    var cursor: CursorStyle = .none
    var strength = 0.6
    var cursorSize = 1.0
    var cursorDuration = 1.0
    var cursorTint: StudioColor? = nil

    var needsPointer: Bool { cursor != .none && strength > 0 }

    var normalized: Self {
        var result = self
        result.x = x.isFinite ? min(1, max(0, x)) : 0.5
        result.y = y.isFinite ? min(1, max(0, y)) : 0.25
        result.size = size.isFinite ? min(2, max(0.5, size)) : 1
        result.strength = strength.isFinite ? min(1, max(0, strength)) : 0.6
        result.cursorSize = cursorSize.isFinite ? min(2, max(0.5, cursorSize)) : 1
        result.cursorDuration = cursorDuration.isFinite ? min(2, max(0.5, cursorDuration)) : 1
        result.cursorTint = cursorTint?.normalized
        return result
    }
}

// A missing cursor multiplier in an older preset keeps the original look.
extension WallpaperOverlay {
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        clock = try values.decodeIfPresent(OverlayClock.self, forKey: .clock) ?? clock
        seconds = try values.decodeIfPresent(Bool.self, forKey: .seconds) ?? seconds
        date = try values.decodeIfPresent(Bool.self, forKey: .date) ?? date
        x = try values.decodeIfPresent(Double.self, forKey: .x) ?? x
        y = try values.decodeIfPresent(Double.self, forKey: .y) ?? y
        size = try values.decodeIfPresent(Double.self, forKey: .size) ?? size
        cursor = try values.decodeIfPresent(CursorStyle.self, forKey: .cursor) ?? cursor
        strength = try values.decodeIfPresent(Double.self, forKey: .strength) ?? strength
        cursorSize = try values.decodeIfPresent(Double.self, forKey: .cursorSize) ?? cursorSize
        cursorDuration = try values.decodeIfPresent(Double.self, forKey: .cursorDuration) ?? cursorDuration
        cursorTint = try values.decodeIfPresent(StudioColor.self, forKey: .cursorTint)
    }
}

// One independently positioned clock and a bounded pool of transient effects.
// Coordinates arriving from the editor are right/down. The actual host is an
// unflipped AppKit layer, and mouse coordinates arrive normalized right/up.
@MainActor
final class OverlayRenderer {
    private let host: CALayer
    private var settings = WallpaperOverlay()
    private var running: Bool
    private var bounds = CGRect.zero
    private var scale: CGFloat = 1
    private var clock: CALayer?
    private var timeText: CATextLayer?
    private var dayText: CATextLayer?
    private var hands: [CALayer] = []
    private var clockDate = Date()
    private var timer: Timer?
    private var timeChanges = [NSObjectProtocol]()
    private static let easing = CAMediaTimingFunction(name: .easeInEaseOut)
    private var pool: [CALayer] = []
    private var next = 0
    private var lastPosition: CGPoint?
    private var trailOrigin = CGPoint.zero
    private var lastEvent: CFTimeInterval = 0
    private lazy var dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter
    }()

    init(host: CALayer, running: Bool) {
        self.host = host
        self.running = running
    }

    func update(_ value: WallpaperOverlay) {
        let resized = host.bounds != bounds || host.contentsScale != scale
        let previous = settings
        settings = value
        bounds = host.bounds
        scale = max(1, host.contentsScale)
        // Let existing waves and strokes finish their own fades as sliders
        // change. New samples pick up the current values without a pool reset.
        if resized || previous.cursor != value.cursor || (previous.needsPointer && !value.needsPointer) {
            clearCursor()
        } else if previous.cursorTint != value.cursorTint {
            pool.forEach(applyCursorColor)
        }
        let rebuild = resized || previous.clock != value.clock || previous.date != value.date
            || previous.size != value.size || previous.seconds != value.seconds
        if rebuild {
            clearClock()
            if value.clock != .off, !bounds.isEmpty {
                if previous.clock == .off { clockDate = Date() }
                buildClock()
                refreshTime()
            }
        }
        if let clock, rebuild || previous.x != value.x || previous.y != value.y {
            let margin = min(bounds.width, bounds.height) * 0.018
            let dx = clock.bounds.width / 2 + margin
            let dy = clock.bounds.height / 2 + margin
            clock.position = CGPoint(x: bounds.minX + min(bounds.width - dx, max(dx, value.x * bounds.width)),
                                     y: bounds.minY + min(bounds.height - dy, max(dy, (1 - value.y) * bounds.height)))
        }
    }

    func setRunning(_ value: Bool) {
        guard running != value else { return }
        running = value
        if running {
            refreshTime()
        } else {
            timer?.invalidate()
            timer = nil
            clearCursor()
        }
    }

    func stop() {
        running = false
        clearClock()
        clearCursor()
    }

    private func clearClock() {
        for token in timeChanges { NotificationCenter.default.removeObserver(token) }
        timeChanges.removeAll()
        timer?.invalidate()
        timer = nil
        clock?.removeFromSuperlayer()
        clock = nil
        timeText = nil
        dayText = nil
        hands.removeAll()
    }

    private func buildClock() {
        for event in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            timeChanges.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.clock != nil else { return }
                    self.dayFormatter.timeZone = .autoupdatingCurrent
                    self.clockDate = Date()
                    self.refreshTime()
                }
            })
        }
        let unit = min(bounds.width / 1440, bounds.height / 900) * settings.size
        let analog = settings.clock == .analog
        let classic = settings.clock == .classic
        let fontSize = (classic ? 130 : 114) * unit
        let height = analog ? 194 * unit : fontSize * 1.26
        let dateHeight = settings.date ? 34 * unit : 0
        let width = analog ? max(height, settings.date ? 360 * unit : 0)
                           : (settings.seconds ? 595 : 395) * unit
        let layer = CALayer()
        layer.name = "OverlayClock"
        layer.zPosition = 2.5
        layer.bounds = CGRect(x: 0, y: 0, width: width, height: height + dateHeight)
        clock = layer
        host.addSublayer(layer)

        if analog {
            makeDial(layer, diameter: height, unit: unit)
        } else {
            let standard = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .light)
            let font = classic ? (NSFont(name: "Didot", size: fontSize)
                                  ?? NSFont(name: "TimesNewRomanPSMT", size: fontSize)
                                  ?? standard) : standard
            timeText = label(in: layer, frame: CGRect(x: 0, y: dateHeight, width: width, height: height),
                             font: font, unit: unit, name: "Time")
        }
        if settings.date {
            dayText = label(in: layer, frame: CGRect(x: 0, y: 0, width: width, height: dateHeight),
                            font: .systemFont(ofSize: 21 * unit, weight: .medium), unit: unit, name: "Date")
        }
    }

    private func label(in parent: CALayer, frame: CGRect, font: NSFont, unit: CGFloat, name: String) -> CATextLayer {
        let label = CATextLayer()
        label.name = name
        label.alignmentMode = .center
        label.font = font
        label.fontSize = font.pointSize
        label.foregroundColor = CGColor(gray: 1, alpha: 0.98)
        label.contentsScale = scale
        label.frame = frame
        label.shadowColor = CGColor(gray: 0, alpha: 1)
        label.shadowOffset = CGSize(width: 0, height: -2 * unit)
        label.shadowRadius = 7 * unit
        label.shadowOpacity = 0.52
        parent.addSublayer(label)
        return label
    }

    private func makeDial(_ parent: CALayer, diameter: CGFloat, unit: CGFloat) {
        let dial = CALayer()
        dial.name = "Dial"
        dial.frame = CGRect(x: (parent.bounds.width - diameter) / 2, y: parent.bounds.height - diameter,
                            width: diameter, height: diameter)
        dial.cornerRadius = diameter / 2
        dial.backgroundColor = CGColor(gray: 0.08, alpha: 0.28)
        dial.borderColor = CGColor(gray: 1, alpha: 0.42)
        dial.borderWidth = unit
        parent.addSublayer(dial)
        let center = CGPoint(x: diameter / 2, y: diameter / 2)
        for major in [false, true] {
            let path = CGMutablePath()
            for index in 0..<60 where index.isMultiple(of: 5) == major {
                let angle = Double(index) * .pi / 30
                let outer = diameter / 2 - 7 * unit
                let inner = outer - (major ? 11 : 4) * unit
                path.move(to: CGPoint(x: center.x + outer * cos(angle), y: center.y + outer * sin(angle)))
                path.addLine(to: CGPoint(x: center.x + inner * cos(angle), y: center.y + inner * sin(angle)))
            }
            let ticks = CAShapeLayer()
            ticks.frame = dial.bounds
            ticks.path = path
            ticks.strokeColor = CGColor(gray: 1, alpha: major ? 0.98 : 0.56)
            ticks.lineCap = .round
            ticks.lineWidth = (major ? 3 : 1.2) * unit
            dial.addSublayer(ticks)
        }
        let accent = CGColor(red: 1, green: 0.43, blue: 0.27, alpha: 1)
        for i in 0..<(settings.seconds ? 3 : 2) {
            let hand = CALayer()
            hand.name = ["Hour", "Minute", "Second"][i]
            let w = [7.0, 4.5, 2.0][i] * unit
            hand.bounds = CGRect(x: 0, y: 0, width: w, height: [54.0, 81.0, 98.0][i] * unit)
            hand.anchorPoint = CGPoint(x: 0.5, y: i == 2 ? 0.16 : 0.08)
            hand.position = center
            hand.cornerRadius = w / 2
            hand.backgroundColor = i == 2 ? accent : CGColor(gray: 1, alpha: 1)
            dial.addSublayer(hand)
            hands.append(hand)
        }
        let pin = CALayer()
        pin.bounds = CGRect(x: 0, y: 0, width: 10 * unit, height: 10 * unit)
        pin.cornerRadius = 5 * unit
        pin.backgroundColor = settings.seconds ? accent : CGColor(gray: 1, alpha: 1)
        pin.position = center
        dial.addSublayer(pin)
    }

    private func refreshTime() {
        guard clock != nil else { return }
        timer?.invalidate()
        timer = nil
        if running { clockDate = Date() }
        let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute, .second], from: clockDate)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        let second = settings.seconds ? (parts.second ?? 0) : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let timeText {
            timeText.string = settings.seconds ? String(format: "%02d:%02d:%02d", hour, minute, second)
                                              : String(format: "%02d:%02d", hour, minute)
        }
        if let dayText {
            let text = dayFormatter.string(from: clockDate)
            let title = text.prefix(1).uppercased() + text.dropFirst()
            if dayText.string as? String != title { dayText.string = title }
        }
        let minutes = Double(minute) + Double(second) / 60
        let turns = [(Double(hour % 12) + minutes / 60) / 12, minutes / 60, Double(second) / 60]
        for (index, hand) in hands.enumerated() {
            hand.setAffineTransform(CGAffineTransform(rotationAngle: -2 * .pi * turns[index]))
        }
        CATransaction.commit()
        guard running else { return }
        // Re-anchor to the next wall-clock boundary every time. A late fire
        // or a wake from sleep can never accumulate drift.
        let interval: TimeInterval = settings.seconds ? 1 : 60
        let next = (floor(clockDate.timeIntervalSince1970 / interval) + 1) * interval
        let tick = Timer(fire: Date(timeIntervalSince1970: next), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTime() }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    // Resolve the palette on creation and on colour changes, never per
    // pointer event. Existing waves and trails keep their animation phase.
    private func applyCursorColor(_ layer: CALayer) {
        let tint = settings.cursorTint?.normalized
        func highlight(_ color: StudioColor, amount: Double, alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: color.red + amount * (1 - color.red),
                    green: color.green + amount * (1 - color.green),
                    blue: color.blue + amount * (1 - color.blue), alpha: alpha)
        }
        switch settings.cursor {
        case .none: break
        case .glow:
            guard let glow = layer as? CAGradientLayer else { return }
            if let tint {
                glow.colors = [highlight(tint, amount: 0.55, alpha: 0.92),
                               highlight(tint, amount: 0, alpha: 0.46), highlight(tint, amount: 0, alpha: 0)]
            } else {
                glow.colors = [CGColor(gray: 1, alpha: 0.92), CGColor(red: 0.53, green: 0.85, blue: 1, alpha: 0.46),
                               CGColor(red: 0.32, green: 0.70, blue: 1, alpha: 0)]
            }
        case .ripples:
            layer.borderColor = tint?.cgColor ?? CGColor(red: 0.82, green: 0.95, blue: 1, alpha: 1)
        case .trail:
            layer.backgroundColor = tint.map { highlight($0, amount: 0.34) }
                ?? CGColor(red: 0.84, green: 0.96, blue: 1, alpha: 1)
            layer.shadowColor = tint?.cgColor ?? CGColor(red: 0.28, green: 0.78, blue: 1, alpha: 1)
        }
    }

    private func clearCursor() {
        pool.forEach {
            $0.removeAllAnimations()
            $0.removeFromSuperlayer()
        }
        pool.removeAll()
        lastPosition = nil
        lastEvent = 0
        next = 0
    }

    func move(_ pointer: CGPoint, visible: Bool, at now: CFTimeInterval = CACurrentMediaTime()) {
        guard running, settings.needsPointer, !bounds.isEmpty else { return }
        guard visible else { lastPosition = nil; return }
        let position = CGPoint(x: bounds.midX + pointer.x * bounds.width / 2,
                               y: bounds.midY + pointer.y * bounds.height / 2)
        guard position != lastPosition else { return }
        let delta = now - lastEvent
        let unit = min(bounds.width, bounds.height) / 900
        let thickness = unit * settings.cursorSize
        let strength = settings.strength
        let style = settings.cursor
        let capacity = style == .glow ? 1 : (style == .ripples ? 8 : 16)
        let lifetime = (style == .glow ? 0.52 : (style == .ripples ? 0.8 : 0.42)) * settings.cursorDuration
        // Longer fades must fit the same small pool. Extend the current line
        // up to the latest sample instead of cutting off still-visible tails.
        let spacing = lifetime / Double(capacity)
        if style == .ripples && !pool.isEmpty && delta < max(0.11, spacing) { return }
        let extend = style == .trail && lastPosition != nil && delta < spacing
        let index = extend ? (next + capacity - 1) % capacity : next
        if pool.count <= index {
            let effect: CALayer
            if style == .glow {
                let glow = CAGradientLayer()
                glow.type = .radial
                glow.startPoint = CGPoint(x: 0.5, y: 0.5)
                glow.endPoint = CGPoint(x: 1, y: 1)
                glow.locations = [0, 0.26, 1]
                effect = glow
            } else {
                effect = CALayer()
            }
            applyCursorColor(effect)
            effect.name = "Cursor"
            effect.zPosition = 2.3
            effect.opacity = 0
            pool.append(effect)
            host.addSublayer(effect)
        }
        let layer = pool[index]
        switch style {
        case .none: return
        case .glow:
            let diameter = (130 + strength * 210) * thickness
            layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            layer.position = position
        case .ripples:
            let diameter = (98 + strength * 125) * thickness
            layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            layer.position = position
            layer.cornerRadius = diameter / 2
            layer.borderWidth = (1.7 + strength * 2.7) * thickness
            let expand = CABasicAnimation(keyPath: "transform.scale")
            expand.fromValue = 0.08
            expand.toValue = 1
            expand.duration = lifetime
            expand.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(expand, forKey: "expand")
        case .trail:
            if !extend { trailOrigin = delta < 0.18 ? lastPosition ?? position : position }
            var length = hypot(position.x - trailOrigin.x, position.y - trailOrigin.y)
            if length > unit * 260 { trailOrigin = position; length = 0 }
            let origin = trailOrigin
            let radius = thickness * (1.2 + strength * 3.2)
            layer.bounds = CGRect(x: 0, y: 0, width: length + radius * 2, height: radius * 2)
            layer.position = CGPoint(x: (position.x + origin.x) / 2, y: (position.y + origin.y) / 2)
            layer.setAffineTransform(CGAffineTransform(rotationAngle: atan2(position.y - origin.y, position.x - origin.x)))
            layer.cornerRadius = radius
            layer.shadowRadius = 3 * radius
            layer.shadowOpacity = 0.88
            layer.shadowOffset = .zero
        }
        lastPosition = position
        guard !extend else { return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [strength, strength * 0.85, 0]
        fade.keyTimes = [0, 0.25, 1]
        fade.duration = lifetime
        fade.timingFunctions = [Self.easing, Self.easing]
        layer.add(fade, forKey: "fade")
        next = (next + 1) % capacity
        lastEvent = now
    }
}
