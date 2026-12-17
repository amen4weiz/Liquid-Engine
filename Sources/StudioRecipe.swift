import Foundation

// Each descriptor controls reading, writing, chat instructions and the MCP schema.
// Recipes contain only scalar presentation parameters, never native project data.
private typealias RecipeObject = [String: Any]

private struct RecipeError: LocalizedError {
    let errorDescription: String?
    init(_ path: String, _ message: String) { errorDescription = "\(path) — \(message)" }
}

private func recipeNumber(_ raw: Any) -> Double? {
    guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
    // JSONSerialization can represent longer fractions as NSDecimalNumber.
    // Its doubleValue rounds twice on macOS, so parse the original decimal.
    if let decimal = n as? NSDecimalNumber { return Double(decimal.stringValue) }
    return n.doubleValue
}

private struct Format<T> {
    let schema: RecipeObject
    let hint: String
    let read: (Any) -> T?
    let write: (T) -> Any?

    init(_ schema: RecipeObject, _ hint: String, _ read: @escaping (Any) -> T?, _ write: @escaping (T) -> Any? = { $0 }) {
        self.schema = schema
        self.hint = hint
        self.read = read
        self.write = write
    }

    func optional() -> Format<T?> {
        Format<T?>(schema, hint, { read($0).map(Optional.some) }, { $0.flatMap(write) })
    }

    static func number(_ low: Double, _ high: Double) -> Self where T == Double {
        Self(["type": "number", "minimum": low, "maximum": high],
             String(format: "%g…%g", low, high), { raw in
            guard let n = recipeNumber(raw), (low...high).contains(n) else { return nil }
            return n
        }, { value in
            let decimal = NSDecimalNumber(string: String(value))
            return decimal == .notANumber ? NSNumber(value: value) : decimal
        })
    }

    static func seed() -> Self where T == UInt32 {
        Self(["type": "integer", "minimum": 0, "maximum": UInt32.max], "0…4294967295", {
            recipeNumber($0).flatMap(UInt32.init(exactly:))
        })
    }

    static func flag() -> Self where T == Bool {
        Self(["type": "boolean"], "true|false", {
            guard let n = $0 as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            return n.boolValue
        })
    }

    static func choice(_ values: [T]) -> Self where T: RawRepresentable, T.RawValue == String {
        let options = values.map(\.rawValue)
        return Self(["type": "string", "enum": options], options.joined(separator: "|"), {
            guard let value = $0 as? String, options.contains(value) else { return nil }
            return T(rawValue: value)
        }, { $0.rawValue })
    }

    static func choice() -> Self where T: RawRepresentable & CaseIterable, T.RawValue == String {
        choice(Array(T.allCases))
    }

    static func color() -> Self where T == StudioColor {
        Self(["type": "string", "pattern": "^#[a-fA-F0-9]{6}$"], "#RRGGBB", {
            guard let hex = $0 as? String, hex.utf8.count == 7, hex.hasPrefix("#") else { return nil }
            return StudioColor(hex: hex)
        }, { $0.hex })
    }

    static func plain(_ limit: Int) -> Self where T == String {
        Self(["type": "string", "maxLength": limit, "description": L("Обычный текст без ссылок, путей и кода.")],
             L("текст до {0}", limit), { raw in
            guard let text = raw as? String, text.unicodeScalars.count <= limit else { return nil }
            // Display-only strings. Block recognisable paths, markup, URI schemes
            // and script fragments even though nothing here evaluates strings.
            let forbidden = #"(?i)[\x00-\x08\x0B\x0C\x0E-\x1F\x7F/\\<>{}`]|(?:\b(?:file|data|http[s]?|ftp|javascript|mailto|vbscript|www)\s*[:.]|\b[\p{L}\d-]+\.[a-z]{2,}\b)|(?:\b(?:function|import|def)\s+\w|\b(?:var|const|let)\s+\w+\s*=|\b(?:eval|alert|exec|system|print|fetch)\s*\(|\b[a-z_]\w*\(|\$\(|=>|(?:^|[\n;])\s*(?:sudo|osascript|sh|bash|zsh|curl|python3?)\s+)"#
            return text.range(of: forbidden, options: .regularExpression) == nil ? text : nil
        })
    }

    static func date() -> Self where T == Date {
        Self(["type": "string", "format": "date-time"], "ISO 8601", { raw in
            guard let text = raw as? String, text.utf8.count <= 29,
                  text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-2][0-9]:[0-5][0-9]:[0-5][0-9](\.[0-9]{1,3})?(Z|[+-][0-2][0-9]:[0-5][0-9])\z"#, options: .regularExpression) != nil
            else { return nil }
            // ISO8601DateFormatter rolls 29 February into March on non-leap years.
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss" + (text.contains(".") ? ".SSS" : "") + "XXXXX"
            guard let date = formatter.date(from: text), (.distantPast...Date.distantFuture).contains(date) else { return nil }
            return date
        }, { date in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions.insert(.withFractionalSeconds)
            return formatter.string(from: date)
        })
    }
}

private struct Field<Model> {
    let key: String
    let schema: RecipeObject
    let hint: String
    let set: (inout Model, Any) -> Bool
    let difference: (Model, Model) -> Any?

    init<T: Equatable>(_ key: String, _ path: WritableKeyPath<Model, T>, _ format: Format<T>) {
        self.key = key
        schema = format.schema
        hint = format.hint
        set = { model, raw in
            guard let value = format.read(raw) else { return false }
            model[keyPath: path] = value
            return true
        }
        difference = { model, defaults in
            let value = model[keyPath: path]
            return value == defaults[keyPath: path] ? nil : format.write(value)
        }
    }
}

@MainActor
enum StudioRecipe {
    private static let maxBytes = 256 * 1024
    private static let maxLayers = 48
    private static let maxParticles = 6
    private static let title = Format<String>.plain(80)
    private static let textTypes = StudioText.Kind.allCases.map(\.rawValue)
    private static let artTypes = ["circle", "rectangle", "line", "gradient"]
    private static let particleTypes = ["snow", "rain", "fireflies", "stars"]

    private struct Base {
        var effects = WallpaperEffects()
        var overlay = WallpaperOverlay()
    }

    private struct Row {
        var layer: StudioLayer
        var text = StudioText()
        var art = StudioArt()
        var field = StudioParticles(mode: .snow)

        init(_ value: StudioLayer) {
            layer = value
            switch value.content {
            case .text(let v): text = v
            case .art(let v): art = v
            case .particles(let v): field = v
            }
        }

        var type: String {
            switch layer.content {
            case .text: text.kind.rawValue
            case .art: art.kind.rawValue
            case .particles: field.mode.rawValue
            }
        }

        func materialize() -> StudioLayer {
            var value = layer
            switch layer.content {
            case .text: value.content = .text(text)
            case .art: value.content = .art(art)
            case .particles: value.content = .particles(field)
            }
            return value.normalized
        }
    }

    private static let base: [Field<Base>] = [
        .init("brightness", \.effects.brightness, .number(-0.5, 0.5)),
        .init("contrast", \.effects.contrast, .number(0.5, 1.5)),
        .init("saturation", \.effects.saturation, .number(0, 2)),
        .init("hue", \.effects.hue, Format<Double>.number(-180, 180).optional()),
        .init("temperature", \.effects.temperature, Format<Double>.number(-1, 1).optional()),
        .init("speed", \.effects.speed, .number(0.25, 2)),
        .init("parallax", \.effects.parallax, .number(0, 1)),
        .init("vignette", \.effects.vignette, .number(0, 1)),
        .init("vignetteTint", \.effects.vignetteTint, Format<StudioColor>.color().optional()),
        .init("cursor", \.overlay.cursor, .choice()),
        .init("cursorStrength", \.overlay.strength, .number(0, 1)),
        .init("cursorSize", \.overlay.cursorSize, .number(0.5, 2)),
        .init("cursorDuration", \.overlay.cursorDuration, .number(0.5, 2)),
        .init("cursorTint", \.overlay.cursorTint, Format<StudioColor>.color().optional())
    ]

    private static let common: [Field<Row>] = [
        .init("name", \.layer.name, title),
        .init("visible", \.layer.visible, .flag()),
        .init("locked", \.layer.locked, .flag()),
        .init("opacity", \.layer.opacity, .number(0, 1))
    ]

    private static let placement: [Field<Row>] = [
        .init("x", \.layer.x, .number(0, 1)),
        .init("y", \.layer.y, .number(0, 1)),
        .init("zoom", \.layer.zoom, .number(0.1, 4)),
        .init("angle", \.layer.angle, .number(-180, 180)),
        .init("motion", \.layer.motion, .choice()),
        .init("duration", \.layer.duration, .number(0.5, 60)),
        .init("amount", \.layer.amount, .number(0, 1)),
        .init("depth", \.layer.depth, .number(-1, 1))
    ]

    private static let typography: [Field<Row>] = [
        .init("style", \.text.style, .choice()),
        .init("text", \.text.text, .plain(4096)),
        .init("caption", \.text.caption, .plain(1024)),
        .init("fontName", \.text.fontName, .plain(160)),
        .init("fontSize", \.text.fontSize, .number(12, 320)),
        .init("captionFontName", \.text.captionFontName, .plain(160)),
        .init("captionSize", \.text.captionSize, .number(8, 120)),
        .init("bold", \.text.bold, .flag()),
        .init("italic", \.text.italic, .flag()),
        .init("tracking", \.text.tracking, .number(-8, 32)),
        .init("lineSpacing", \.text.lineSpacing, .number(0, 60)),
        .init("alignment", \.text.alignment, .choice()),
        .init("color", \.text.color, .color()),
        .init("captionColor", \.text.captionColor, .color()),
        .init("background", \.text.background, .color()),
        .init("backgroundOpacity", \.text.backgroundOpacity, .number(0, 1)),
        .init("radius", \.text.radius, .number(0, 120)),
        .init("shadow", \.text.shadow, .number(0, 1)),
        .init("seconds", \.text.seconds, .flag()),
        .init("twelveHour", \.text.twelveHour, .flag()),
        .init("longDate", \.text.longDate, .flag()),
        .init("showDate", \.text.showDate, .flag())
    ]

    private static let paint: [Field<Row>] = [
        .init("color", \.art.color, .color()),
        .init("second", \.art.second, .color()),
        .init("alpha", \.art.alpha, .number(0, 1)),
        .init("secondAlpha", \.art.secondAlpha, .number(0, 1)),
        .init("gradientAngle", \.art.angle, .number(0, 360))
    ]

    private static let shape: [Field<Row>] = [
        .init("width", \.art.width, .number(1, 2880)),
        .init("gradient", \.art.gradient, .flag()),
        .init("strokeWidth", \.art.strokeWidth, .number(0, 80)),
        .init("stroke", \.art.stroke, .color()),
        .init("strokeAlpha", \.art.strokeAlpha, .number(0, 1))
    ]

    private static let weather: [Field<Row>] = [
        .init("intensity", \.field.intensity, .number(0, 1)),
        .init("size", \.field.settings.size, .number(0.5, 2)),
        .init("tempo", \.field.settings.tempo, .number(0.25, 2)),
        .init("tint", \.field.settings.tint, Format<StudioColor>.color().optional()),
        .init("seed", \.field.settings.seed, Format<UInt32>.seed().optional()),
        .init("particleOpacity", \.field.settings.detail.opacity, .number(0, 1)),
        .init("particleDepth", \.field.settings.detail.depth, .number(0, 1.5))
    ]

    private static func extra(_ type: String) -> [Field<Row>] {
        let wind = Field<Row>("wind", \.field.settings.wind, .number(-1, 1))
        let flicker = Field<Row>("flicker", \.field.settings.detail.flicker, .number(0, 1))
        switch type {
        case "countdown": return [.init("deadline", \.text.deadline, .date()),
                                  .init("finishedText", \.text.finishedText, .plain(256))]
        case "snow": return [wind, .init("style", \.field.settings.detail.style, .choice([.calm, .flakes, .blizzard])),
                             .init("swirl", \.field.settings.detail.swirl, .number(0, 2))]
        case "rain": return [wind, .init("dropLength", \.field.settings.detail.dropLength, .number(0.25, 2.5))]
        case "stars": return [flicker]
        case "fireflies": return [flicker, .init("flight", \.field.settings.detail.flight, .number(0, 2))]
        case "rectangle", "line":
            return [.init("height", \.art.height, .number(1, type == "line" ? 240 : 1800)),
                    .init("radius", \.art.radius, .number(0, type == "line" ? 120 : 900))]
        default: return []
        }
    }

    private static func fields(_ type: String) -> [Field<Row>] {
        if particleTypes.contains(type) { return common + weather + extra(type) }
        if textTypes.contains(type) { return common + placement + typography + extra(type) }
        return common + placement + paint + (type == "gradient" ? [] : shape) + extra(type)
    }
}

extension StudioRecipe {
    private static func defaults(_ type: String, path: String, style: StudioText.Style? = nil) throws -> Row {
        if let kind = StudioText.Kind(rawValue: type) {
            var row = Row(kind.makeLayer())
            if let style { row.text.apply(style) }
            return row
        }
        if particleTypes.contains(type), let mode = Ambience(rawValue: type) {
            return Row(StudioLayer(content: .particles(StudioParticles(mode: mode))))
        }
        let art: StudioArt
        switch type {
        case "circle": art = .circle()
        case "rectangle": art = .rectangle()
        case "line": art = .line()
        case "gradient": art = .gradient()
        case "image": throw RecipeError(path, L("изображения нужно добавлять вручную в редакторе"))
        default: throw RecipeError(path, L("неизвестный тип слоя"))
        }
        return Row(StudioLayer(content: .art(art)))
    }

    private static func checkKeys(_ object: RecipeObject, allowed: [String], path: String) throws {
        if let key = object.keys.sorted().first(where: { !allowed.contains($0) }) {
            let name = key.prefix(64).filter { $0.isLetter || $0.isNumber || $0 == "_" }
            throw RecipeError("\(path).\(name)", L("неизвестное поле"))
        }
    }

    private static func apply<T>(_ object: RecipeObject, to model: inout T, using fields: [Field<T>], path: String) throws {
        try checkKeys(object, allowed: fields.map(\.key), path: path)
        for field in fields {
            if let raw = object[field.key], !field.set(&model, raw) {
                let reason = field.schema["maxLength"] != nil ? L("{0} символов без путей, ссылок и кода", field.hint) : field.hint
                throw RecipeError("\(path).\(field.key)", L("ожидается {0}", reason))
            }
        }
    }

    // Foundation accepts trailing commas and silently overwrites duplicate keys.
    // Count member separators outside strings, including escaped duplicate keys.
    private static func parse(_ data: Data) throws -> RecipeObject {
        guard data.count <= maxBytes else { throw RecipeError("$", L("максимум 256 КиБ")) }
        var previous: UInt8 = 0, depth = 0, members = 0
        var inString = false, escaped = false
        for byte in data {
            if inString {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { inString = false }
                continue
            }
            switch byte {
            case 9, 10, 13, 32: continue
            case 34: inString = true
            case 58: members += 1
            case 91, 123:
                depth += 1
                if depth > 3 { throw RecipeError("$", L("слишком много уровней вложенности")) }
            case 93, 125:
                depth -= 1
                if previous == 44 { throw RecipeError("$", L("лишняя запятая в JSON")) }
            case 0: throw RecipeError("$", L("нужен JSON в UTF-8"))
            default: break
            }
            previous = byte
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? RecipeObject else {
            throw RecipeError("$", L("ожидается один корректный JSON-объект в UTF-8"))
        }
        func count(_ value: Any) -> Int {
            if let map = value as? RecipeObject { return map.values.reduce(map.count) { $0 + count($1) } }
            if let array = value as? [Any] { return array.reduce(0) { $0 + count($1) } }
            return 0
        }
        guard count(object) == members else { throw RecipeError("$", L("ключи не должны повторяться")) }
        return object
    }

    static func decode(_ data: Data) throws -> (name: String, style: WallpaperEffects) {
        let doc = try parse(data)
        try checkKeys(doc, allowed: ["version", "name", "base", "layers"], path: "$")
        guard let version = doc["version"], recipeNumber(version) == 1 else {
            throw RecipeError("version", L("поддерживается только версия 1"))
        }
        guard let name = title.read(doc["name"] ?? L("Мой дизайн")) else {
            throw RecipeError("name", L("до 80 символов без путей, ссылок и кода"))
        }
        guard let layers = doc["layers"] as? [Any], layers.count <= maxLayers else {
            throw RecipeError("layers", L("ожидается массив до {0} слоёв", maxLayers))
        }
        var result = Base()
        if let value = doc["base"] {
            guard let properties = value as? RecipeObject else { throw RecipeError("base", L("ожидается объект")) }
            try apply(properties, to: &result, using: base, path: "base")
            result.effects.overlay = result.overlay == WallpaperOverlay() ? nil : result.overlay
        }
        var particles = 0
        result.effects.stack = try layers.enumerated().map { index, value in
            let path = "layers[\(index)]"
            guard var properties = value as? RecipeObject, let type = properties.removeValue(forKey: "type") as? String else {
                throw RecipeError(path + ".type", L("укажите тип слоя"))
            }
            if particleTypes.contains(type) {
                particles += 1
                guard particles <= maxParticles else { throw RecipeError(path, L("не более {0} слоёв частиц", maxParticles)) }
            }
            let style = (properties["style"] as? String).flatMap(StudioText.Style.init(rawValue:))
            var row = try defaults(type, path: path + ".type", style: style)
            try apply(properties, to: &row, using: fields(type), path: path)
            if artTypes.contains(type) {
                let normalized = row.art.normalized
                if properties["radius"] != nil, normalized.radius != row.art.radius {
                    throw RecipeError(path + ".radius", L("радиус больше половины меньшей стороны"))
                }
                if normalized.strokeWidth != row.art.strokeWidth {
                    throw RecipeError(path + ".strokeWidth", L("обводка больше половины меньшей стороны"))
                }
            }
            return row.materialize()
        }
        return (name, result.effects)
    }

    private static func differences<T>(_ value: T, from defaults: T, using fields: [Field<T>]) -> RecipeObject {
        var object = RecipeObject()
        for field in fields { object[field.key] = field.difference(value, defaults) }
        return object
    }

    static func encode(name: String, style: WallpaperEffects) throws -> Data {
        guard style.stack.count <= maxLayers else { throw RecipeError("layers", L("не более {0} слоёв", maxLayers)) }
        let effects = style.forEditing()
        let settings = Base(effects: effects, overlay: effects.overlay ?? WallpaperOverlay())
        let properties = differences(settings, from: Base(), using: base)
        let layers = try effects.stack.enumerated().map { index, layer -> RecipeObject in
            let row = Row(layer)
            let type = row.type
            var baseline = try defaults(type, path: "layers[\(index)].type")
            let changedStyle = row.text.style != baseline.text.style
            if changedStyle { baseline.text.apply(row.text.style) }
            var object = differences(row, from: baseline, using: fields(type))
            object["type"] = type
            if changedStyle { object["style"] = row.text.style.rawValue }
            // Only countdown layers have a time-dependent default.
            if type == "countdown" { object["deadline"] = Format<Date>.date().write(row.text.deadline) }
            return object
        }
        var doc: RecipeObject = ["version": 1, "name": name, "layers": layers]
        if !properties.isEmpty { doc["base"] = properties }
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
        // Apply the same safety and resource rules to manually edited projects.
        _ = try decode(data)
        return data
    }
}

extension StudioRecipe {
    private static let layout = L("Первый слой сверху. x и y — центр слоя, отсчёт от левого верхнего угла вправо и вниз. Размеры заданы для экрана 1440×900, angle — поворот по часовой стрелке в градусах, duration — секунды, amount — сила движения, depth — отклик на курсор.")

    // Keep quotes and control characters in translated titles valid JSON.
    private static func jsonTitle(_ title: String) -> String {
        guard let data = try? JSONEncoder().encode(title) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    static var schema: [String: Any] {
        func properties<T>(_ list: [Field<T>]) -> RecipeObject {
            Dictionary(uniqueKeysWithValues: list.map { ($0.key, $0.schema) })
        }
        let groups = [textTypes.filter { $0 != "countdown" }, ["countdown"]] + (artTypes + particleTypes).map { [$0] }
        let variants: [RecipeObject] = groups.map { types in
            var values = properties(fields(types[0]))
            values["type"] = ["type": "string", "enum": types]
            return ["type": "object", "required": ["type"], "properties": values, "additionalProperties": false]
        }
        let layers: RecipeObject = [
            "type": "array", "items": ["oneOf": variants], "maxItems": maxLayers,
            "description": L("{0} Не более {1} слоёв частиц.", layout, maxParticles),
            "contains": ["type": "object", "required": ["type"], "properties": ["type": ["enum": particleTypes]]],
            "minContains": 0, "maxContains": maxParticles
        ]
        let settings: RecipeObject = ["type": "object", "properties": properties(base), "additionalProperties": false]
        let top: RecipeObject = ["version": ["type": "integer", "const": 1], "name": title.schema,
                                 "base": settings, "layers": layers]
        return ["type": "object", "properties": top, "required": ["version", "layers"], "additionalProperties": false]
    }

    static var guide: String {
        func describe<T>(_ list: [Field<T>]) -> String {
            list.map { "\($0.key)(\($0.hint))" }.joined(separator: ", ")
        }
        let extras = (["countdown", "rectangle", "line"] + particleTypes).map {
            "\($0) — \(describe(extra($0)))"
        }.joined(separator: "\n")
        let template = #"{"version":1,"name":\#(jsonTitle(L("Название"))),"base":{},"layers":[{"type":"digital"}]}"#
        return [
            L("Верни один JSON-объект вида {0}.", template),
            L("Обязательны version, layers и type каждого слоя. Пропускай лишние настройки. Не добавляй другие поля, ссылки, файлы, код и Markdown. До 256 КиБ, {0} слоёв и {1} слоёв частиц.", maxLayers, maxParticles),
            layout,
            "base — \(describe(base)).",
            L("Все слои — {0}.", describe(common)),
            L("Кроме частиц — {0}.", describe(placement)),
            "\(textTypes.joined(separator: ", ")) — \(describe(typography)).",
            L("Стиль применяется перед отдельными настройками. deadline для countdown с часовым поясом, например 2030-01-01T00:00:00+04:00."),
            "\(artTypes.joined(separator: ", ")) — \(describe(paint)).",
            L("gradient покрывает экран. circle, rectangle и line также принимают {0}. width у круга — диаметр. Радиус и обводка не больше половины меньшей стороны.", describe(shape)),
            L("Частицы {0} — {1}.", particleTypes.joined(separator: ", "), describe(weather)),
            L("Дополнительно для отдельных типов"),
            extras
        ].joined(separator: "\n")
    }

    static let example = """
    {
      "version": 1, "name": \(jsonTitle(L("Полярное сияние"))),
      "base": {"brightness": -0.07, "vignette": 0.26, "vignetteTint": "#111B39", "parallax": 0.18},
      "layers": [
        {"type": "digital", "x": 0.23, "y": 0.31, "style": "rounded", "fontSize": 96, "showDate": true, "backgroundOpacity": 0, "captionColor": "#91F9DC"},
        {"type": "line", "x": 0.23, "y": 0.43, "width": 172, "height": 3, "gradient": true, "color": "#91F9DC", "second": "#AAA2FF", "motion": "pulse", "duration": 8},
        {"type": "stars", "intensity": 0.19, "flicker": 0.56, "tint": "#DDF9FF"},
        {"type": "gradient", "color": "#0A1D38", "alpha": 0.72, "second": "#24183D", "secondAlpha": 0, "gradientAngle": 0}
      ]
    }
    """
}
