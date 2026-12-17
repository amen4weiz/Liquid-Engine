import Foundation

struct WorkshopTag: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
}

struct WorkshopCategory: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let multiple: Bool
    let tags: [WorkshopTag]
}

enum WorkshopSort: String, CaseIterable, Sendable {
    case automatic, trend, mostrecent, totaluniquesubscribers, lastupdated, toprated

    var title: String {
        switch self {
        case .automatic: L("По умолчанию")
        case .trend: L("В тренде")
        case .mostrecent: L("Сначала новые")
        case .totaluniquesubscribers: L("По числу подписчиков")
        case .lastupdated: L("Недавно обновлённые")
        case .toprated: L("По рейтингу")
        }
    }
}

struct WorkshopFilters: Equatable, Sendable {
    var tags: Set<String> = []
    var sort: WorkshopSort = .automatic
    var days = 7

    // Steam's repeated requiredtags[] parameters use AND, within a group too.
    func matches(_ item: WorkshopItem) -> Bool {
        tags.allSatisfy { tag in item.tags.contains { tag.caseInsensitiveCompare($0) == .orderedSame } }
    }
}

struct WorkshopItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let kind: WallpaperKind
    let preview: URL?
    let bytes: Int64
    let resolution: String?
    let tags: [String]

    init(id: String, title: String, kind: WallpaperKind, preview: URL?,
         bytes: Int64, resolution: String?, tags: [String] = []) {
        self.id = id
        self.title = title
        self.kind = kind
        self.preview = preview
        self.bytes = bytes
        self.resolution = resolution
        self.tags = tags
    }
}

/// Public metadata only. No Steam account, cookies, or API key needed.
enum Workshop {
    private typealias Object = [String: Any]
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 35
        return URLSession(configuration: config)
    }()

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static func validNumber(_ text: String) -> String? {
        guard !text.isEmpty, text.utf8.count <= 20, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt64(text), number > 0 else { return nil }
        return String(number)
    }

    static func parseID(_ query: String) -> String? {
        var trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = validNumber(trimmed) { return number }
        if trimmed.hasPrefix("steamcommunity.com/") { trimmed = "https://" + trimmed }
        guard let link = URLComponents(string: trimmed),
              ["https", "http"].contains(link.scheme?.lowercased() ?? ""),
              ["steamcommunity.com", "www.steamcommunity.com"].contains(link.host?.lowercased() ?? ""),
              link.user == nil, link.password == nil, link.port == nil,
              ["sharedfiles/filedetails", "workshop/filedetails"].contains(link.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
              let value = link.queryItems?.first(where: { $0.name == "id" })?.value else { return nil }
        return validNumber(value)
    }

    struct Page: Sendable {
        let items: [WorkshopItem]
        let hasMore: Bool
    }

    static func search(_ query: String, kind: WallpaperKind?, page: Int,
                       filters: WorkshopFilters = .init()) async throws -> [WorkshopItem] {
        try await searchPage(query, kind: kind, page: page, filters: filters).items
    }

    static func searchPage(_ query: String, kind: WallpaperKind?, page: Int,
                           filters: WorkshopFilters = .init()) async throws -> Page {
        try Task.checkCancellation()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = parseID(text) {
            guard page <= 1 else { return Page(items: [], hasMore: false) }
            var request = URLRequest(url: URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("itemcount=1&publishedfileids%5B0%5D=\(id)".utf8)
            return Page(items: [try detail(try await fetch(request), id: id)], hasMore: false)
        }
        guard !text.contains("://") else { throw Failure(L("Вставьте ссылку на отдельную работу в Мастерской Steam.")) }
        guard text.count <= 200 else { throw Failure(L("Сократите запрос до 200 символов.")) }
        let request = try browseRequest(text, kind: kind, page: page, filters: filters)
        let result = try browsePage(try await fetch(request), page: page)
        let items = result.items.filter { (kind == nil || $0.kind == kind) && filters.matches($0) }
        return Page(items: items, hasMore: result.hasMore)
    }

    static func browseRequest(_ text: String, kind: WallpaperKind?, page: Int, filters: WorkshopFilters) throws -> URLRequest {
        var url = URLComponents(string: "https://steamcommunity.com/workshop/browse/")!
        let sort = filters.sort == .automatic ? (text.isEmpty ? "trend" : "textsearch") : filters.sort.rawValue
        let days = [0, 1, 7, 30, 90, 180, 365].contains(filters.days) ? filters.days : 7
        var params = [
            URLQueryItem(name: "appid", value: "431960"),
            URLQueryItem(name: "browsesort", value: sort),
            URLQueryItem(name: "section", value: "readytouseitems"),
            URLQueryItem(name: "l", value: AppLanguage.steam),
            URLQueryItem(name: "p", value: String(max(1, page)))
        ]
        if sort == "trend" { params.append(URLQueryItem(name: "days", value: String(days))) }
        if !text.isEmpty { params.append(URLQueryItem(name: "searchtext", value: text)) }
        var required = filters.tags
        if let kind, [.video, .web, .scene, .application].contains(kind) {
            required.insert(kind.rawValue.capitalized)
        }
        params += required.sorted().map { URLQueryItem(name: "requiredtags[]", value: $0) }
        url.queryItems = params
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let endpoint = url.url, endpoint.absoluteString.utf8.count <= 8192 else {
            throw Failure(L("Слишком длинный запрос. Сократите текст или уберите часть тегов."))
        }
        return URLRequest(url: endpoint)
    }

    static func fetch(_ request: URLRequest) async throws -> Data {
        do {
            let (body, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
                  http.url?.host == request.url?.host else { throw Failure(L("Неожиданный ответ Steam.")) }
            if http.statusCode == 429 { throw Failure(L("Слишком много запросов. Повторите поиск позже.")) }
            guard (200...299).contains(http.statusCode), body.count < 8 * 1024 * 1024 else {
                throw Failure(L("Steam не вернул данные Мастерской (HTTP {0}).", http.statusCode))
            }
            return body
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw Failure(L("Не удалось подключиться к Steam. Проверьте соединение и повторите поиск."))
        }
    }

    // Public, server-rendered Steam Community search results. The embedded
    // React Query cache has a second JSON encoding inside the page metadata.
    private static func pageData(_ body: Data) throws -> Object {
        guard let html = String(data: body, encoding: .utf8),
              let marker = html.range(of: #"id="valve-ssr-data""#),
              let open = html[marker.upperBound...].firstIndex(of: ">"),
              let end = html.range(of: "</script>", range: open..<html.endIndex),
              let page = object(Data(html[html.index(after: open)..<end.lowerBound].utf8))
        else { throw Failure(L("Не удалось прочитать страницу Мастерской. Попробуйте найти обои по ссылке или ID.")) }
        return page
    }

    private static func queries(_ page: Object) -> [Object] {
        guard let context = page["renderContext"] as? Object, let nested = context["queryData"] as? String else { return [] }
        return object(Data(nested.utf8))?["queries"] as? [Object] ?? []
    }

    static func browse(_ body: Data) throws -> [WorkshopItem] {
        try browsePage(body, page: 1).items
    }

    static func browsePage(_ body: Data, page: Int) throws -> Page {
        let loaded = queries(try pageData(body))
        guard let query = loaded.first(where: { ($0["queryKey"] as? [Any])?.first as? String == "workshop_browse" }),
              let state = query["state"] as? Object, let result = state["data"] as? Object,
              result["eresult"] as? Int == 1, let rows = result["results"] as? [Object]
        else { throw Failure(L("Не удалось прочитать страницу Мастерской. Попробуйте найти обои по ссылке или ID.")) }
        var seen = Set<String>()
        let items = rows.compactMap(item).filter { seen.insert($0.id).inserted }
        let current = result["current_page"] as? Int ?? page
        let last = result["total_pages"] as? Int ?? (rows.count >= 30 ? page + 1 : page)
        return Page(items: items, hasMore: !rows.isEmpty && current == page && current < last)
    }

    static func detail(_ body: Data, id: String) throws -> WorkshopItem {
        guard let response = object(body)?["response"] as? Object,
              let row = (response["publishedfiledetails"] as? [Object])?.first, row["result"] as? Int == 1,
              let found = item(row), found.id == id else {
            throw Failure(L("Работа недоступна или не относится к Wallpaper Engine."))
        }
        return found
    }

    private static func object(_ data: Data) -> Object? {
        try? JSONSerialization.jsonObject(with: data) as? Object
    }

    static func item(_ row: [String: Any]) -> WorkshopItem? {
        // Steam's Web API and public browse page use different field names.
        guard (row["consumer_appid"] ?? row["consumer_app_id"]) as? Int == 431960,
              (row["file_type"] as? Int ?? 0) == 0, (row["banned"] as? NSNumber)?.boolValue != true,
              let raw = row["publishedfileid"] as? String, let id = validNumber(raw),
              let title = row["title"] as? String else { return nil }
        let tags = (row["tags"] as? [Object] ?? []).compactMap { $0["tag"] as? String }
        let kind = tags.lazy.compactMap { WallpaperKind(rawValue: $0.lowercased()) }
            .first { [.video, .web, .scene, .application].contains($0) } ?? .unknown
        let dimensions = tags.lazy.compactMap { tag in
            tag.firstMatch(of: #/[0-9]{2,5}\s*[x×]\s*[0-9]{2,5}/#).map { String($0.output) }
        }.first
        let size = (row["file_size"] as? NSNumber)?.int64Value ?? Int64(row["file_size"] as? String ?? "") ?? 0
        return WorkshopItem(id: id, title: title, kind: kind, preview: preview(row["preview_url"] as? String),
                            bytes: max(0, size), resolution: dimensions, tags: tags)
    }

    static func preview(_ raw: String?) -> URL? {
        guard let raw, var image = URLComponents(string: raw), image.scheme == "https",
              image.host == "images.steamusercontent.com" || image.host == "steamuserimages-a.akamaihd.net",
              image.port == nil, image.user == nil, image.password == nil, image.path.hasPrefix("/ugc/") else { return nil }
        image.fragment = nil
        image.percentEncodedQuery = "ima=fit&impolicy=Letterbox&imw=512&imh=300&letterbox=false"
        return image.url
    }
}

extension Workshop {
    // Steam currently returns English display_name values for app 431960 even
    // with l=russian. Keep its original names as query keys and localize only UI.
    // The same names provide an offline snapshot until the server responds.
    private static let groups: [(id: String, title: String, multiple: Bool, tags: [String])] = [
        ("Genre", L("Жанр"), true, [
            "Abstract", "Animal", "Anime", "Cartoon", "CGI", "Cyberpunk", "Fantasy", "Game", "Girls", "Guys",
            "Landscape", "Medieval", "Memes", "MMD", "Music", "Nature", "Pixel art", "Relaxing", "Retro", "Sci-Fi",
            "Sports", "Technology", "Television", "Vehicle", "Unspecified"
        ]),
        ("Miscellaneous", L("Особенности"), true, [
            "Approved", "Audio responsive", "3D", "Customizable", "Puppet Warp", "HDR",
            "Media Integration", "User Shortcut", "Video Texture", "Asset Pack"
        ]),
        ("Resolution", L("Разрешение"), false, [
            "Standard Definition", "1280 x 720", "1366 x 768", "1920 x 1080", "2560 x 1440", "3840 x 2160",
            "Ultrawide Standard Definition", "Ultrawide 2560 x 1080", "Ultrawide 3440 x 1440",
            "Dual Standard Definition", "Dual 3840 x 1080", "Dual 5120 x 1440", "Dual 7680 x 2160",
            "Triple Standard Definition", "Triple 4096 x 768", "Triple 5760 x 1080", "Triple 7680 x 1440", "Triple 11520 x 2160",
            "Portrait Standard Definition", "Portrait 720 x 1280", "Portrait 1080 x 1920", "Portrait 1440 x 2560",
            "Portrait 2160 x 3840", "Other resolution", "Dynamic resolution"
        ]),
        ("Age Rating", L("Возрастной рейтинг"), false, ["Everyone", "Questionable", "Mature"]),
        ("Category", L("Категория"), false, ["Wallpaper", "Preset", "Asset"]),
        ("Asset Type", L("Тип ресурса"), false, [
            "Particle", "Image", "Sound", "Model", "Text", "Sprite", "Fullscreen", "Composite", "Script", "Effect", "Scripted Layer"
        ]),
        ("Asset Genre", L("Тематика ресурса"), false, [
            "Audio Visualizer", "Background", "Character", "Clock", "Fire", "Interactive", "Magic", "Post Processing", "Smoke", "Space"
        ]),
        ("Script Type", L("Тип скрипта"), false, [
            "Boolean", "Number", "Vec2", "Vec3", "Vec4", "String", "No Animation", "Oversized"
        ])
    ]

    private static let names = [
        "Abstract": L("Абстракция"), "Animal": L("Животные"), "Anime": L("Аниме"), "Cartoon": L("Мультфильмы"),
        "Cyberpunk": L("Киберпанк"), "Fantasy": L("Фэнтези"), "Game": L("Игры"), "Girls": L("Девушки"), "Guys": L("Парни"),
        "Landscape": L("Пейзажи"), "Medieval": L("Средневековье"), "Memes": L("Мемы"), "Music": L("Музыка"), "Nature": L("Природа"),
        "Pixel art": L("Пиксель-арт"), "Relaxing": L("Релакс"), "Retro": L("Ретро"), "Sci-Fi": L("Научная фантастика"),
        "Sports": L("Спорт"), "Technology": L("Технологии"), "Television": L("Телевидение"), "Vehicle": L("Транспорт"),
        "Unspecified": L("Без жанра"), "Approved": L("Одобренные"), "Audio responsive": L("Реакция на звук"),
        "Customizable": L("С настройками"), "Puppet Warp": L("Кукольная анимация"), "Media Integration": L("Медиаплеер"),
        "User Shortcut": L("Ярлыки"), "Video Texture": L("Видеотекстура"), "Asset Pack": L("Набор ресурсов"),
        "Everyone": L("Для всех"), "Questionable": L("Спорный контент"), "Mature": L("Для взрослых"),
        "Other resolution": L("Другое разрешение"), "Dynamic resolution": L("Динамическое разрешение"),
        "Wallpaper": L("Обои"), "Preset": L("Пресет"), "Asset": L("Ресурс"), "Particle": L("Частицы"),
        "Image": L("Изображение"), "Sound": L("Звук"), "Model": L("Модель"), "Text": L("Текст"), "Sprite": L("Спрайт"),
        "Fullscreen": L("Полноэкранный"), "Composite": L("Составной"), "Script": L("Скрипт"), "Effect": L("Эффект"),
        "Scripted Layer": L("Слой со скриптом"), "Audio Visualizer": L("Визуализатор звука"), "Background": L("Фон"),
        "Character": L("Персонаж"), "Clock": L("Часы"), "Fire": L("Огонь"), "Interactive": L("Интерактивный"),
        "Magic": L("Магия"), "Post Processing": L("Постобработка"), "Smoke": L("Дым"), "Space": L("Космос"),
        "Boolean": L("Логический"), "Number": L("Число"), "String": L("Строка"), "No Animation": L("Без анимации"),
        "Oversized": L("Увеличенный размер")
    ]

    private static func tag(_ id: String, label: String? = nil) -> WorkshopTag {
        let title = names[id] ?? (label ?? id)
            .replacingOccurrences(of: "Standard Definition", with: "SD")
            .replacingOccurrences(of: "Ultrawide ", with: L("Сверхширокий · "))
            .replacingOccurrences(of: "Dual ", with: L("2 экрана · "))
            .replacingOccurrences(of: "Triple ", with: L("3 экрана · "))
            .replacingOccurrences(of: "Portrait ", with: L("Портрет · "))
            .replacingOccurrences(of: " x ", with: " × ")
        return WorkshopTag(id: id, title: title)
    }

    static let defaultCatalog = groups.map { group in
        WorkshopCategory(id: group.id, title: group.title, multiple: group.multiple, tags: group.tags.map { tag($0) })
    }

    static func catalog() async throws -> [WorkshopCategory] {
        let request = try browseRequest("", kind: nil, page: 1, filters: .init())
        return try catalog(from: await fetch(request))
    }

    static func catalog(from body: Data) throws -> [WorkshopCategory] {
        let page = try pageData(body)
        let data = queries(page).compactMap { query -> Object? in
            guard let key = query["queryKey"] as? [Any], key.count > 1, key[1] as? Int == 431960,
                  (key[0] as? String)?.hasPrefix("declared_tags") == true else { return nil }
            return (query["state"] as? Object)?["data"] as? Object
        }.first
        // Newer layouts also include this information in the application loader.
        let source = data?["readytouse_tags"] as? [Object] ?? (page["loaderData"] as? [String] ?? []).lazy.compactMap { text -> [Object]? in
            guard let loader = object(Data(text.utf8)), (loader["app"] as? Object)?["appid"] as? Int == 431960,
                  let tags = loader["declaredTags"] as? Object else { return nil }
            return tags["readytouse_tags"] as? [Object]
        }.first ?? []
        var result: [WorkshopCategory] = []
        for group in source {
            guard let id = group["name"] as? String, !id.isEmpty, id != "Type", !result.contains(where: { $0.id == id }),
                  let entries = group["tags"] as? [Object] else { continue }
            var seen = Set<String>()
            let tags = entries.compactMap { entry -> WorkshopTag? in
                guard entry["admin_only"] as? Bool != true, let name = entry["name"] as? String,
                      !name.isEmpty, name.utf8.count <= 160, seen.insert(name).inserted else { return nil }
                return tag(name, label: entry["display_name"] as? String)
            }
            if !tags.isEmpty {
                result.append(WorkshopCategory(id: id, title: groups.first { $0.id == id }?.title ?? id,
                                               multiple: group["htmlelement"] as? String == "checkbox", tags: tags))
            }
        }
        guard !result.isEmpty else { throw Failure(L("Steam не вернул категории Wallpaper Engine.")) }
        let order = groups.map(\.id)
        return result.sorted { (order.firstIndex(of: $0.id) ?? order.count) < (order.firstIndex(of: $1.id) ?? order.count) }
    }
}
