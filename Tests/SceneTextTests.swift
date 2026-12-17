import Foundation
import CoreGraphics
import CoreText
import QuartzCore

@main @MainActor
struct SceneTextTests {
    private static let date = Calendar(identifier: .gregorian).date(
        from: DateComponents(year: 2026, month: 12, day: 16, hour: 21, minute: 5, second: 9))!

    private static func checkClock() {
        let locale = "en-US"
        let time = SceneClock("hh:mm:ss", language: locale, week: nil, twelve: false)!
        let twelve = SceneClock("hh:mm a", language: locale, week: nil, twelve: true)!
        let day = SceneClock("yyyy - MM - dd   W", language: "zh-CN", week: "long", twelve: false)!
        let calendar = "new Date() getDay() getDate() getMonth() getFullYear() S U N D A Y ' JAN '"
        let weekday = SceneClock.parse(script: calendar, options: ["showDay": true], fallback: "DAY")
        let stamp = SceneClock.parse(script: calendar, options: [
            "showDay": false, "monthFormat": "2", "addDelimiter": ""
        ], fallback: "<Date>")
        precondition(weekday?.string(at: date) == "W E D N E S D A Y")
        precondition(stamp?.string(at: date) == "16 DEC 2026")
        precondition(time.string(at: date) == "21:05:09")
        precondition(twelve.string(at: date) == "09:05 PM")
        precondition(day.string(at: date) == "2026 - 12 - 16   星期三")
        precondition(SceneText.Content.clock(time).nextChange(after: date) == date.addingTimeInterval(1))
        precondition(SceneText.Content.clock(twelve).nextChange(after: date) == date.addingTimeInterval(51))
        precondition(SceneText.Content.literal("Clock").nextChange(after: date) == nil)
        precondition(SceneClock(String(repeating: "s", count: 1000), language: nil, week: nil, twelve: false) == nil)
        let timer = SceneCountdown(options: ["year":"2026","month":12,"day":16,"hour":21,
                                            "minute":5,"second":9,"q1":"A","q2":"B","q3":"C","q4":"D"])!
        precondition(SceneCountdown(options: ["year":2024,"month":2,"day":30]) == nil)
        let earlier = date.addingTimeInterval(-93784)
        precondition(timer.string(at: earlier, field: nil, title: "") == "01:02:03:04")
        for index in 0..<4 {
            let item = SceneText.Content.countdown(timer, field: index, title: "")
            precondition(item.string(at: earlier) == "0\(index + 1)")
            precondition(item.string(at: date) == ["A","B","C","D"][index])
            precondition(item.nextChange(after: date) == nil)
        }
        let title = SceneText.Content.countdown(timer, field: 4, title: "Test")
        precondition(title.string(at: earlier) == "Test" && title.string(at: date) == "活动已结束")
        precondition(title.nextChange(after: earlier) == date)
    }

    private static func hasInk(_ image: CGImage) -> Bool {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return false }
        return stride(from: 3, to: CFDataGetLength(data), by: 4).contains { ptr[$0] > 50 }
    }

    private static func checkLocalChanges(_ source: LiveLayer) {
        let east = TimeZone(secondsFromGMT: 14 * 3600)!
        let west = TimeZone(secondsFromGMT: -12 * 3600)!
        // A process-local override. No system time, timezone or preferences are changed.
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        NSTimeZone.default = east
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = Date()
        let parts = utc.dateComponents([.year, .month, .day, .hour], from: start)
        let countdown = SceneCountdown(options: ["year": parts.year!, "month": parts.month!,
                                                "day": parts.day!, "hour": parts.hour!])!
        let format = "yyyy-MM-dd HH"
        let clock = SceneClock(format, language: "en-US", week: nil, twelve: false)!
        let items: [LiveLayer] = [SceneText.Content.clock(clock), .countdown(countdown, field: 4, title: "Future")].map {
            var layer = source
            layer.text!.content = $0
            layer.effects = []
            return layer
        }
        let scene = LiveScene(size: CGSize(width: 1280, height: 720), background: CGColor(gray: 0, alpha: 1), layers: items)
        let host = CALayer()
        host.bounds = CGRect(origin: .zero, size: scene.size)
        let renderer = LiveRenderer(scene: scene, host: host)
        let planes = host.sublayers!.first!.sublayers!.first!.sublayers!
        func verify(_ zone: TimeZone) {
            // Use an independent formatter and allow the hour to roll over
            // between the first draw and the assertions.
            let expected = DateFormatter()
            expected.locale = Locale(identifier: "en-US")
            expected.calendar = Calendar(identifier: .gregorian)
            expected.timeZone = zone
            expected.dateFormat = format
            let values = [[expected.string(from: start), expected.string(from: Date())],
                          [zone == east ? "活动已结束" : "Future"]]
            precondition(planes.count == values.count)
            for i in planes.indices {
                let shown = planes[i].contents as! CGImage
                precondition(values[i].contains { sample in
                    let pixels = items[i].text!.image(sample)!
                    return CFEqual(shown.dataProvider!.data!, pixels.dataProvider!.data!)
                })
            }
        }
        renderer.setRunning(true)
        verify(east)
        NSTimeZone.default = west
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        verify(west)
        NSTimeZone.default = east
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        verify(east)
        renderer.setRunning(false)
        NSTimeZone.default = west
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        verify(east)
        renderer.setRunning(true)
        verify(west)
        renderer.stop()
        print("Time zone, clock change, date boundary, countdown zone and paused resume passed.")
    }

    static func main() throws {
        checkClock()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SceneText-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("scene.json")
        try Data(#"""
        {"general":{"orthogonalprojection":{"width":1280,"height":720}},"objects":[
            {"id":1,"image":"models/util/solidlayer.json","size":"1280 720","color":"0.1 0.3 0.6"},
            {"id":2,"text":{"user":"greeting","value":"Editor sample"},"font":"systemfont_Arial",
             "pointsize":22,"size":"320 120","origin":{"value":"0 0 0",
               "script":"export function update(value) { value.x = scriptProperties.x; value.y = scriptProperties.y - 135; return value; }",
               "scriptproperties":{"x":{"user":"horizontal","value":2},"y":295}},
             "scale":{"user":"scale","value":"1 1 1"},"alpha":0.8,"color":"1 0 0",
             "effects":[{"file":"effects/textshadow/effect.json","passes":[{"constantshadervalues":{
               "shadowOffset":"-2 -3","shadowColor":"0 1 0","alpha":0.4}}]},
              {"file":"effects/opacity/effect.json","passes":[{"constantshadervalues":{"alpha":0.5}}]}]},
            {"id":3,"text":{"script":"function update(){ return new Date().getHours() }",
               "scriptproperties":{"format":{"user":"format","value":"hh:mm"},"language":"en-US"},"value":"00:00"},
             "font":"fonts/../../no.ttf","size":"300 80","bold":true,"pointsize":15},
            {"id":4,"text":"Hidden","visible":false},
            {"id":5,"text":{"script":"while(true){}","value":"Fallback"},"size":"200 90"},
            {"id":6,"text":"Oversized","size":"100000 4000"},
            {"id":7,"text":"Two\nlines","horizontalalign":"right","verticalalign":"bottom","limitrows":true,
              "maxrows":2,"spacing":"1 2","limitwidth":true,"maxwidth":180,"pointsize":11},
            {"id":8,"image":"models/util/composelayer.json","effects":[{"file":"effects/cursorripple/effect.json"}]}
        ]}
        """#.utf8).write(to: url)
        try Data(#"""
        {"general":{"properties":{"horizontal":{"value":464},"scale":{"value":0.4},
          "greeting":{"value":"Actual"},"format":{"value":"hh:mm:ss"}}}}
        """#.utf8).write(to: root.appendingPathComponent("project.json"))
        let scene = try SceneDecoder.layers(url)!
        let layers = scene.layers.filter { $0.text != nil }
        precondition(scene.layers.count == 5 && layers.count == 4)
        precondition(scene.unsupportedEffects == ["SceneScript"])
        precondition(layers.allSatisfy { hasInk($0.image) })
        let first = layers[0]
        precondition(first.center == CGPoint(x: 464, y: 160) && first.size == CGSize(width: 128, height: 48))
        precondition(first.opacity == 0.4 && first.text?.content.string(at: date) == "Actual")
        precondition(first.text?.shadow?.offset == CGSize(width: -2, height: -3))
        precondition(first.text?.shadow?.color.alpha == 0.4)
        precondition(layers[2].text?.content.string(at: date) == "Fallback")
        precondition(layers[3].text?.alignment == CGPoint(x: 1, y: 0))
        checkLocalChanges(layers[1])
        let clock = layers[1].text!
        precondition(clock.content.string(at: date) == "21:05:09")
        let host = CALayer()
        host.bounds = CGRect(origin: .zero, size: scene.size)
        let renderer = LiveRenderer(scene: scene, host: host)
        precondition(renderer.needsPointer)
        renderer.setRunning(true)
        renderer.setPointer(x: 0.1, y: -0.5)
        let stage = host.sublayers!.first!.sublayers!.first!
        let plane = stage.sublayers!.first!
        precondition(plane.sublayers?.first?.name == "CursorRipple")
        renderer.setRunning(false)
        renderer.stop()
        precondition(!renderer.needsPointer)
        let ticker = SceneTextTicker()
        let target = CALayer()
        ticker.add(clock, to: target)
        ticker.setRunning(true)
        guard let fire = ticker.nextFire, let firstImage = target.contents as? NSObject else { preconditionFailure() }
        precondition(fire.timeIntervalSinceNow <= 1.01)
        RunLoop.main.run(until: max(Date(), fire).addingTimeInterval(0.15))
        precondition((target.contents as? NSObject) !== firstImage)
        ticker.setRunning(false)
        precondition(ticker.nextFire == nil)
        ticker.setRunning(true)
        precondition(ticker.nextFire != nil)
        ticker.stop()
        precondition(ticker.nextFire == nil)
        try checkCountdown(url)
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--countdown" {
            try checkPackage(URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        print("Scene text tests passed. Layout, properties, clocks, calendar, countdown, fallback, shadows, cursor and pause.")
    }

    private static func checkCountdown(_ url: URL) throws {
        try Data(#"""
        {"objects":[
          {"name":"自定义文字","text":{"user":"title","value":"Title"},"size":"400 100"},
          {"name":"天","text":"365","size":"280 180"},
          {"name":"时间","text":"24","size":"280 180"},
          {"name":"分钟","text":"60","size":"280 180"},
          {"name":"秒","text":"60","size":"280 180"},
          {"visible":{"value":false,"script":"thisScene.getLayer('天'); scriptProperties.nian; scriptProperties.q4; '活动已结束'",
             "scriptproperties":{"nian":{"user":"year","value":"2021"},"yue":12,"ri":17,
               "shi":22,"fen":7,"miao":12,"q1":"A","q2":"B","q3":"C","q4":"D"}}}
        ]}
        """#.utf8).write(to: url)
        let project = url.deletingLastPathComponent().appendingPathComponent("project.json")
        func read(_ year: String) throws -> LiveScene {
            try Data("""
            {"general":{"properties":{"year":{"type":"textinput","value":"\(year)"},
             "title":{"type":"textinput","value":"Starts soon"}}}}
            """.utf8).write(to: project)
            return try SceneDecoder.layers(url)!
        }
        let active = try read("2026")
        precondition(active.unsupportedEffects.isEmpty)
        precondition(active.layers.map { $0.text!.content.string(at: date) } == ["Starts soon","01","01","02","03"])
        let expired = try read("2021")
        precondition(expired.layers.map { $0.text!.content.string(at: date) } == ["活动已结束","A","B","C","D"])
        let invalid = try read("bad")
        precondition(!invalid.unsupportedEffects.isEmpty)
        precondition(invalid.layers.dropFirst().allSatisfy { $0.text!.content.string(at: date) == "—" })
    }

    // Optional read-only check on a locally installed project. No data is
    // exported or written to the project, and the fixture is not distributed.
    private static func checkPackage(_ url: URL) throws {
        guard let scene = try SceneDecoder.layers(url) else { preconditionFailure("Missing scene") }
        let layers = scene.layers.filter { $0.text != nil }
        precondition(scene.size == CGSize(width: 2560, height: 1440) && layers.count == 11)
        precondition(layers.allSatisfy { hasInk($0.image) })
        precondition(layers[0].center == CGPoint(x: 1578, y: 1292))
        precondition(layers[5].center == CGPoint(x: 1106, y: 948))
        precondition(layers[9].center == CGPoint(x: 1219, y: 285))
        precondition(layers[10].center == CGPoint(x: 1219, y: 197))
        let labels = layers.map { $0.text!.content.string(at: date) }
        precondition(Array(labels.prefix(5)) == ["活动已结束","月","光","宝","盒"])
        precondition(labels[9] == "21:05:09" && labels[10] == "2026 - 12 - 16   星期三")
        precondition((CTFontCopyPostScriptName(layers[0].text!.font) as String).contains("MiSans"))
        precondition((CTFontCopyPostScriptName(layers[10].text!.font) as String).contains("SourceHanSans"))
        precondition(scene.unsupportedEffects.contains { $0.lowercased().contains("audio") })
        precondition(scene.unsupportedEffects.contains("SceneSound"))
        precondition(!scene.unsupportedEffects.contains("SceneScript"))
        print("Local package passed. Background and eleven text layers with embedded fonts.")
    }
}
