import Foundation
import Observation

/// The latest local Steam profile is only a pointer to a public page.
/// Steam's tokens, cookies and login name are never used.
struct SteamProfile: Equatable, Sendable {
    let id: String
    let name: String

    static func local() -> Self? {
        let config = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam/config/loginusers.vdf")
        guard let values = try? config.resourceValues(forKeys: [.fileSizeKey, .fileResourceTypeKey]),
              values.fileResourceType == .regular, (values.fileSize ?? Int.max) <= 2_097_152,
              let text = try? String(contentsOf: config, encoding: .utf8) else { return nil }
        return recent(in: text)
    }

    static func recent(in vdf: String) -> Self? {
        var entries = [(profile: Self, recent: Bool)]()
        var id: String?
        var name = ""
        var recent = false
        for line in vdf.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let key = text.wholeMatch(of: #/"([0-9]{17})"\s*\{?/#),
               let number = UInt64(key.1), (76561197960265729...76561202255233023).contains(number) {
                id = String(key.1)
                name = ""
                recent = false
            } else if let value = id {
                if text == "}" {
                    entries.append((Self(id: value, name: name.isEmpty ? "Steam · " + value.suffix(4) : name), recent))
                    id = nil
                } else if text.wholeMatch(of: #/"(?i:MostRecent)"\s*"1"/#) != nil {
                    recent = true
                } else if let persona = text.wholeMatch(of: #/"(?i:PersonaName)"\s*"(.*)"/#) {
                    name = String(persona.1.prefix(64)).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        let current = entries.filter(\.recent)
        if current.count == 1 { return current[0].profile }
        return entries.count == 1 ? entries[0].profile : nil
    }

    func favoritesURL(page: Int = 1) -> URL {
        var parts = URLComponents(string: "https://steamcommunity.com")!
        parts.path = "/profiles/\(id)/myworkshopfiles/"
        parts.queryItems = [
            .init(name: "appid", value: "431960"), .init(name: "browsefilter", value: "myfavorites"),
            .init(name: "browsesort", value: "myfavorites"), .init(name: "numperpage", value: "30"),
            .init(name: "l", value: "english"), .init(name: "p", value: String(max(1, page)))
        ]
        return parts.url!
    }
}

enum FavoriteService {
    enum Failure: LocalizedError {
        case access, unexpected, limit, missing
        var errorDescription: String? {
            switch self {
            case .access: L("Steam не открыл избранное для этого профиля. Попробуйте войти через Steam.")
            case .unexpected: L("Steam вернул неполные данные. Обновите список или откройте его через Steam.")
            case .limit: L("Слишком большой список избранного. Доступно до 100 страниц за один раз.")
            case .missing: L("Не найден активный профиль Steam на этом Mac. Войдите через Steam, чтобы получить избранное.")
            }
        }
    }

    struct Page {
        let ids: [String]
        let more: Bool
    }

    static func parse(_ body: Data) throws -> Page {
        guard let html = String(data: body, encoding: .utf8),
              html.firstMatch(of: #/class=["'][^"']*\bbrowseOption\s+selected\s+myfavorites\b[^"']*["']/#) != nil ||
              html.firstMatch(of: #/id=["']favoritedbyuser["'][^>]*(?i:\bchecked\b)/#) != nil
        else { throw Failure.access }
        guard let start = html.range(of: "workshopBrowseItems") else {
            if html.contains(#"id="no_items""#) { return Page(ids: [], more: false) }
            throw Failure.unexpected
        }
        // Only accept workshop tiles, never recommended items or links in captions.
        let end = html[start.upperBound...].range(of: "workshopBrowsePaging")?.lowerBound ?? html.endIndex
        var ids = [String]()
        var seen = Set<String>()
        for anchor in html[start.upperBound..<end].matches(of: #/<a\s+[^>]{1,2048}>/#) {
            let tag = anchor.0
            guard tag.firstMatch(of: #/\sclass=["'][^"']*\bugc\b[^"']*["']/#) != nil,
                  tag.firstMatch(of: #/\sdata-appid=["']431960["']/#) != nil,
                  let id = tag.firstMatch(of: #/\sdata-publishedfileid=["']([1-9][0-9]{0,19})["']/#)?.1,
                  UInt64(id) != nil, seen.insert(String(id)).inserted else { continue }
            ids.append(String(id))
        }
        guard !ids.isEmpty else { throw Failure.unexpected }
        guard let counts = html.firstMatch(of: #/workshopBrowsePagingInfo[^>]*>\s*Showing\s+[0-9,]+\s*[-–]\s*([0-9,]+)\s+of\s+([0-9,]+)/#),
              let last = Int(counts.1.replacingOccurrences(of: ",", with: "")),
              let total = Int(counts.2.replacingOccurrences(of: ",", with: "")) else {
            // Some pages have no paging controls at all.
            guard !html.contains("workshopBrowsePagingInfo") else { throw Failure.unexpected }
            return Page(ids: ids, more: false)
        }
        return Page(ids: ids, more: last < total)
    }

    static func publicIDs(_ profile: SteamProfile,
                          load: (URLRequest) async throws -> Data = Workshop.fetch) async throws -> [String] {
        var all = [String]()
        var seen = Set<String>()
        for page in 1...100 {
            try Task.checkCancellation()
            var request = URLRequest(url: profile.favoritesURL(page: page))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let result = try parse(try await load(request))
            let fresh = result.ids.filter { seen.insert($0).inserted }
            guard page == 1 || !fresh.isEmpty else { throw Failure.unexpected }
            all += fresh
            if !result.more { return all }
        }
        throw Failure.limit
    }

    static func details(_ raw: [String], load: (URLRequest) async throws -> Data = Workshop.fetch) async throws -> [WorkshopItem] {
        var seen = Set<String>()
        let ids = raw.filter { Workshop.parseID($0) == $0 && seen.insert($0).inserted }
        guard ids.count <= 3_000 else { throw Failure.limit }
        var result = [WorkshopItem]()
        for start in stride(from: 0, to: ids.count, by: 50) {
            try Task.checkCancellation()
            let batch = ids[start..<min(start + 50, ids.count)]
            var req = URLRequest(url: URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let params = batch.enumerated().map { "&publishedfileids%5B\($0.offset)%5D=\($0.element)" }.joined()
            req.httpBody = Data(("itemcount=\(batch.count)" + params).utf8)
            let data = try await load(req)
            try Task.checkCancellation()
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let response = obj["response"] as? [String: Any],
                  let rows = response["publishedfiledetails"] as? [[String: Any]] else { throw Failure.unexpected }
            let valid = rows.filter { $0["result"] as? Int == 1 }.compactMap(Workshop.item)
            let byID = Dictionary(valid.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            result += batch.compactMap { byID[$0] }
        }
        return result
    }
}

@Observable @MainActor
final class SteamFavorites {
    var query = ""
    var kind: WallpaperKind?
    var filters = WorkshopFilters()
    var results: [WorkshopItem] { filtered(query, kind: kind, filters: filters) }
    func resetFilters() {
        query = ""
        kind = nil
        filters = .init()
    }
    @ObservationIgnored private var lastRefresh: TimeInterval?
    var needsRefresh: Bool {
        guard !loading else { return false }
        guard let lastRefresh, error == nil else { return true }
        return ProcessInfo.processInfo.systemUptime - lastRefresh > 60
    }
    private(set) var profile: SteamProfile?
    private(set) var items: [WorkshopItem] = []
    private(set) var unavailable = 0
    private(set) var loading = false
    private(set) var error: String?
    private(set) var signedInList = false
    @ObservationIgnored private var job: Task<Void, Never>?

    func refresh(personal load: (@MainActor () async throws -> [String])? = nil, onExpired: (() -> Void)? = nil) {
        let detected = load == nil ? SteamProfile.local() : nil
        if detected?.id != profile?.id || signedInList != (load != nil) {
            items = []
            unavailable = 0
        }
        profile = detected
        signedInList = load != nil
        job?.cancel()
        error = nil
        loading = true
        job = Task { [weak self] in
            defer { if !Task.isCancelled { self?.loading = false } }
            do {
                let keys: [String]
                if let load { keys = try await load() }
                else if let detected { keys = try await FavoriteService.publicIDs(detected) }
                else { throw FavoriteService.Failure.missing }
                try Task.checkCancellation()
                let result = try await FavoriteService.details(keys)
                try Task.checkCancellation()
                self?.lastRefresh = ProcessInfo.processInfo.systemUptime
                self?.items = result
                self?.unavailable = max(0, Set(keys).count - result.count)
            } catch {
                if !Task.isCancelled {
                    self?.error = error.localizedDescription
                    if case SteamBridge.Failure.expired = error { onExpired?() }
                }
            }
        }
    }

    func cancel() {
        job?.cancel()
        job = nil
        lastRefresh = nil
        resetFilters()
        loading = false
        profile = nil
        signedInList = false
        items = []
        unavailable = 0
        error = nil
    }

    func filtered(_ query: String, kind: WallpaperKind?, filters: WorkshopFilters) -> [WorkshopItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = Workshop.parseID(term)
        return items.filter { item in
            (kind == nil || kind == item.kind) && filters.matches(item) &&
                (term.isEmpty || item.id == id || item.title.localizedCaseInsensitiveContains(term))
        }
    }
}
