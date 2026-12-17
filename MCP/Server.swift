import CoreFoundation
import Darwin
import Foundation

// Local newline-framed JSON-RPC. A modern request is self-contained, while
// initialize selects a legacy revision only for requests without modern metadata.
@main @MainActor
private struct Server {
    typealias Object = [String: Any]
    private static let current = "2026-07-28"
    private static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let supported = [current] + legacy
    private static let prefix = "io.modelcontextprotocol/"
    private static let identity = ["name": "liquid-engine", "version": "1.0.0"]
    private static let capabilities: Object = ["tools": Object()]
    private static let instructions = L("Соберите оформление обоев в JSON по образцу liquid_guide. Проверьте проект и покажите пользователю визуализацию на демонстрационном фоне. Сохраняйте в liquid_create только по просьбе пользователя. Фон человек выбирает в Liquid Engine. Сервер не видит его обои и не меняет рабочий стол.")
    private static let maxLine = 1_048_576
    private static let maxDesign = 256 * 1024
    private static let maxImage = 4 * 1024 * 1024
    private var negotiated: String?

    private enum Tool: String, CaseIterable {
        case guide = "liquid_guide"
        case validate = "liquid_validate"
        case preview = "liquid_preview"
        case create = "liquid_create"

        var summary: String {
            switch self {
            case .guide: L("Получить справку и готовый пример объекта design. Вызовите перед созданием обоев.")
            case .validate: L("Проверить структуру и значения design локально без сохранения.")
            case .preview: L("Получить PNG оформления design на демонстрационном фоне без доступа к фото пользователя.")
            case .create: L("Добавить design во входящие редактора Liquid Engine для ручного просмотра и применения.")
            }
        }
    }

    private func tools(for version: String) -> [Object] {
        var recipe = StudioRecipe.schema
        let definitions = recipe.removeValue(forKey: "$defs")
        recipe.removeValue(forKey: "$schema")
        var input: Object = ["type": "object", "properties": ["design": recipe],
                             "required": ["design"], "additionalProperties": false]
        // A JSON Pointer in the embedded schema starts at inputSchema.
        if let definitions { input["$defs"] = definitions }
        let empty: Object = ["type": "object", "properties": Object(), "additionalProperties": false]
        return Tool.allCases.map { tool in
            var item: Object = ["name": tool.rawValue, "description": tool.summary,
                                "inputSchema": tool == .guide ? empty : input]
            if version != "2024-11-05" {
                item["annotations"] = ["readOnlyHint": tool != .create, "idempotentHint": tool != .create,
                                       "destructiveHint": false, "openWorldHint": false]
            }
            return item
        }
    }

    private func invoke(_ tool: Tool, arguments: Object) -> Object {
        func text(_ message: String) -> Object { ["type": "text", "text": message] }
        func failure(_ message: String) -> Object { ["isError": true, "content": [text(message)]] }
        if tool == .guide {
            guard arguments.isEmpty else { return failure(L("liquid_guide вызывается без аргументов.")) }
            return ["content": [text(StudioRecipe.guide), text(StudioRecipe.example)], "isError": false]
        }
        guard arguments.count == 1, let design = arguments["design"] as? Object else {
            return failure(L("Передайте один аргумент design как объект JSON. Образец доступен в liquid_guide."))
        }
        guard let data = try? JSONSerialization.data(withJSONObject: design, options: [.withoutEscapingSlashes]),
              data.count <= Self.maxDesign else { return failure(L("Сократите JSON проекта до 256 КиБ.")) }
        let recipe: (name: String, style: WallpaperEffects)
        do {
            recipe = try StudioRecipe.decode(data)
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? L("Проверьте поля и значения по примеру liquid_guide.")
            return failure(L("Проект не прошёл проверку. {0}", String(reason.prefix(800))))
        }
        switch tool {
        case .validate:
            return ["content": [text(L("Проект прошёл проверку. Можно получить PNG через liquid_preview."))], "isError": false]
        case .preview:
            guard let png = try? StudioPreview.render(recipe.style), png.count <= Self.maxImage,
                  png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                return failure(L("Не удалось собрать PNG. Упростите оформление и повторите попытку."))
            }
            let image: Object = ["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()]
            return ["content": [image, text(L("Предпросмотр на демонстрационном фоне. Фон обоев выбирается в приложении."))],
                    "isError": false]
        case .create:
            do {
                let id = try StudioInbox.submit(data)
                let message = L("Проект «{0}» добавлен во входящие. Откройте Liquid Engine → Редактировать → ИИ, выберите проект и проверьте его на своих обоях. Рабочий стол не изменён.", recipe.name)
                    + "\nID " + id.uuidString
                return ["content": [text(message)], "isError": false]
            } catch {
                return failure(L("Не удалось сохранить проект. Проверьте свободное место и папку входящих Liquid Engine."))
            }
        case .guide:
            preconditionFailure("Guide is handled before validation")
        }
    }

    private static func error(_ code: Int, _ message: String, id: Any = NSNull(), data: Object? = nil) -> Object {
        var body: Object = ["code": code, "message": message]
        if let data { body["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": body]
    }

    private static func validID(_ value: Any) -> Bool {
        if value is String { return true }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        let n = number.doubleValue
        return n.isFinite && n == n.rounded()
    }

    private mutating func handle(_ json: Any) -> Object? {
        guard let message = json as? Object else { return Self.error(-32600, L("Некорректный запрос")) }
        guard message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String,
              message["result"] == nil, message["error"] == nil else {
            let id = message["id"].flatMap { Self.validID($0) ? $0 : nil }
            return Self.error(-32600, L("Некорректный запрос"), id: id ?? NSNull())
        }
        // Never dispatch tools (especially create) from a one-way notification.
        guard let id = message["id"] else { return nil }
        guard Self.validID(id) else { return Self.error(-32600, L("Некорректный идентификатор запроса")) }
        func invalid(_ reason: String) -> Object { Self.error(-32602, reason, id: id) }
        guard let params = (message["params"] ?? Object()) as? Object,
              let meta = (params["_meta"] ?? Object()) as? Object else {
            return invalid(L("Параметры и метаданные должны быть объектами"))
        }

        if method == "initialize" {
            guard let proposed = params["protocolVersion"] as? String, !proposed.isEmpty,
                  params["capabilities"] is Object, let info = params["clientInfo"] as? Object,
                  info["name"] is String, info["version"] is String else {
                return invalid(L("Укажите protocolVersion, capabilities и clientInfo"))
            }
            let version = Self.legacy.contains(proposed) ? proposed : Self.legacy[0]
            negotiated = version
            let result: Object = ["protocolVersion": version, "capabilities": Self.capabilities,
                                  "serverInfo": Self.identity, "instructions": Self.instructions]
            return ["jsonrpc": "2.0", "id": id, "result": result]
        }

        let version: String
        let declared = meta[Self.prefix + "protocolVersion"]
        let capabilities = meta[Self.prefix + "clientCapabilities"]
        if declared != nil || capabilities != nil || negotiated == nil || method == "server/discover" {
            guard let requested = declared as? String else {
                return invalid(L("Укажите params._meta.io.modelcontextprotocol/protocolVersion или вызовите initialize для старой версии протокола"))
            }
            guard requested == Self.current else {
                if Self.legacy.contains(requested) { return invalid(L("Для старых версий протокола сначала вызовите initialize")) }
                return Self.error(-32022, L("Версия протокола не поддерживается"), id: id,
                                  data: ["supported": Self.supported, "requested": requested])
            }
            guard capabilities is Object else {
                return invalid(L("Отсутствует или неверно задано поле io.modelcontextprotocol/clientCapabilities"))
            }
            version = requested
        } else if let negotiated {
            version = negotiated
        } else {
            return invalid(L("Не указана версия протокола"))
        }

        var result: Object
        switch method {
        case "server/discover":
            result = ["supportedVersions": Self.supported, "capabilities": Self.capabilities,
                      "instructions": Self.instructions]
        case "ping":
            result = [:]
        case "tools/list":
            guard params["cursor"] == nil else { return invalid(L("Некорректный курсор")) }
            result = ["tools": tools(for: version)]
        case "tools/call":
            guard let name = params["name"] as? String, let tool = Tool(rawValue: name) else {
                return invalid(L("Неизвестный инструмент"))
            }
            guard let arguments = (params["arguments"] ?? Object()) as? Object else {
                return invalid(L("Аргументы инструмента должны быть объектом"))
            }
            result = invoke(tool, arguments: arguments)
        default:
            return Self.error(-32601, L("Метод не найден"), id: id)
        }
        if version == Self.current {
            result["resultType"] = "complete"
            result["_meta"] = [Self.prefix + "serverInfo": Self.identity]
            if method == "server/discover" || method == "tools/list" {
                result["ttlMs"] = 300_000
                result["cacheScope"] = "public"
            }
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    // JSONSerialization accepts trailing commas and collapses duplicate
    // names. Detect those before extracting design so MCP and direct JSON
    // imports see the same data, even when a name uses Unicode escapes.
    private static func parse(_ line: Data) -> Any? {
        guard String(data: line, encoding: .utf8) != nil else { return nil }
        var quoted = false, escaped = false, depth = 0, keys = 0
        var last: UInt8 = 0
        for byte in line {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            switch byte {
            case 0: return nil
            case 9, 10, 13, 32: continue
            case 34: quoted = true
            case 58: keys += 1
            case 91, 123:
                depth += 1
                if depth > 64 { return nil }
            case 93, 125:
                depth -= 1
                if depth < 0 || last == 44 { return nil }
            default: break
            }
            last = byte
        }
        guard depth == 0, !quoted,
              let value = try? JSONSerialization.jsonObject(with: line, options: [.fragmentsAllowed]) else { return nil }
        func members(_ item: Any) -> Int {
            if let map = item as? Object { return map.values.reduce(map.count) { $0 + members($1) } }
            if let array = item as? [Any] { return array.reduce(0) { $0 + members($1) } }
            return 0
        }
        return members(value) == keys ? value : nil
    }

    private mutating func response(_ line: Data) -> Any? {
        guard let request = Self.parse(line) else {
            return Self.error(-32700, L("Ошибка разбора JSON"))
        }
        // Only the March 2025 revision specifies batched messages.
        if let batch = request as? [Any] {
            guard negotiated == "2025-03-26", !batch.isEmpty, batch.count <= 16 else {
                return Self.error(-32600, L("Некорректный или неподдерживаемый пакет запросов"))
            }
            let replies = batch.compactMap { handle($0) }
            return replies.isEmpty ? nil : replies
        }
        return handle(request)
    }

    private mutating func reply(_ line: Data, overflow: Bool) throws {
        try autoreleasepool {
            let result: Any?
            if overflow { result = Self.error(-32600, L("Запрос больше 1 МиБ")) }
            else { result = response(line) }
            guard let result else { return }
            var output = try JSONSerialization.data(withJSONObject: result, options: [.withoutEscapingSlashes])
            output.append(10)
            try FileHandle.standardOutput.write(contentsOf: output)
        }
    }

    // Consume an oversized line in bounded chunks and resynchronize at the
    // next newline. readLine() allocates the complete line before any check.
    private mutating func run() throws {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var line = Data()
        var overflow = false
        while true {
            let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 {
                if count == 0 && (!line.isEmpty || overflow) { try reply(line, overflow: overflow) }
                return
            }
            var start = 0
            while start < count {
                let end = buffer[start..<count].firstIndex(of: 10) ?? count
                if !overflow {
                    if line.count + end - start > Self.maxLine { overflow = true }
                    else { line.append(contentsOf: buffer[start..<end]) }
                }
                if end < count {
                    try reply(line, overflow: overflow)
                    line.removeAll(keepingCapacity: true)
                    overflow = false
                }
                start = end + 1
            }
        }
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        var server = Server()
        try? server.run()
    }
}
