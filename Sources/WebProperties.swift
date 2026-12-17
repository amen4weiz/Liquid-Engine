import SwiftUI
import CryptoKit

enum WebProperties {
    struct Field: Identifiable {
        let id, title, type, initial: String
        let order: Double
        var bounds = 0.0...100.0
        var step = 1.0
        var options: [[String: String]] = []

        func clean(_ input: String) -> String {
            switch type {
            case "bool": return input == "true" || input == "1" ? "true" : "false"
            case "slider":
                let value = Double(input) ?? bounds.lowerBound
                return String(min(bounds.upperBound, max(bounds.lowerBound, value.isFinite ? value : bounds.lowerBound)))
            case "color":
                let values = input.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
                guard values.count == 3, values.allSatisfy(\.isFinite) else { return "1 1 1" }
                return values.map { String(min(1, max(0, $0))) }.joined(separator: " ")
            case "combo":
                return options.contains { $0["value"] == input } ? input : options.first?["value"] ?? ""
            default: return String(input.prefix(1024))
            }
        }

        func payload(_ override: String?) -> [String: Any] {
            let input = clean(override ?? initial)
            var result: [String: Any] = ["type": type, "text": title]
            switch type {
            case "bool": result["value"] = input == "true"
            case "slider":
                result["value"] = Double(input)
                result["min"] = bounds.lowerBound
                result["max"] = bounds.upperBound
            case "combo":
                result["options"] = options
                result["value"] = input
            default: result["value"] = input
            }
            return result
        }
    }

    private static func key(_ url: URL) -> String {
        "webProperties." + Data(SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))).base64EncodedString()
    }

    static func saved(_ url: URL) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key(url)) as? [String: String] ?? [:]
    }

    static func save(_ values: [String: String], for url: URL) {
        if values.isEmpty { UserDefaults.standard.removeObject(forKey: key(url)) }
        else { UserDefaults.standard.set(values, forKey: key(url)) }
    }

    static func fields(for url: URL) -> [Field] {
        typealias Object = [String: Any]
        guard url.isFileURL, ["html", "htm", "pkg", "json"].contains(url.pathExtension.lowercased()) else { return [] }
        let manifest = url.deletingLastPathComponent().appendingPathComponent("project.json")
        let fd = open(manifest.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return [] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var stats = stat()
        guard fstat(fd, &stats) == 0, stats.st_mode & S_IFMT == S_IFREG, (1...4_194_304).contains(stats.st_size),
              let data = try? handle.read(upToCount: Int(stats.st_size)),
              let project = try? JSONSerialization.jsonObject(with: data) as? Object,
              let general = project["general"] as? Object, let properties = general["properties"] as? Object else { return [] }
        let translations = general["localization"] as? [String: Object]
        let scene = ["pkg", "json"].contains(url.pathExtension.lowercased())
        let coast = scene && properties["clocklight"] != nil && properties["tuft"] != nil
        let counter = scene && properties["newproperty26"] != nil && properties["_4"] != nil && properties["newproperty21"] != nil
        let labels: [String:String] = coast ? [
            "master":L("Анимация"), "rate":L("Скорость, %"), "hair":L("Волосы и лента"), "jacket":L("Верхняя одежда"),
            "tuft":L("Пряди волос"), "hem":L("Складки ткани"), "lights":L("Огни на берегу"), "foam":L("Морская пена"),
            "sea":L("Волны"), "clock":L("Часы и дата"), "clocklight":L("Яркость часов, %")
        ] : counter ? [
            "newproperty":L("Название события"), "newproperty1":L("Показывать название"),
            "newproperty10":L("Цвет часов"), "newproperty11":L("Цвет даты"), "newproperty13":L("Дни"),
            "newproperty14":L("Часы отсчёта"), "newproperty15":L("Минуты"), "newproperty16":L("Секунды"),
            "newproperty17":L("Текущее время"), "newproperty18":L("Текущая дата"), "newproperty20":L("Круги от курсора"),
            "newproperty31":L("Тень текста"), "newproperty6":L("Цвет дней"), "newproperty7":L("Цвет часов отсчёта"),
            "newproperty8":L("Цвет минут"), "newproperty9":L("Цвет секунд"), "newproperty5":L("Цвет заголовка"),
            "newproperty21":L("Год"), "newproperty22":L("Месяц"), "newproperty23":L("Число"), "newproperty24":L("Час"),
            "newproperty25":L("Минута"), "newproperty26":L("Секунда"),
            "_1":L("После завершения · дни"), "_2":L("После завершения · часы"),
            "_3":L("После завершения · минуты"), "_4":L("После завершения · секунды")
        ] : [:]
        func label(_ raw: Any?, _ fallback: String) -> String {
            let token = raw as? String ?? fallback
            let value = translations?["ru-ru"]?[token] as? String ?? translations?["en-us"]?[token] as? String ?? token
            return String(value.prefix(160)).replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        }
        func string(_ value: Any?) -> String? { value as? String ?? (value as? NSNumber)?.stringValue }
        return properties.keys.sorted().prefix(512).compactMap { id -> Field? in
            guard id.wholeMatch(of: #/[a-zA-Z_][a-zA-Z_0-9]{0,127}/#) != nil,
                  !["__proto__", "constructor", "prototype"].contains(id),
                  let spec = properties[id] as? Object, let type = spec["type"] as? String,
                  ["bool", "slider", "color", "textinput", "combo"].contains(type) else { return nil }
            if (coast || counter) && labels[id] == nil { return nil }
            let order = (spec["order"] ?? spec["index"]) as? NSNumber
            var field = Field(id: id, title: labels[id] ?? label(spec["text"], id), type: type,
                              initial: string(spec["value"]) ?? "", order: order?.doubleValue ?? 0)
            if type == "slider" {
                let minValue = (spec["min"] as? NSNumber)?.doubleValue ?? 0
                let maxValue = (spec["max"] as? NSNumber)?.doubleValue ?? 100
                guard minValue < maxValue, minValue >= -1e9, maxValue <= 1e9 else { return nil }
                field.bounds = minValue...maxValue
                let precision = (spec["precision"] as? NSNumber)?.intValue ?? (spec["fraction"] as? Bool == true ? 2 : 1)
                field.step = min(maxValue - minValue, pow(10.0, 1.0 - Double(max(1, min(4, precision)))))
            } else if type == "combo" {
                var seen = Set<String>()
                for option in (spec["options"] as? [Object] ?? []).prefix(100) {
                    guard let value = string(option["value"]), value.count <= 256, seen.insert(value).inserted else { continue }
                    field.options.append(["value": value, "label": label(option["label"], value)])
                }
                if field.options.isEmpty { return nil }
            }
            return field
        }.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }

    static func script(for url: URL) -> String? {
        let fields = fields(for: url)
        guard !fields.isEmpty else { return nil }
        let values = saved(url)
        let object = Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.payload(values[$0.id])) })
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        // Only JSON values enter the script. Never evaluate project conditions or expressions.
        let json = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "<", with: #"\u003c"#)
            .replacingOccurrences(of: "\u{2028}", with: #"\u2028"#)
            .replacingOccurrences(of: "\u{2029}", with: #"\u2029"#)
        return "void window.wallpaperPropertyListener?.applyUserProperties?.(\(json));"
    }
}

struct WebSettingsView: View {
    let item: Wallpaper
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [String: String]
    private let fields: [WebProperties.Field]

    init(item: Wallpaper, onSave: @escaping () -> Void) {
        self.item = item
        self.onSave = onSave
        fields = WebProperties.fields(for: item.url)
        _draft = State(initialValue: WebProperties.saved(item.url))
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading) {
                    HStack(spacing: 5) {
                        Text(item.kind == .scene ? L("Параметры сцены") : L("Параметры веб-обоев")).font(.title2.bold())
                        if fields.isEmpty {
                            InfoButton(L("Нет доступных параметров"), L("В файле project.json автор обоев не указал настройки, которые поддерживает Liquid Engine."))
                        }
                    }
                    Text(item.title).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button(L("Сбросить")) { draft = [:] }.buttonStyle(.glass).disabled(draft.isEmpty)
            }
            if fields.isEmpty {
                ContentUnavailableView(L("Нет доступных параметров"), systemImage: "slider.horizontal.3")
            } else {
                Form {
                    if let date = deadline {
                        Section {
                            DatePicker(L("Событие"), selection: date, displayedComponents: [.date, .hourAndMinute])
                            if date.wrappedValue < Date() {
                                Text(L("Дата уже прошла."))
                                    .foregroundStyle(.secondary)
                            }
                        } header: {
                            HStack(spacing: 5) {
                                Text(L("Обратный отсчёт"))
                                InfoButton(L("Обратный отсчёт"), L("Выберите будущую дату и время события по местному времени Mac. Сохраните изменения, чтобы запустить отсчёт."))
                            }
                        }
                    }
                    ForEach(fields) { field in
                        if deadline == nil || !timeKeys.contains(field.id) { editor(field) }
                    }
                }.formStyle(.grouped)
            }
            HStack {
                Spacer()
                Button(L("Отмена")) { dismiss() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                Button(L("Сохранить")) {
                    WebProperties.save(draft, for: item.url)
                    onSave()
                    dismiss()
                }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(fields.isEmpty)
            }
        }.padding(24).frame(width: 540, height: 480)
    }

    private var timeKeys: [String] { (21...26).map { "newproperty" + String($0) } }
    private var deadline: Binding<Date>? {
        let keys = timeKeys
        guard item.kind == .scene, fields.contains(where: { $0.id == "_4" }),
              keys.allSatisfy({ key in fields.contains(where: { $0.id == key && $0.type == "textinput" }) }) else { return nil }
        return Binding(get: {
            let values = keys.map { key -> Int in
                Int(draft[key] ?? fields.first(where: { $0.id == key })?.initial ?? "") ?? 0
            }
            return Calendar.current.date(from: DateComponents(year: values[0], month: values[1], day: values[2],
                    hour: values[3], minute: values[4], second: values[5])) ?? Date()
        }, set: { date in
            for (key, part) in zip(keys, [Calendar.Component.year, .month, .day, .hour, .minute, .second]) {
                draft[key] = String(part == .second ? 0 : Calendar.current.component(part, from: date))
            }
        })
    }

    @ViewBuilder private func editor(_ field: WebProperties.Field) -> some View {
        let value = Binding<String>(get: { field.clean(draft[field.id] ?? field.initial) },
                                    set: { draft[field.id] = field.clean($0) })
        switch field.type {
        case "bool":
            Toggle(field.title, isOn: Binding(get: { value.wrappedValue == "true" },
                                              set: { value.wrappedValue = String($0) }))
        case "slider":
            let number = Binding<Double>(get: { Double(value.wrappedValue) ?? 0 }, set: { value.wrappedValue = String($0) })
            VStack {
                HStack {
                    Text(field.title)
                    Spacer()
                    Text(number.wrappedValue, format: .number.precision(.fractionLength(0...3))).monospacedDigit()
                }
                Slider(value: number, in: field.bounds, step: field.step).accessibilityLabel(field.title)
            }
        case "combo":
            Picker(field.title, selection: value) {
                ForEach(field.options, id: \.self) { option in Text(option["label"] ?? "").tag(option["value"] ?? "") }
            }
        case "color":
            ColorPicker(field.title, selection: Binding(get: {
                let rgb = value.wrappedValue.split(separator: " ").compactMap { Double($0) }
                return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
            }, set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                value.wrappedValue = "\(rgb.redComponent) \(rgb.greenComponent) \(rgb.blueComponent)"
            }), supportsOpacity: false)
        default:
            TextField(field.title, text: value)
        }
    }
}
