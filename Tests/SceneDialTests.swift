import AppKit

@main @MainActor
struct SceneDialTests {
    static func main() {
        let garage = "effects/garage_clock/effect.json", shore = "effects/shore_clock/effect.json"
        let size = CGSize(width: 340, height: 170)
        func value(_ raw: Any?) -> Any? {
            guard let binding = raw as? [String: Any] else { return raw }
            precondition(binding["script"] == nil)
            return binding["value"]
        }
        let parameters: [String: Any] = [
            "clock": ["script": "ignored", "value": 1],
            "hoursminutes": ["script": "ignored", "value": "1 7 3 6"],
            "seconds": ["script": "ignored", "value": "0 0"]
        ]
        precondition(SceneDial.recognizes(garage) && SceneDial.recognizes(shore))
        precondition(SceneDial.recognizes("Effects\\Road_Clock\\Effect.json"))
        precondition(!SceneDial.recognizes("effects/unrelated_clock/effect.json"))
        precondition(SceneDial.text(path: shore, parameters: parameters, value: value, size: size,
                                    defaults: ["clock": ["value": false]]) == nil)
        precondition(SceneDial.text(path: garage, parameters: [:], value: value, size: size,
                                    defaults: ["showclock": "off"]) == nil)
        precondition(SceneDial.text(path: shore, parameters: ["clock": 0], value: value, size: size) == nil)
        for invalid in [CGSize.zero, CGSize(width: CGFloat.nan, height: 1), CGSize(width: 4096, height: 2048)] {
            precondition(SceneDial.text(path: garage, parameters: [:], value: value, size: invalid) == nil)
        }
        var windshield = SceneDial.text(path: garage, parameters: [:], value: value,
                                        size: CGSize(width: 684, height: 312))!
        var road = SceneDial.text(path: shore, parameters: parameters, value: value, size: size)!
        let utc = TimeZone(secondsFromGMT: 0)!
        let date = ISO8601DateFormatter().date(from: "2026-12-31T23:59:37Z")!
        windshield.content.synchronize(zone: utc)
        road.content.synchronize(zone: utc)
        precondition(windshield.content.string(at: date).hasPrefix("23:59\n31.12"))
        precondition(road.content.string(at: date) == "23:59:37\n2026.12.31")
        precondition(windshield.content.nextChange(after: date) == date.addingTimeInterval(23))
        precondition(road.content.nextChange(after: date) == date.addingTimeInterval(1))
        road.content.synchronize(zone: TimeZone(secondsFromGMT: 7200)!)
        precondition(road.content.string(at: date) == "01:59:37\n2027.01.01")
        for dial in [windshield, road] {
            let image = dial.image(dial.content.string(at: date))!
            precondition(image.width == Int(dial.size.width) && image.height == Int(dial.size.height))
            let data = image.dataProvider!.data!
            let bytes = CFDataGetBytePtr(data)!
            let rows = (0..<image.height).filter { row in
                (0..<image.width).contains { x in bytes[row * image.bytesPerRow + x * 4 + 3] > 170 }
            }
            precondition(rows.first! < image.height / 3 && rows.last! > image.height * 2 / 3)
        }
        let ticker = SceneTextTicker()
        let layer = CALayer()
        ticker.add(road, to: layer)
        ticker.setRunning(true)
        precondition(ticker.nextFire != nil && layer.contents != nil)
        ticker.setRunning(false)
        precondition(ticker.nextFire == nil)
        ticker.setRunning(true)
        precondition(ticker.nextFire != nil)
        ticker.stop()
        precondition(ticker.nextFire == nil && !ticker.hasEntries)
        print("Native garage and road clocks, date rollover, visibility, time zones, pause and resume passed.")
    }
}
