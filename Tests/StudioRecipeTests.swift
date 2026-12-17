import Foundation

@main @MainActor
struct StudioRecipeTests {
    private static func reject(_ text: String, _ path: String) {
        do {
            _ = try StudioRecipe.decode(Data(text.utf8))
            fatalError("Accepted invalid \(path): \(text.prefix(160))")
        } catch {
            precondition(error.localizedDescription.contains(path), "\(path): \(error.localizedDescription)")
        }
    }

    private static func roundTrip(_ input: String) throws -> WallpaperEffects {
        let first = try StudioRecipe.decode(Data(input.utf8))
        let encoded = try StudioRecipe.encode(name: first.name, style: first.style)
        let second = try StudioRecipe.decode(encoded)
        var restored = second.style
        for index in restored.stack.indices {
            precondition(restored.stack[index].id != first.style.stack[index].id)
            restored.stack[index].id = first.style.stack[index].id
        }
        precondition(first.name == second.name && first.style == restored, String(decoding: encoded, as: UTF8.self))
        let repeated = try StudioRecipe.encode(name: second.name, style: second.style)
        precondition(repeated == encoded)
        return restored
    }

    static func main() throws {
        let schema = StudioRecipe.schema
        let serialized = try JSONSerialization.data(withJSONObject: schema)
        precondition(schema["type"] as? String == "object" && schema["additionalProperties"] as? Bool == false)
        precondition(schema["required"] as? [String] == ["version", "layers"])
        precondition(StudioRecipe.guide.contains("gradientAngle") && StudioRecipe.guide.contains("particleDepth"))
        let sample = try roundTrip(StudioRecipe.example)
        precondition(sample.stack.count == 4 && sample.stack[1].motion == .pulse)
        let plain = try roundTrip(#"{"version":1,"layers":[]}"#)
        precondition(plain == .init())
        let restored = try roundTrip("""
        {"version":1,"name":"Свет","base":{
            "brightness":0.1,"contrast":1.2,"saturation":0.6,"speed":0.8,"parallax":0.06,
            "vignette":1,"vignetteTint":"#FE01FF","temperature":-0.8,"hue":140,
            "cursor":"ripples","cursorSize":2,"cursorStrength":0.3,"cursorDuration":1.2,"cursorTint":"#A2B3C4"
        },"layers":[
            {"type":"digital","style":"glass","seconds":true,"twelveHour":true,"showDate":false,"depth":-1,
             "color":"#abcdEF","fontName":"Menlo","captionFontName":"Helvetica Neue","fontSize":105,"captionSize":24,
             "alignment":"left","bold":true,"italic":true,"shadow":0.3,"backgroundOpacity":0.75,"tracking":4,
             "x":0.4,"y":0.8,"zoom":1.2,"amount":0.75,"duration":2,"motion":"swing","angle":-23,"locked":true},
            {"type":"analog","style":"clean","captionColor":"#abcdef","name":"Время"},
            {"type":"date","longDate":false,"style":"editorial"},
            {"type":"weekday","background":"#010203","visible":false},
            {"type":"countdown","deadline":"2030-01-03T11:00:00.123+04:00","caption":"Цель","finishedText":"Готово"},
            {"type":"text","text":"Две строки\\nВторая, с кавычками \\"да\\": 01.01.2030","lineSpacing":12},
            {"type":"snow","intensity":0.75,"size":2,"tempo":0.5,"tint":"#00E2FF","wind":0.6,"style":"blizzard",
             "seed":4294967295,"particleOpacity":0.4,"particleDepth":1.2,"swirl":0},
            {"type":"stars","flicker":0.9,"opacity":0.72},
            {"type":"rain","wind":-1,"dropLength":2.5},
            {"type":"fireflies","flight":0.15,"flicker":0.4},
            {"type":"circle","width":150,"gradient":false,"strokeWidth":7,"stroke":"#111122","strokeAlpha":0.3},
            {"type":"rectangle","height":3,"width":200,"radius":1,"color":"#001122"},
            {"type":"line","gradient":true,"height":3,"motion":"spin"},
            {"type":"gradient","gradientAngle":138,"color":"#E3A552","second":"#000000","alpha":0.25,"secondAlpha":0.4}
        ]}
        """)
        precondition(restored.overlay?.cursor == .ripples && restored.overlay?.cursorTint == StudioColor(0xa2b3c4))
        precondition(restored.stack.count == 14 && restored.hue == 140 && restored.temperature == -0.8)
        guard case .text(let clock) = restored.stack[0].content,
              case .text(let event) = restored.stack[4].content,
              case .particles(let snow) = restored.stack[6].content,
              case .art(let circle) = restored.stack[10].content else { fatalError() }
        var preset = StudioText()
        preset.apply(.glass)
        precondition(clock.background == preset.background && clock.color == StudioColor(0xabcdef))
        precondition(clock.seconds && !clock.showDate && clock.alignment == .left)
        precondition(event.deadline.ISO8601Format() == "2030-01-03T07:00:00Z")
        precondition(snow.settings.seed == .max && snow.settings.detail.style == .blizzard && snow.settings.detail.swirl == 0)
        precondition(circle.height == 150 && circle.strokeWidth == 7)
        var legacy = WallpaperEffects(ambience: .rain, framing: .init(), overlay: .init(clock: .classic, cursor: .glow))
        let encoded = try StudioRecipe.encode(name: "Старый проект", style: legacy)
        let migrated = try StudioRecipe.decode(encoded).style
        precondition(migrated.framing == nil && migrated.stack.count == 2 && migrated.overlay?.cursor == .glow)
        legacy.stack = [StudioLayer(visible: false, content: .art(.image(URL(fileURLWithPath: "/sample-private.png"))))]
        do {
            _ = try StudioRecipe.encode(name: "", style: legacy)
            fatalError("Image should not be exported")
        } catch {
            precondition(error.localizedDescription.contains("изображения") && !error.localizedDescription.contains("private"))
        }

        for (input, field) in [
            (#"{"version":true,"layers":[]}"#, "version"),
            (#"{"version":2,"layers":[]}"#, "version"),
            (#"{"version":1,"layers":null}"#, "layers"),
            (#"{"version":1,"layers":[],"base":[]}"#, "base"),
            (#"{"version":1,"layers":[],"name":"file:///tmp/file"}"#, "name"),
            (#"{"version":1,"layers":[],"base":{"temperature":true}}"#, "base.temperature"),
            (#"{"version":1,"layers":[],"base":{"speed":2.1}}"#, "base.speed"),
            (#"{"version":1,"layers":[],"base":{"framing":{}}}"#, "base.framing"),
            (#"{"version":1,"layers":[],"url":"https://example.org"}"#, "url"),
            (#"{"version":1,"layers":[],}"#, "$"),
            (#"{"version":1,"layers":[],"ver\u0073ion":1}"#, "$"),
            (#"{"version":1,"layers":[],"base":{"hue":0,"hue":1}}"#, "$")
        ] { reject(input, field) }
        for (item, field) in [
            (#"{}"#, "type"),
            (#"{"type":"image"}"#, "type"),
            (#"{"type":"text","visible":1}"#, "visible"),
            (#"{"type":"digital","x":false}"#, "x"),
            (#"{"type":"digital","y":1.001}"#, "y"),
            (#"{"type":"text","fontName":"/tmp/font"}"#, "fontName"),
            (#"{"type":"text","text":"<script>alert(1)</script>"}"#, "text"),
            (#"{"type":"text","caption":"https://example.org"}"#, "caption"),
            (#"{"type":"text","text":"javascript:alert(1)"}"#, "text"),
            (#"{"type":"text","color":"123abc"}"#, "color"),
            (#"{"type":"text","caption":"eval(foo)"}"#, "caption"),
            (#"{"type":"text","text":"osascript -e example"}"#, "text"),
            (#"{"type":"digital","deadline":"2030-01-03T11:00:00Z"}"#, "deadline"),
            (#"{"type":"digital","motion":"zoom"}"#, "motion"),
            (#"{"type":"snow","style":"poster"}"#, "style"),
            (#"{"type":"snow","flight":1}"#, "flight"),
            (#"{"type":"rain","seed":1.5}"#, "seed"),
            (#"{"type":"rain","seed":4294967296}"#, "seed"),
            (#"{"type":"line","height":241}"#, "height"),
            (#"{"type":"circle","width":10,"strokeWidth":6}"#, "strokeWidth"),
            (#"{"type":"rectangle","height":6,"radius":4}"#, "radius"),
            (#"{"type":"gradient","imagePath":"test"}"#, "imagePath"),
            (#"{"type":"countdown","deadline":"2027-02-29T00:00:00Z"}"#, "deadline"),
            (#"{"type":"countdown","deadline":"2030-01-01"}"#, "deadline")
        ] { reject("{\"version\":1,\"layers\":[\(item)]}", "layers[0].\(field)") }
        func list(_ type: String, _ count: Int) -> String {
            let layers = Array(repeating: "{\"type\":\"\(type)\"}", count: count).joined(separator: ",")
            return "{\"version\":1,\"layers\":[\(layers)]}"
        }
        _ = try roundTrip(list("snow", 6))
        _ = try roundTrip(list("circle", 48))
        reject(list("snow", 7), "layers[6]")
        reject(list("text", 49), "layers")
        reject(String(repeating: " ", count: 256 * 1024) + list("text", 1), "$")
        print("Studio recipes OK, schema \(serialized.count) bytes, guide \(StudioRecipe.guide.count) characters")
    }
}
