import AppKit
import QuartzCore

@main @MainActor
struct StudioTextTests {
    private static let viewport = CGSize(width: 1440, height: 900)
    private static let utc = TimeZone(secondsFromGMT: 0)!
    private static let date: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 16,
                                                  hour: 21, minute: 5, second: 9))!
    }()

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try testModel()
        testClock()
        testTypesetting()
        testPlayback()
        print("Studio text passed. Presets, type, geometry, analog and digital clocks, dates, countdown, time zone and pause.")
    }

    private static func testModel() throws {
        var model = StudioText(kind: .text)
        model.text = "Line 1\r\nLine 2"
        model.caption = String(repeating: "a", count: 8000)
        model.fontSize = .infinity
        model.captionSize = -3
        model.tracking = -.infinity
        model.lineSpacing = 90
        model.radius = 300
        model.backgroundOpacity = .nan
        model.shadow = 3
        model.captionColor = StudioColor(red: 2, green: .nan, blue: -1)
        model.deadline = Date(timeIntervalSinceReferenceDate: .infinity)
        let clean = model.normalized
        precondition(clean.fontSize == 76 && clean.captionSize == 8 && clean.tracking == 0)
        precondition(clean.radius == 120 && clean.shadow == 1 && clean.lineSpacing == 60)
        precondition(clean.backgroundOpacity == 0 && clean.captionColor == StudioColor(0xff0000))
        precondition(clean.text == "Line 1\nLine 2" && clean.caption.count == 1024)
        precondition(clean.deadline == .distantPast && clean.normalized == clean)

        model = StudioText(kind: .countdown, text: "Встреча", caption: "До начала", deadline: date)
        model.alignment = .right
        for style in StudioText.Style.allCases {
            model.apply(style)
            precondition(model.style == style && !style.title.isEmpty && model.normalized == model)
            precondition(model.caption == "До начала" && model.alignment == .right && model.deadline == date)
            let data = try JSONEncoder().encode(model)
            let decoded = try JSONDecoder().decode(StudioText.self, from: data)
            precondition(decoded == model)
        }
    }

    private static func testClock() {
        var clock = StudioText(kind: .digital, caption: "Самара", showDate: true)
        let minute = clock.display(at: date, zone: utc)
        precondition(minute.headline == "21:05" && minute.next == date.addingTimeInterval(51))
        precondition(minute.subtitle == "Самара\nСреда, 16 декабря")
        clock.seconds = true
        clock.twelveHour = true
        let tick = clock.display(at: date.addingTimeInterval(0.7), zone: utc)
        precondition(tick.headline == "09:05:09 PM" && tick.next == date.addingTimeInterval(1))
        let midnight = date.addingTimeInterval(2 * 3600 + 54 * 60 + 51)
        precondition(clock.display(at: midnight, zone: utc).headline == "12:00:00 AM")
        precondition(clock.display(at: midnight.addingTimeInterval(-43200), zone: utc).headline == "12:00:00 PM")
        clock.kind = .analog
        let hands = clock.display(at: date, zone: utc)
        precondition(hands.angles.count == 3 && hands.next == date.addingTimeInterval(1))
        precondition(abs(hands.angles[2] + 9 * .pi / 30) < 0.00001)
        clock.kind = .date
        precondition(clock.display(at: date, zone: utc).headline == "16 декабря 2026")
        precondition(clock.display(at: date, zone: utc).next == midnight)
        clock.longDate = false
        precondition(clock.display(at: midnight, zone: utc).headline == "17.12.2026")
        clock.kind = .weekday
        precondition(clock.display(at: date, zone: utc).headline == "Ср")
        clock.longDate = true
        precondition(clock.display(at: midnight, zone: utc).headline == "Четверг")
        if let zone = TimeZone(identifier: "America/New_York") {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let dst = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))!
            precondition(clock.display(at: dst, zone: zone).next == dst.addingTimeInterval(23 * 3600))
        }

        var counter = StudioText(kind: .countdown, seconds: true, deadline: date, finishedText: "Готово")
        let remaining = counter.display(at: date.addingTimeInterval(-93784))
        precondition(remaining.headline == "1 дн.  02:03:04")
        precondition(remaining.next == date.addingTimeInterval(-93783))
        counter.seconds = false
        let final = counter.display(at: date.addingTimeInterval(-11.5))
        precondition(final.headline == "00:01" && final.next == date)
        let ended = counter.display(at: date.addingTimeInterval(1))
        precondition(ended.next == nil && ended.headline == "Готово")
    }

    private static func layer(_ renderer: StudioTextRenderer, _ name: String) -> CALayer {
        guard let found = renderer.root.sublayers?.first(where: { $0.name == name }) else {
            preconditionFailure("Missing \(name)")
        }
        return found
    }

    private static func pixels(_ layer: CALayer) -> CFData {
        let image = layer.contents as! CGImage
        precondition(image.width <= 4096 && image.height <= 4096)
        let bytes = image.dataProvider!.data!
        let pointer = CFDataGetBytePtr(bytes)!
        precondition(stride(from: 3, to: CFDataGetLength(bytes), by: 4).contains { pointer[$0] > 48 })
        return bytes
    }

    private static func testTypesetting() {
        let renderer = StudioTextRenderer()
        var value = StudioText(text: "Тишина\nДве строки", caption: "2026 · A B C")
        let root = renderer.root
        root.position = CGPoint(x: 305, y: 180)
        root.zPosition = 7
        root.opacity = 0.75
        let transform = CATransform3DRotate(CATransform3DMakeScale(1.3, 1.3, 1), 0.8, 0, 0, 1)
        root.transform = transform
        for style in StudioText.Style.allCases {
            value.apply(style)
            let size = value.size(viewport: viewport)
            let half = value.size(viewport: CGSize(width: 720, height: 450))
            precondition(abs(half.width * 2 - size.width) < 0.001 && abs(half.height * 2 - size.height) < 0.001)
            renderer.update(value, viewport: viewport, scale: 2)
            precondition(renderer.nextFire == nil && root.bounds.size == size)
            precondition(root.position == CGPoint(x: 305, y: 180) && root.zPosition == 7 && root.opacity == 0.75)
            precondition(CATransform3DEqualToTransform(root.transform, transform))
            let title = layer(renderer, "StudioTitle"), caption = layer(renderer, "StudioCaption")
            precondition(title.frame.minY > caption.frame.maxY && title.frame.height > value.fontSize * 2)
            precondition(layer(renderer, "StudioCard").isHidden == (value.backgroundOpacity == 0))
            _ = pixels(title)
            _ = pixels(caption)
            renderer.update(value, viewport: viewport, scale: 2)
            precondition(root.sublayers?.count == 4)
        }
        value.fontName = "Georgia"
        value.captionFontName = "Menlo"
        value.bold = true
        value.italic = true
        value.alignment = .right
        value.tracking = 3
        renderer.update(value, viewport: viewport, scale: 2)
        let a = layer(renderer, "StudioTitle"), b = layer(renderer, "StudioCaption")
        precondition(abs(a.frame.maxX - b.frame.maxX) < 0.01)
        let original = pixels(a)
        value.fontName = "Nonexistent-Font-For-Fallback"
        renderer.update(value, viewport: viewport, scale: 2)
        precondition(!CFEqual(original, pixels(a)))
        value.text = String(repeating: "Длинная строка ", count: 20)
        value.fontSize = 320
        renderer.update(value, viewport: viewport, scale: 20)
        precondition(root.bounds.width <= viewport.width && root.bounds.height <= viewport.height)
        _ = pixels(a)
        renderer.update(value, viewport: .zero, scale: .nan)
        precondition(root.bounds.isEmpty && renderer.nextFire == nil)
        renderer.stop()
    }

    private static func testPlayback() {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        let east = TimeZone(secondsFromGMT: 14 * 3600)!
        let west = TimeZone(secondsFromGMT: -12 * 3600)!
        NSTimeZone.default = east
        let renderer = StudioTextRenderer()
        var value = StudioText(kind: .date)
        renderer.update(value, viewport: viewport, scale: 1)
        let first = pixels(layer(renderer, "StudioTitle"))
        NSTimeZone.default = west
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        let changed = pixels(layer(renderer, "StudioTitle"))
        precondition(!CFEqual(first, changed))
        renderer.setRunning(false)
        NSTimeZone.default = east
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        precondition(renderer.nextFire == nil && CFEqual(changed, pixels(layer(renderer, "StudioTitle"))))
        renderer.setRunning(true)
        precondition(renderer.nextFire != nil && CFEqual(first, pixels(layer(renderer, "StudioTitle"))))

        value.kind = .analog
        value.showDate = true
        value.seconds = true
        value.apply(.editorial)
        renderer.update(value, viewport: viewport, scale: 2)
        let dial = layer(renderer, "StudioFace")
        let second = dial.sublayers!.first { $0.name == "Second" }!
        let before = second.transform
        let next = renderer.nextFire!
        precondition(next.timeIntervalSinceNow <= 1.01 && dial.bounds.width == value.fontSize * 2.8)
        RunLoop.main.run(until: max(Date(), next).addingTimeInterval(0.12))
        precondition(!CATransform3DEqualToTransform(before, second.transform))
        value.seconds = false
        renderer.update(value, viewport: viewport, scale: 2)
        precondition(!dial.sublayers!.contains { $0.name == "Second" })
        value.kind = .countdown
        value.deadline = .distantPast
        renderer.update(value, viewport: viewport, scale: 2)
        precondition(renderer.nextFire == nil && dial.isHidden)
        value.deadline = Date().addingTimeInterval(0.25)
        renderer.update(value, viewport: viewport, scale: 2)
        precondition(renderer.nextFire == value.deadline)
        RunLoop.main.run(until: value.deadline.addingTimeInterval(0.12))
        precondition(renderer.nextFire == nil)
        renderer.stop()
        precondition(renderer.root.sublayers?.isEmpty ?? true)
    }
}
