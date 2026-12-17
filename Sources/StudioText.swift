import AppKit
import CoreText
import QuartzCore

struct StudioText: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case text, digital, analog, date, weekday, countdown
        var title: String {
            switch self {
            case .text: L("Текст")
            case .digital: L("Цифровые часы")
            case .analog: L("Стрелочные часы")
            case .date: L("Дата")
            case .weekday: L("День недели")
            case .countdown: L("Обратный отсчёт")
            }
        }
    }

    enum Style: String, Codable, CaseIterable, Sendable {
        case clean, editorial, rounded, mono, poster, glass
        var title: String {
            switch self {
            case .clean: L("Минимализм")
            case .editorial: L("Журнал")
            case .rounded: L("Мягкий")
            case .mono: L("Терминал")
            case .poster: L("Плакат")
            case .glass: L("Стекло")
            }
        }
    }

    enum Alignment: String, Codable, CaseIterable, Sendable {
        case left, center, right
        var title: String {
            switch self {
            case .left: L("Слева")
            case .center: L("По центру")
            case .right: L("Справа")
            }
        }
        fileprivate var fraction: CGFloat {
            switch self { case .left: 0; case .center: 0.5; case .right: 1 }
        }
    }

    var kind: Kind = .text
    var style: Style = .clean
    var text = L("Ваш текст")
    var caption = ""
    var showDate = false
    var fontName = ""
    var captionFontName = ""
    var fontSize = 76.0
    var captionSize = 22.0
    var bold = false
    var italic = false
    var tracking = 0.0
    var lineSpacing = 6.0
    var alignment: Alignment = .center
    var color: StudioColor = .white
    var captionColor = StudioColor(0xe4efff)
    var background = StudioColor(0x121724)
    var backgroundOpacity = 0.0
    var radius = 22.0
    var shadow = 0.35
    var seconds = false
    var twelveHour = false
    var longDate = true
    var deadline = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: Date())) ?? Date()
    var finishedText = L("Событие наступило")

    // A style changes visual choices only. Text, dates, sizes and alignment
    // survive switching between presets or customising a preset afterwards.
    mutating func apply(_ style: Style) {
        self.style = style
        fontName = ""
        captionFontName = ""
        italic = false
        bold = style == .poster
        func palette(_ title: Int, _ subtitle: Int, _ background: Int,
                     opacity: Double, radius: Double, shadow: Double, tracking: Double, spacing: Double) {
            color = StudioColor(title)
            captionColor = StudioColor(subtitle)
            self.background = StudioColor(background)
            backgroundOpacity = opacity
            self.radius = radius
            self.shadow = shadow
            self.tracking = tracking
            lineSpacing = spacing
        }
        switch style {
        case .clean:
            palette(0xffffff, 0xe4efff, 0x121724, opacity: 0, radius: 22, shadow: 0.35, tracking: 0, spacing: 6)
        case .editorial:
            palette(0xfff9e9, 0xf3cb87, 0x241d1c, opacity: 0.52, radius: 4, shadow: 0.24, tracking: -1, spacing: 8)
        case .rounded:
            palette(0xffffff, 0xaaffdc, 0x123933, opacity: 0.76, radius: 48, shadow: 0.14, tracking: 0, spacing: 6)
        case .mono:
            palette(0xb7ffd4, 0x68d8f0, 0x081d23, opacity: 0.88, radius: 10, shadow: 0, tracking: 2, spacing: 8)
        case .poster:
            palette(0x160f0c, 0x512317, 0xff955d, opacity: 0.97, radius: 0, shadow: 0, tracking: -2, spacing: 0)
        case .glass:
            palette(0xffffff, 0xd5e6ff, 0x263855, opacity: 0.48, radius: 32, shadow: 0.28, tracking: 0, spacing: 4)
        }
    }

    var normalized: Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        func limited(_ raw: String, _ count: Int) -> String {
            String(raw.unicodeScalars.prefix(count))
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\0", with: "")
        }
        var result = self
        result.text = limited(text, 4096)
        result.caption = limited(caption, 1024)
        result.finishedText = limited(finishedText, 256)
        result.fontName = limited(fontName, 160)
        result.captionFontName = limited(captionFontName, 160)
        result.fontSize = clamp(fontSize, 12...320, 76)
        result.captionSize = clamp(captionSize, 8...120, 22)
        result.tracking = clamp(tracking, -8...32, 0)
        result.lineSpacing = clamp(lineSpacing, 0...60, 6)
        result.color = color.normalized
        result.captionColor = captionColor.normalized
        result.background = background.normalized
        result.backgroundOpacity = clamp(backgroundOpacity, 0...1, 0)
        result.radius = clamp(radius, 0...120, 22)
        result.shadow = clamp(shadow, 0...1, 0.35)
        let seconds = deadline.timeIntervalSinceReferenceDate
        result.deadline = seconds.isFinite ? min(.distantFuture, max(.distantPast, deadline)) : .distantPast
        return result
    }

    @MainActor func size(viewport: CGSize) -> CGSize {
        StudioTextRenderer.size(self, viewport: viewport)
    }
}

// Build the displayed strings and next wall-clock boundary together. A one-shot
// timer can then skip a full day, or stop altogether once a deadline has passed.
extension StudioText {
    struct Display {
        var headline: String
        var subtitle: String
        var angles = [CGFloat]()
        var next: Date?
    }

    func display(at date: Date, zone: TimeZone = NSTimeZone.default) -> Display {
        var result = Display(headline: "", subtitle: caption)
        if kind == .text {
            result.headline = text
            return result
        }
        let step: TimeInterval = seconds ? 1 : 60
        func digits(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }
        if kind == .countdown {
            let left = deadline.timeIntervalSince(date)
            guard left > 0, left.isFinite else {
                result.headline = finishedText.isEmpty ? L("Событие наступило") : finishedText
                return result
            }
            // Round up to the displayed precision. With seconds hidden the
            // last minute reads 00:01, and the final tick is at the deadline.
            let steps = ceil(left / step)
            let total = Int(min(steps * step, 400_000_000_000))
            let days = total / 86400
            let prefix = days == 0 ? "" : L("{0} дн.  ", days)
            let pair = digits(total / 3600 % 24) + ":" + digits(total / 60 % 60)
            result.headline = prefix + pair + (seconds ? ":" + digits(total % 60) : "")
            result.next = deadline.addingTimeInterval(-(steps - 1) * step)
            return result
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0, second = seconds ? parts.second ?? 0 : 0
        let year = parts.year ?? 0, month = parts.month ?? 1, day = parts.day ?? 1
        let weekday = (parts.weekday ?? 1) - 1
        let full = [L("Воскресенье"), L("Понедельник"), L("Вторник"), L("Среда"), L("Четверг"), L("Пятница"), L("Суббота")]
        let short = [L("Вс"), L("Пн"), L("Вт"), L("Ср"), L("Чт"), L("Пт"), L("Сб")]
        let months = [L("января"), L("февраля"), L("марта"), L("апреля"), L("мая"), L("июня"),
                      L("июля"), L("августа"), L("сентября"), L("октября"), L("ноября"), L("декабря")]
        let dayMonth: String, numeric: String, complete: String
        switch AppLanguage.code {
        case "zh-Hans":
            dayMonth = "\(month)月\(day)日"
            numeric = "\(year)/\(digits(month))/\(digits(day))"
            complete = "\(year)年\(dayMonth)"
        case "en":
            dayMonth = "\(months[month - 1]) \(day)"
            numeric = "\(digits(month))/\(digits(day))/\(year)"
            complete = "\(dayMonth), \(year)"
        default:
            dayMonth = "\(day) \(months[month - 1])"
            numeric = "\(digits(day)).\(digits(month)).\(year)"
            complete = "\(dayMonth) \(year)"
        }
        if kind == .date || kind == .weekday {
            if kind == .date { result.headline = longDate ? complete : numeric }
            else { result.headline = longDate ? full[weekday] : short[weekday] }
            result.next = calendar.dateInterval(of: .day, for: date)?.end
            return result
        }
        result.next = Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / step) + 1) * step)
        if kind == .digital {
            let h = twelveHour ? (hour + 11) % 12 + 1 : hour
            let suffix = twelveHour ? (hour < 12 ? " AM" : " PM") : ""
            result.headline = "\(digits(h)):\(digits(minute))" + (seconds ? ":" + digits(second) : "") + suffix
        } else {
            // In AppKit's Y-up coordinates a clockwise turn is negative.
            let m = CGFloat(minute) + CGFloat(second) / 60
            result.angles = [-(CGFloat(hour % 12) + m / 60) * .pi / 6, -m * .pi / 30]
            if seconds { result.angles.append(-CGFloat(second) * .pi / 30) }
        }
        if showDate {
            let subtitleDate = AppLanguage.code == "zh-Hans" ? "\(dayMonth) \(full[weekday])" : "\(full[weekday]), \(dayMonth)"
            let line = longDate ? subtitleDate : numeric
            result.subtitle = caption.isEmpty ? line : caption + "\n" + line
        }
        return result
    }
}

@MainActor
private extension StudioText {
    func font(secondary: Bool) -> NSFont {
        let size = secondary ? captionSize : fontSize
        let name = secondary ? captionFontName : fontName
        if !name.isEmpty, let font = NSFont(name: name, size: size)
            ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) {
            return secondary ? font : styled(font)
        }
        let weight: NSFont.Weight = secondary ? .medium : bold ? .bold : .regular
        let fallback = NSFont.systemFont(ofSize: size, weight: weight)
        let numeric = !secondary && (kind == .digital || kind == .countdown)
        let base = numeric ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : fallback
        let face: NSFont
        switch style {
        case .editorial where !secondary:
            face = NSFont(name: "Georgia", size: size) ?? NSFont(name: "TimesNewRomanPSMT", size: size) ?? base
        case .rounded:
            if let descriptor = base.fontDescriptor.withDesign(.rounded) {
                face = NSFont(descriptor: descriptor, size: size) ?? base
            } else { face = base }
        case .mono:
            face = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .poster where !secondary && bold:
            face = NSFont.systemFont(ofSize: size, weight: .black)
        default:
            face = base
        }
        return secondary ? face : styled(face)
    }

    private func styled(_ base: NSFont) -> NSFont {
        var font = base
        if bold && !font.fontDescriptor.symbolicTraits.contains(.bold) {
            font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        }
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }
}

// Measure in the reference coordinate system so that line breaks, ink,
// alignment and the editor's selection frame stay identical on all displays.
@MainActor
private struct StudioParagraph {
    private struct Row {
        let line: CTLine
        let width, left, ascent, descent: CGFloat
    }
    private var rows = [Row]()
    private var spacing: CGFloat
    private var align: CGFloat
    private(set) var size: CGSize = .zero

    init(_ text: String, settings: StudioText, secondary: Bool, width: CGFloat) {
        let font = settings.font(secondary: secondary)
        let foreground = secondary ? settings.captionColor : settings.color
        spacing = secondary ? max(2, settings.captionSize * 0.13) : settings.lineSpacing
        align = settings.alignment.fraction
        let tracking = secondary ? (settings.style == .editorial ? 1.4 : 0.3) : settings.tracking
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .kern: max(-font.pointSize * 0.18, tracking),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): foreground.cgColor
        ]
        let automatic = !secondary && settings.kind != .text
        // Explicit blank lines are layout, not leading/trailing whitespace.
        for paragraph in text.components(separatedBy: .newlines) {
            let string = NSAttributedString(string: paragraph.isEmpty ? " " : paragraph, attributes: attributes)
            let setter = CTTypesetterCreateWithAttributedString(string)
            var cursor = 0
            while cursor < string.length {
                var count = string.length - cursor
                if !automatic {
                    count = CTTypesetterSuggestLineBreak(setter, cursor, width)
                    if count == 0 { count = CTTypesetterSuggestClusterBreak(setter, cursor, width) }
                }
                guard count > 0 else { break }
                let line = CTTypesetterCreateLine(setter, CFRange(location: cursor, length: count))
                let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
                let advance = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
                let left = ink.isNull ? 0 : min(0, ink.minX)
                let w = max(advance, ink.isNull ? 0 : ink.maxX) - left
                let ascent = max(font.ascender, ink.isNull ? 0 : ink.maxY)
                let descent = max(-font.descender, ink.isNull ? 0 : -ink.minY)
                rows.append(Row(line: line, width: w, left: left, ascent: ascent, descent: descent))
                size.width = max(size.width, w)
                size.height += ascent + descent + (rows.count > 1 ? spacing : 0)
                cursor += count
            }
        }
        if automatic && (settings.kind == .digital || settings.kind == .countdown) {
            // Reserve enough room for the digits in a proportional custom face.
            let placeholder = String(text.map { $0.isNumber ? Character("8") : $0 })
            let sample = CTLineCreateWithAttributedString(NSAttributedString(string: placeholder, attributes: attributes))
            size.width = max(size.width, CTLineGetTypographicBounds(sample, nil, nil, nil))
        }
        size.width = ceil(max(4, size.width) + 4)
        size.height = ceil(max(4, size.height) + 4)
    }

    func image(points: CGSize, scale: CGFloat, budget: Int) -> CGImage? {
        guard budget > 0 else { return nil }
        // Integer dimensions must respect the limit even for very thin lines.
        let factor = min(scale, 4096 / max(1, points.width, points.height),
                         sqrt(CGFloat(budget) / max(1, points.width * points.height)))
        let width = min(budget, max(1, Int(ceil(points.width * factor))))
        let height = min(budget / width, max(1, Int(ceil(points.height * factor))))
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setAllowsFontSmoothing(false)
        ctx.textMatrix = .identity
        ctx.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        var y = size.height - 2
        for row in rows {
            y -= row.ascent
            ctx.textPosition = CGPoint(x: 2 + (size.width - 4 - row.width) * align - row.left, y: y)
            CTLineDraw(row.line, ctx)
            y -= spacing + row.descent
        }
        return ctx.makeImage()
    }
}

@MainActor
private struct StudioTextLayout {
    let title: StudioParagraph?
    let subtitle: StudioParagraph?
    let titleFrame, subtitleFrame: CGRect
    let size: CGSize
    let unit: CGFloat

    init(_ value: StudioText, display: StudioText.Display, viewport: CGSize) {
        let scale = min(viewport.width / 1440, viewport.height / 900)
        let padded = value.backgroundOpacity > 0
        let dx = padded ? min(56, max(14, value.fontSize * 0.37)) : 0
        let dy = padded ? min(44, max(10, value.fontSize * 0.24)) : 0
        let limit = viewport.width / scale * 0.94 - dx * 2
        let first = value.kind == .analog ? nil :
            StudioParagraph(display.headline, settings: value, secondary: false, width: limit)
        let second = display.subtitle.isEmpty ? nil :
            StudioParagraph(display.subtitle, settings: value, secondary: true, width: limit)
        let diameter = value.fontSize * 2.8
        let a = first?.size ?? CGSize(width: diameter, height: diameter)
        let b = second?.size ?? .zero
        let gap = second == nil ? 0 : max(6, min(30, value.fontSize * 0.13))
        let width = max(a.width, b.width)
        let outer = CGSize(width: width + dx * 2, height: a.height + gap + b.height + dy * 2)
        let fit = min(scale, viewport.width * 0.94 / outer.width, viewport.height * 0.94 / outer.height)
        func frame(_ block: CGSize, y: CGFloat) -> CGRect {
            CGRect(x: (dx + (width - block.width) * value.alignment.fraction) * fit,
                   y: (dy + y) * fit, width: block.width * fit, height: block.height * fit)
        }
        title = first
        subtitle = second
        titleFrame = frame(a, y: gap + b.height)
        subtitleFrame = frame(b, y: 0)
        size = CGSize(width: outer.width * fit, height: outer.height * fit)
        unit = fit
    }
}

@MainActor
final class StudioTextRenderer {
    let root = CALayer()
    // The parent sets a per-layer allowance before update(). Invalidate the
    // cached layout without drawing the previous settings a second time.
    var pixelBudget = 4_000_000 {
        didSet {
            pixelBudget = min(4_000_000, max(0, pixelBudget))
            if oldValue != pixelBudget { last = nil }
        }
    }
    private let card = CAGradientLayer()
    private let title = CALayer()
    private let subtitle = CALayer()
    private var titlePixels = 0
    private var captionPixels = 0
    private let dial = CALayer()
    private var hands = [CALayer]()
    private var settings: StudioText?
    private var viewport = CGSize.zero
    private var scale: CGFloat = 1
    private var running = true
    private var shown = Date()
    private var last: StudioText.Display?
    private var timer: Timer?
    private var observers = [NSObjectProtocol]()
    var nextFire: Date? { timer?.fireDate }

    init() {
        root.name = "StudioText"
        card.name = "StudioCard"
        title.name = "StudioTitle"
        subtitle.name = "StudioCaption"
        dial.name = "StudioFace"
    }

    isolated deinit {
        timer?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private static func valid(_ viewport: CGSize) -> Bool {
        (1...65536).contains(viewport.width) && (1...65536).contains(viewport.height)
    }

    static func size(_ value: StudioText, viewport: CGSize) -> CGSize {
        guard valid(viewport) else { return .zero }
        let clean = value.normalized
        return StudioTextLayout(clean, display: clean.display(at: Date()), viewport: viewport).size
    }

    func update(_ value: StudioText, viewport: CGSize, scale: CGFloat) {
        let clean = value.normalized
        let factor = scale.isFinite ? min(16, max(1, scale)) : 1
        guard last == nil || settings != clean || self.viewport != viewport || self.scale != factor else { return }
        guard Self.valid(viewport) else {
            reset()
            return
        }
        let changedKind = settings?.kind != clean.kind
        settings = clean
        self.viewport = viewport
        self.scale = factor
        if changedKind { observeTime() }
        redraw(force: true)
    }

    func setRunning(_ running: Bool) {
        guard self.running != running else { return }
        self.running = running
        observeTime()
        if running { redraw(force: true) }
    }

    func stop() {
        running = false
        reset()
    }

    private func reset() {
        settings = nil
        last = nil
        observeTime()
        root.sublayers = nil
        root.bounds = .zero
        title.contents = nil
        subtitle.contents = nil
        dial.sublayers = nil
        hands.removeAll()
    }

    private func observeTime() {
        timer?.invalidate()
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        guard running, let settings, settings.kind != .text else { return }
        let events: [Notification.Name] = [.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged]
        for event in events {
            observers.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.running else { return }
                    self.redraw(force: false)
                }
            })
        }
    }

    private func redraw(force: Bool) {
        timer?.invalidate()
        timer = nil
        guard let value = settings else { return }
        if running { shown = Date() }
        let display = value.display(at: shown)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if force || display.headline != last?.headline || display.subtitle != last?.subtitle {
            let layout = StudioTextLayout(value, display: display, viewport: viewport)
            if card.superlayer == nil {
                for child in [card, title, subtitle, dial] { root.addSublayer(child) }
            }
            // The editor owns position, transform, alpha and stacking order.
            root.bounds = CGRect(origin: .zero, size: layout.size)
            configureCard(value, unit: layout.unit)
            for layer in [title, subtitle, dial] {
                layer.shadowOpacity = Float(value.shadow)
                layer.shadowRadius = 5 * layout.unit
                layer.shadowOffset = CGSize(width: 0, height: -2 * layout.unit)
                layer.shadowColor = CGColor(gray: 0, alpha: 1)
            }
            // Share raster density across both blocks. The analog dial is vector art.
            let a = layout.title == nil ? 0 : layout.titleFrame.width * layout.titleFrame.height
            let b = layout.subtitle == nil ? 0 : layout.subtitleFrame.width * layout.subtitleFrame.height
            let captionBudget = b == 0 ? 0 : a == 0 ? pixelBudget :
                min(max(0, pixelBudget - 1), max(1, Int(CGFloat(pixelBudget) * b / (a + b))))
            render(layout.title, frame: layout.titleFrame, in: title, budget: pixelBudget - captionBudget,
                   pixels: &titlePixels, changed: force || display.headline != last?.headline)
            render(layout.subtitle, frame: layout.subtitleFrame, in: subtitle, budget: captionBudget,
                   pixels: &captionPixels, changed: force || display.subtitle != last?.subtitle)
            if value.kind == .analog {
                if force || hands.isEmpty || layout.titleFrame != dial.frame {
                    buildDial(value, frame: layout.titleFrame)
                }
            } else if !hands.isEmpty {
                dial.sublayers = nil
                dial.isHidden = true
                hands.removeAll()
            }
        }
        for (hand, angle) in zip(hands, display.angles) {
            hand.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        }
        CATransaction.commit()
        last = display
        guard running, let next = display.next else { return }
        let tick = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                self.redraw(force: false)
            }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    private func configureCard(_ value: StudioText, unit: CGFloat) {
        card.isHidden = value.backgroundOpacity == 0
        guard !card.isHidden else { return }
        card.frame = root.bounds
        card.cornerCurve = .continuous
        card.cornerRadius = min(value.radius * unit, min(card.bounds.width, card.bounds.height) * 0.5)
        let glass = value.style == .glass
        let base = value.background
        let highlight = glass ? StudioColor(red: 0.28 + base.red * 0.72,
                                            green: 0.28 + base.green * 0.72,
                                            blue: 0.28 + base.blue * 0.72) : base
        card.startPoint = CGPoint(x: 0.15, y: 1)
        card.endPoint = CGPoint(x: 0.85, y: 0)
        card.colors = [highlight.cgColor, base.cgColor]
        card.opacity = Float(value.backgroundOpacity)
        card.borderWidth = glass || value.style == .mono ? 1.4 * unit : 0
        card.borderColor = value.captionColor.cgColor.copy(alpha: glass ? 0.7 : 0.3)
    }

    private func render(_ paragraph: StudioParagraph?, frame: CGRect, in layer: CALayer, budget: Int,
                        pixels: inout Int, changed: Bool) {
        guard let paragraph else {
            pixels = 0
            layer.contents = nil
            layer.isHidden = true
            return
        }
        let resized = layer.bounds.size != frame.size
        layer.isHidden = false
        layer.frame = frame
        layer.contentsScale = scale
        if !changed, !resized, layer.contents != nil, pixels <= budget { return }
        let image = paragraph.image(points: frame.size, scale: scale, budget: budget)
        pixels = image.map { $0.width * $0.height } ?? 0
        layer.contents = image
    }

    private func buildDial(_ value: StudioText, frame: CGRect) {
        dial.isHidden = false
        dial.frame = frame
        dial.sublayers = nil
        hands.removeAll()
        let diameter = frame.width
        let center = CGPoint(x: diameter * 0.5, y: diameter * 0.5)
        let stroke = value.color.cgColor
        let accent = value.captionColor.cgColor
        let heavy = value.bold || value.style == .poster
        let squared = value.style == .mono || value.style == .poster
        let numbered = value.style == .editorial || value.style == .rounded || value.style == .mono
        let edge = CAShapeLayer()
        edge.frame = dial.bounds
        edge.path = CGPath(ellipseIn: dial.bounds.insetBy(dx: diameter * 0.012, dy: diameter * 0.012), transform: nil)
        edge.fillColor = value.style == .glass ? stroke.copy(alpha: 0.075) : nil
        edge.strokeColor = stroke.copy(alpha: value.style == .clean ? 0.2 : 0.6)
        edge.lineWidth = diameter * (heavy ? 0.012 : 0.005)
        dial.addSublayer(edge)
        for major in [false, true] {
            let path = CGMutablePath()
            for i in 0..<60 where i.isMultiple(of: 5) == major {
                let angle = CGFloat(i) * .pi / 30
                let outer = diameter * 0.45
                let inner = diameter * (major ? (numbered ? 0.415 : 0.39) : 0.437)
                path.move(to: CGPoint(x: center.x + outer * sin(angle), y: center.y + outer * cos(angle)))
                path.addLine(to: CGPoint(x: center.x + inner * sin(angle), y: center.y + inner * cos(angle)))
            }
            let ticks = CAShapeLayer()
            ticks.frame = dial.bounds
            ticks.path = path
            ticks.strokeColor = major ? stroke : stroke.copy(alpha: 0.45)
            ticks.lineCap = squared ? .butt : .round
            ticks.lineWidth = diameter * (major ? (heavy ? 0.024 : 0.014) : 0.005)
            dial.addSublayer(ticks)
        }
        if numbered {
            let font = NSFontManager.shared.convert(value.font(secondary: false), toSize: diameter * 0.10)
            for (i, digit) in ["12", "3", "6", "9"].enumerated() {
                let angle = CGFloat(i) * .pi / 2
                let label = CATextLayer()
                label.font = font
                label.fontSize = font.pointSize
                label.contentsScale = scale
                label.foregroundColor = stroke
                label.string = digit
                label.alignmentMode = .center
                label.bounds = CGRect(x: 0, y: 0, width: diameter * 0.20, height: diameter * 0.135)
                label.position = CGPoint(x: center.x + diameter * 0.33 * sin(angle),
                                         y: center.y + diameter * 0.33 * cos(angle))
                dial.addSublayer(label)
            }
        }
        for i in 0..<(value.seconds ? 3 : 2) {
            let hand = CALayer()
            hand.name = ["Hour", "Minute", "Second"][i]
            let w = diameter * [0.034, 0.022, 0.009][i] * (heavy ? 1.25 : 1)
            let h = diameter * [0.295, 0.425, 0.53][i]
            hand.bounds = CGRect(x: 0, y: 0, width: w, height: h)
            hand.anchorPoint = CGPoint(x: 0.5, y: i == 2 ? 0.17 : 0.09)
            hand.position = center
            hand.backgroundColor = i == 2 ? accent : stroke
            hand.cornerRadius = squared ? 0 : w / 2
            dial.addSublayer(hand)
            hands.append(hand)
        }
        let pin = CALayer()
        pin.bounds = CGRect(x: 0, y: 0, width: diameter * 0.062, height: diameter * 0.062)
        pin.cornerRadius = diameter * 0.031
        pin.backgroundColor = accent
        pin.position = center
        dial.addSublayer(pin)
    }
}
