import Foundation
import CoreGraphics
import CoreText
import QuartzCore

// The adapter recognizes declarative data and a small set of known bindings.
// In particular, scripts and format strings never reach an executable runtime.
struct SceneClock: Sendable {
    private enum Lettering { case normal, uppercase, spaced }
    private var lettering = Lettering.normal
    private var formatter: DateFormatter
    let seconds: Bool

    init?(_ pattern: String, language: String?, week: String?, twelve: Bool) {
        guard (1...128).contains(pattern.utf8.count) else { return nil }
        var format = "", literal = ""
        var timed = false, second = false, escaped = false, quoted = false
        func flushLiteral() {
            if !literal.isEmpty {
                format += "'" + literal.replacingOccurrences(of: "'", with: "''") + "'"
                literal = ""
            }
        }
        let symbols = Array(pattern)
        var i = 0
        while i < symbols.count {
            let symbol = symbols[i]
            i += 1
            if escaped { literal.append(symbol); escaped = false; continue }
            if symbol == "\\" { escaped = true; continue }
            if symbol == "'" { quoted.toggle(); continue }
            if quoted { literal.append(symbol); continue }
            let start = i - 1
            while i < symbols.count, symbols[i] == symbol { i += 1 }
            let run = String(symbols[start..<i])
            let token: String
            switch run {
            case "Y", "y", "yyyy", "YYYY": token = "yyyy"
            case "yy", "YY": token = "yy"
            case "M", "MM", "MMM", "MMMM", "d", "dd", "m", "mm": token = run
            case "D", "DD": token = run.lowercased()
            case "dddd", "EEEE": token = "EEEE"
            case "ddd", "EEE": token = "EEE"
            case "W": token = week == "narrow" ? "EEEEE" : week == "short" ? "EEE" : "EEEE"
            case "h", "hh", "H", "HH": token = twelve ? run.lowercased() : run.uppercased()
            case "s", "ss": token = run; second = true
            case "a", "A": token = twelve ? "a" : ""
            default: literal += run; continue
            }
            flushLiteral()
            timed = true
            format += token
        }
        flushLiteral()
        guard timed else { return nil }
        let formatter = DateFormatter()
        if let language, (2...24).contains(language.utf8.count),
           language.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-" || $0 == "_") }) {
            formatter.locale = Locale(identifier: language)
        } else {
            formatter.locale = Locale.autoupdatingCurrent
        }
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = NSTimeZone.default
        formatter.dateFormat = format
        self.formatter = formatter
        self.seconds = second
    }

    func string(at date: Date) -> String {
        let text = formatter.string(from: date)
        switch lettering {
        case .normal: return text
        case .uppercase: return text.uppercased()
        case .spaced: return text.uppercased().map(String.init).joined(separator: " ")
        }
    }

    mutating func synchronize(zone: TimeZone) {
        // The scene can be shared by several displays. Rebuild only this
        // ticker’s formatter, without mutating another display’s instance.
        guard formatter.timeZone != zone, let copy = formatter.copy() as? DateFormatter else { return }
        copy.timeZone = zone
        formatter = copy
    }

    static func parse(script: String, options: [String: Any], fallback: String) -> SceneClock? {
        guard script.utf8.count <= 64 * 1024 else { return nil }
        let language = options["language"] as? String ?? options["locale"] as? String
        func flag(_ names: [String]) -> Bool? {
            for name in names {
                if let value = options[name] as? NSNumber { return value.boolValue }
                if let value = options[name] as? String {
                    switch value.lowercased() {
                    case "1", "true", "on": return true
                    case "0", "false", "off": return false
                    default: break
                    }
                }
            }
            return nil
        }
        let twentyFour = flag(["use24h", "use24Hour", "twentyfour"])
        let twelve = flag(["twelve", "use12h", "use12Hour", "twelveHour"]) ?? (twentyFour == false)
        let hasHours = script.contains("getHours("), hasMinutes = script.contains("getMinutes(")
        let hasSeconds = script.contains("getSeconds(")
        let hasDate = script.contains("getFullYear(") && script.contains("getMonth(") && script.contains("getDate(")
        if let pattern = (options["format"] ?? options["timeFormat"] ?? options["dateFormat"]) as? String,
           script.isEmpty || hasHours || hasMinutes || hasSeconds || hasDate || script.contains("new Date(") {
            return SceneClock(pattern, language: language, week: options["week"] as? String, twelve: twelve)
        }
        guard !script.isEmpty, script.contains("new Date(") else { return nil }
        if hasDate && !hasHours {
            // Some templates use the same date script for two separate labels.
            if script.contains("getDay("), let showDay = flag(["showDay"]) {
                if showDay, fallback.uppercased() == "DAY" {
                    let spaced = script.contains("S U N D A Y")
                    let locale = spaced ? "en-US" : language
                    var day = SceneClock("EEEE", language: locale, week: nil, twelve: false)
                    if spaced { day?.lettering = .spaced }
                    return day
                }
                if !showDay, script.contains(" JAN "), String(describing: options["monthFormat"] ?? "") == "2",
                   options["addDelimiter"] as? String == "" {
                    var date = SceneClock("d MMM yyyy", language: "en-US", week: nil, twelve: false)
                    date?.lettering = .uppercase
                    return date
                }
            }
            // The common 2760603383 layout includes a Chinese weekday and
            // literal separators which differ from its saved editor sample.
            if script.contains("星期日") && script.contains("getDay(") {
                return SceneClock("yyyy - MM - dd   W", language: "zh-CN", week: "long", twelve: false)
            }
            let separator = fallback.contains("/") ? "/" : fallback.contains(".") ? "." : "-"
            let parts = fallback.split(separator: Character(separator))
            let fields = parts.first?.count == 2 ? ["dd","MM","yyyy"] : ["yyyy","MM","dd"]
            return SceneClock(fields.joined(separator: separator), language: language, week: nil, twelve: false)
        }
        guard hasHours || hasMinutes || hasSeconds else { return nil }
        var fields = [String]()
        if hasHours { fields.append("hh") }
        if hasMinutes { fields.append("mm") }
        if hasSeconds, flag(["showSeconds", "showseconds", "seconds"]) != false { fields.append("ss") }
        let suffix = twelve && (fallback.contains("AM") || fallback.contains("PM")) ? " a" : ""
        return SceneClock(fields.joined(separator: ":") + suffix, language: language, week: nil, twelve: twelve)
    }
}

struct SceneCountdown: Sendable {
    private(set) var end: Date
    private let localComponents: DateComponents?
    let finished: [String]
    let valid: Bool

    private init() {
        end = .distantPast
        localComponents = nil
        finished = Array(repeating: "—", count: 4)
        valid = false
    }

    init?(options: [String: Any]) {
        func integer(_ name: String, _ alias: String, default fallback: Int? = nil) -> Int? {
            guard let raw = options[name] ?? options[alias] else { return fallback }
            if let value = raw as? NSNumber { return Int(exactly: value.doubleValue) }
            let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard (1...4).contains(text.utf8.count) else { return nil }
            return Int(text)
        }
        guard let y = integer("year","nian"), (1900...9999).contains(y),
              let m = integer("month","yue"), (1...12).contains(m),
              let d = integer("day","ri"), (1...31).contains(d),
              let h = integer("hour","shi",default: 0), (0...23).contains(h),
              let min = integer("minute","fen",default: 0), (0...59).contains(min),
              let s = integer("second","miao",default: 0), (0...59).contains(s) else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let parts = DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s)
        guard let date = calendar.date(from: parts), calendar.date(date, matchesComponents: parts) else { return nil }
        valid = true
        end = date
        localComponents = parts
        finished = (1...4).map { String((options["q\($0)"] as? String ?? "00").unicodeScalars.prefix(32)) }
    }

    // The full-screen controller in the countdown project populates four
    // other layers even when the controller itself is invisible.
    static func controller(_ binding: [String: Any], value: (Any?) -> Any?) -> SceneCountdown? {
        guard let script = binding["script"] as? String, script.utf8.count <= 65536,
              script.contains("thisScene.getLayer("), script.contains("活动已结束"),
              script.contains("scriptProperties.nian"), script.contains("scriptProperties.q4"),
              let options = binding["scriptproperties"] as? [String: Any], options.count <= 128 else { return nil }
        return SceneCountdown(options: options.compactMapValues { value($0) }) ?? SceneCountdown()
    }

    func field(for name: String) -> Int? { ["天","时间","分钟","秒","自定义文字"].firstIndex(of: name) }

    mutating func synchronize(zone: TimeZone) {
        // A project stores a civil deadline, e.g. 09:00 in the current zone.
        guard let localComponents else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if let localEnd = calendar.date(from: localComponents) { end = localEnd }
    }

    func string(at date: Date, field: Int?, title: String) -> String {
        if date >= end {
            if field == 4 { return valid ? "活动已结束" : title }
            if let field { return finished[field] }
            return title.isEmpty ? "00:00:00:00" : title
        }
        if field == 4 { return title }
        let total = Int(ceil(end.timeIntervalSince(date)))
        let values = [total / 86400, total / 3600 % 24, total / 60 % 60, total % 60]
        let parts = values.map { $0 < 10 ? "0\($0)" : String($0) }
        if let field { return parts[field] }
        return parts.joined(separator: ":")
    }
}

// CTFont is immutable. Layout and drawing contexts are always local to image().
struct SceneText: @unchecked Sendable {
    enum Content: Sendable {
        case literal(String)
        case clock(SceneClock)
        case countdown(SceneCountdown, field: Int?, title: String)

        mutating func synchronize(zone: TimeZone) {
            switch self {
            case .literal: break
            case .clock(var clock):
                clock.synchronize(zone: zone)
                self = .clock(clock)
            case .countdown(var timer, let field, let title):
                timer.synchronize(zone: zone)
                self = .countdown(timer, field: field, title: title)
            }
        }

        func string(at date: Date) -> String {
            switch self {
            case .literal(let text): return text
            case .clock(let clock): return clock.string(at: date)
            case let .countdown(timer, field, title): return timer.string(at: date, field: field, title: title)
            }
        }

        func nextChange(after date: Date) -> Date? {
            let interval: TimeInterval
            switch self {
            case .literal: return nil
            case .clock(let clock): interval = clock.seconds ? 1 : 60
            case let .countdown(timer, field, _):
                guard timer.end > date else { return nil }
                if field == 4 { return timer.end }
                interval = 1
            }
            return Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / interval) + 1) * interval)
        }
    }

    struct Shadow: Sendable {
        let color: CGColor
        let offset: CGSize
        let blur: CGFloat
    }

    var content: Content
    let font: CTFont
    let color: CGColor
    let size: CGSize
    let spacing: CGSize
    let alignment: CGPoint
    let rows: Int
    let wrap: Bool
    let ellipsis: Bool
    let shadow: Shadow?
    let mirrorX: Bool
    let mirrorY: Bool
    var captionFont: CTFont? = nil

    // Accept only direct property assignments and optional literal offsets.
    private static let axis = try! NSRegularExpression(
        pattern: #"^\s*value\.([xy])\s*=\s*scriptProperties\.([A-Za-z0-9_]{1,64})(?:\s*([+-])\s*([0-9]{1,6}(?:\.[0-9]{1,6})?))?\s*$"#)
    static func origin(_ raw: Any?, number: (Any?) -> Double?) -> [Double]? {
        guard let binding = raw as? [String: Any], let script = binding["script"] as? String,
              script.utf8.count <= 16384, let options = binding["scriptproperties"] as? [String: Any] else { return nil }
        var axes: [String: Double] = [:]
        for line in script.split(whereSeparator: { $0.isNewline || $0 == ";" || $0 == "{" }) {
            let text = String(line) as NSString
            guard let match = axis.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)),
                  let base = number(options[text.substring(with: match.range(at: 2))]) else { continue }
            var v = base
            if match.range(at: 3).location != NSNotFound, let n = Double(text.substring(with: match.range(at: 4))) {
                v += text.substring(with: match.range(at: 3)) == "-" ? -n : n
            }
            axes[text.substring(with: match.range(at: 1))] = v
        }
        guard let x = axes["x"], let y = axes["y"] else { return nil }
        return [x, y]
    }

    static func makeFont(_ name: String, face: CGFont?, points: Double, bold: Bool, italic: Bool) -> CTFont {
        // WE text layers use the editor's 300-dpi point grid.
        let size = min(512, max(4, points * 300 / 72))
        let base: CTFont
        if let face {
            base = CTFontCreateWithGraphicsFont(face, size, nil, nil)
        } else {
            let filename = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
            let family = filename.replacingOccurrences(of: "systemfont_", with: "", options: .caseInsensitive)
            base = CTFontCreateWithName((family.isEmpty ? "Helvetica" : family) as CFString, size, nil)
        }
        var traits = CTFontSymbolicTraits()
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
    }

    func image(_ string: String) -> CGImage? {
        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: mirrorX ? size.width : 0, y: mirrorY ? size.height : 0)
        context.scaleBy(x: mirrorX ? -1 : 1, y: mirrorY ? -1 : 1)
        if let shadow { context.setShadow(offset: shadow.offset, blur: shadow.blur, color: shadow.color) }
        context.setAllowsFontSmoothing(false)
        context.textMatrix = .identity
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): color,
            .init(kCTKernAttributeName as String): spacing.width
        ]
        let text: NSAttributedString
        if let captionFont, let newline = string.firstIndex(of: "\n") {
            let rich = NSMutableAttributedString(string: string, attributes: attributes)
            let caption = NSRange(string.index(after: newline)..<string.endIndex, in: string)
            rich.addAttribute(.init(kCTFontAttributeName as String), value: captionFont, range: caption)
            text = rich
        } else {
            text = NSAttributedString(string: string, attributes: attributes)
        }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var lines: [CTLine] = []
        var cursor = 0
        while cursor < text.length, lines.count < rows {
            let count: Int
            if wrap {
                count = CTTypesetterSuggestLineBreak(typesetter, cursor, size.width)
            } else {
                let newline = (string as NSString).range(of: "\n", range: NSRange(location: cursor, length: text.length - cursor))
                count = newline.location == NSNotFound ? text.length - cursor : newline.location + 1 - cursor
            }
            guard count > 0 else { break }
            let last = lines.count + 1 == rows
            let length = last && ellipsis ? text.length - cursor : count
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: cursor, length: length))
            if last && ellipsis {
                let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
                lines.append(CTLineCreateTruncatedLine(line, size.width, .end, token) ?? line)
            } else {
                lines.append(line)
            }
            cursor += count
        }
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let body = captionFont ?? font
        let bodyDescent = CTFontGetDescent(body)
        let pitch = max(1, CTFontGetAscent(body) + bodyDescent + CTFontGetLeading(body) + spacing.height)
        let block = ascent + descent + pitch * CGFloat(max(0, lines.count - 1))
        let widest = lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0
        let fit = min(1, size.width / max(1, widest), size.height / max(1, block))
        context.scaleBy(x: fit, y: fit)
        var baseline = (size.height / fit - block) * alignment.y + block - ascent
        for (index, line) in lines.enumerated() {
            let x = CTLineGetPenOffsetForFlush(line, alignment.x, size.width / fit)
            context.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, context)
            baseline -= pitch + (index == 0 ? descent - bodyDescent : 0)
        }
        return context.makeImage()
    }
}

// One one-shot timer per active scene. Wall time is independent of animation
// speed. Pausing cancels the timer, resuming immediately samples the real time.
@MainActor
final class SceneTextTicker {
    private struct Entry {
        let layer: CALayer
        var text: SceneText
        let postprocess: ((CGImage) -> CGImage)?
        var last: String?
        var due: Date?
    }
    private var entries = [Entry]()
    private var timer: Timer?
    var nextFire: Date? { timer?.fireDate }
    var hasEntries: Bool { !entries.isEmpty }

    func add(_ text: SceneText, to layer: CALayer, postprocess: ((CGImage) -> CGImage)? = nil) {
        if case .literal = text.content { return }
        entries.append(Entry(layer: layer, text: text, postprocess: postprocess))
    }

    func setRunning(_ running: Bool) {
        timer?.invalidate()
        timer = nil
        guard running, !entries.isEmpty else { return }
        let zone = NSTimeZone.default
        for i in entries.indices { entries[i].text.content.synchronize(zone: zone) }
        update(force: true)
    }

    private func update(force: Bool) {
        let now = Date()
        var next: Date?
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in entries.indices {
            if force || (entries[i].due ?? .distantFuture) <= now {
                let text = entries[i].text
                let value = text.content.string(at: now)
                if value != entries[i].last, let image = text.image(value) {
                    entries[i].layer.contents = entries[i].postprocess?(image) ?? image
                    entries[i].last = value
                }
                entries[i].due = text.content.nextChange(after: now)
            }
            if let fire = entries[i].due { next = min(next ?? fire, fire) }
        }
        CATransaction.commit()
        guard let next else { timer = nil; return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(force: false) }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        setRunning(false)
        entries.removeAll()
    }
}
