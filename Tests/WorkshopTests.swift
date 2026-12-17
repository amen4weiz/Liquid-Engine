import Foundation

@main
struct WorkshopTests {
    static func main() async throws {
        precondition(Workshop.parseID(" 00123 \n") == "123")
        precondition(Workshop.parseID("https://steamcommunity.com/sharedfiles/filedetails/?id=123&x=abc") == "123")
        precondition(Workshop.parseID("steamcommunity.com/workshop/filedetails/?l=russian&id=987") == "987")
        for invalid in ["0", "+123", "12 34", "https://example.com/?id=1", "https://steamcommunity.com.evil.example/workshop/filedetails/?id=1", "https://steamcommunity.com/sharedfiles/filedetails/?id=1%26x%3D0"] {
            precondition(Workshop.parseID(invalid) == nil)
        }

        func json(_ data: Any) throws -> Data { try JSONSerialization.data(withJSONObject: data) }
        func page(_ rows: [[String: Any]]) throws -> Data {
            let result: [String: Any] = ["results": rows, "eresult": 1]
            let query: [String: Any] = ["queryKey": ["workshop_browse", 431960] as [Any], "state": ["data": result]]
            let nested = String(decoding: try json(["queries": [query]]), as: UTF8.self)
            let data = try json(["renderContext": ["queryData": nested]])
            return Data(#"<script type="application/json" id="valve-ssr-data" nonce="abcdef">"#.utf8) + data + Data("</script>".utf8)
        }
        let row: [String: Any] = [
            "title": "Берег", "publishedfileid": "42", "consumer_appid": 431960,
            "tags": [["tag": "Video"], ["tag": "1920 x 1080"]], "file_size": "123456789",
            "preview_url": "https://images.steamusercontent.com/ugc/123/abc/"
        ]
        let otherApp = row.merging(["consumer_appid": 100]) { _, new in new }
        let badImage = row.merging(["publishedfileid": "77", "preview_url": "https://images.steamusercontent.com.evil.example/ugc/abc"]) { _, new in new }
        let items = try Workshop.browse(page([otherApp, row, row, badImage]))
        precondition(items.count == 2 && items[0].id == "42" && items[0].title == "Берег" && items[0].bytes == 123456789)
        precondition(items[0].kind == .video && items[0].resolution == "1920 x 1080")
        precondition(items[0].tags == ["Video", "1920 x 1080"])
        precondition(WorkshopFilters(tags: ["video", "1920 x 1080"]).matches(items[0]))
        precondition(!WorkshopFilters(tags: ["Video", "Nature"]).matches(items[0]))
        let asset = row.merging(["tags": [["tag": "Asset"], ["tag": "Image"]]]) { _, new in new }
        precondition(Workshop.item(asset)?.kind == .unknown)
        precondition(items[0].preview?.host == "images.steamusercontent.com" && items[1].preview == nil)
        let empty = try Workshop.browse(page([]))
        precondition(empty.isEmpty)
        let detail = try json(["response": ["publishedfiledetails": [["title": "Test", "result": 1, "consumer_app_id": 431960, "publishedfileid": "73"]]]])
        let item = try Workshop.detail(detail, id: "73")
        precondition(item.kind == .unknown)
        precondition((try? Workshop.detail(detail, id: "42")) == nil)
        precondition((try? Workshop.browse(Data())) == nil)
        let group: [String: Any] = [
            "name": "Genre", "htmlelement": "checkbox",
            "tags": [["name": "Nature"], ["name": "Nature"], ["name": "Secret", "admin_only": true],
                     ["name": "New", "display_name": "Новый"]] as [[String: Any]]
        ]
        let declared = ["readytouse_tags": [group, ["name": "Type", "tags": [["name": "Video"]]]]]
        let loader: [String: Any] = ["app": ["appid": 431960], "declaredTags": declared]
        let loaderPage = try json(["loaderData": [String(decoding: try json(loader), as: UTF8.self)]])
        let html = Data(#"<script id="valve-ssr-data">"#.utf8) + loaderPage + Data("</script>".utf8)
        let catalog = try Workshop.catalog(from: html)
        precondition(catalog.count == 1 && catalog[0].multiple && catalog[0].title == "Жанр")
        precondition(catalog[0].tags.map(\.title) == ["Природа", "Новый"])
        precondition(!Workshop.defaultCatalog.isEmpty && (try? Workshop.catalog(from: Data())) == nil)
        let filters = WorkshopFilters(tags: ["Nature", "1920 x 1080"], sort: .trend, days: 30)
        let request = try Workshop.browseRequest("Океан + &", kind: .video, page: 2, filters: filters)
        let params = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(Set(params.filter { $0.name == "requiredtags[]" }.compactMap(\.value)) == ["Nature", "Video", "1920 x 1080"])
        precondition(params.contains(URLQueryItem(name: "days", value: "30")))
        precondition(params.contains(URLQueryItem(name: "searchtext", value: "Океан + &")))
        precondition(params.contains(URLQueryItem(name: "p", value: "2")))
        for sort in WorkshopSort.allCases {
            let request = try Workshop.browseRequest("ocean", kind: nil, page: 1, filters: .init(sort: sort))
            let expected = sort == .automatic ? "textsearch" : sort.rawValue
            precondition(request.url!.absoluteString.contains("browsesort=" + expected))
        }
        print("Workshop parser tests passed")

        guard CommandLine.arguments.contains("--live") else { return }
        let initial = try await Workshop.searchPage("", kind: .video, page: 1)
        precondition(initial.hasMore)
        let videos = initial.items
        precondition(!videos.isEmpty && videos.allSatisfy { $0.kind == .video })
        let ocean = try await Workshop.search("ocean", kind: .video, page: 2)
        precondition(!ocean.isEmpty && ocean.allSatisfy { $0.kind == .video })
        let id = ocean[0].id
        let single = try await Workshop.search("https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)", kind: nil, page: 1)
        precondition(single.first?.id == id && single.first?.kind == .video)
        let scenes = try await Workshop.search("forest", kind: .scene, page: 1)
        precondition(!scenes.isEmpty && scenes.allSatisfy { $0.kind == .scene })
        let realCatalog = try await Workshop.catalog()
        precondition(realCatalog.contains { $0.id == "Genre" && $0.tags.contains { $0.id == "Nature" } })
        precondition(realCatalog.contains { $0.id == "Resolution" && !$0.multiple })
        let filtered = try await Workshop.search("forest", kind: .video, page: 1, filters: filters)
        precondition(!filtered.isEmpty && filtered.allSatisfy { $0.kind == .video && filters.matches($0) })
        let newest = try await Workshop.search("", kind: .video, page: 1, filters: .init(tags: filters.tags, sort: .mostrecent))
        precondition(!newest.isEmpty && newest.allSatisfy(filters.matches))
        print("Steam catalog", realCatalog.count, "groups,", realCatalog.flatMap(\.tags).count, "tags. Forest", filtered.count, "recent", newest.count)
        print("Workshop live tests passed. Trending \(videos.count), text search page 2 \(ocean.count), ID \(id), scenes \(scenes.count)")
    }
}
