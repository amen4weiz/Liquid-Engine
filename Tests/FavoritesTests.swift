import Foundation

@main
struct FavoritesTests {
    @MainActor static func main() async throws {
        let vdf = """
        "users"
        {
            "76561198000000003"
            {
                "MostRecent"    "0"
            }
            "76561198000000004"
            {
                "PersonaName"    "Test {player}"
                "MostRecent"    "1"
            }
        }
        """
        guard let profile = SteamProfile.recent(in: vdf) else { exit(2) }
        precondition(profile.name == "Test {player}" && profile.id == "76561198000000004")
        precondition(SteamProfile.recent(in: vdf.replacingOccurrences(of: "MostRecent", with: "Other")) == nil)
        let selected = #"<div class="browseOption selected myfavorites">"#
        func page(_ ids: [String], _ counts: String) -> Data {
            let cards = ids.map { #"<a class="ugc" data-appid="431960" data-publishedfileid="\#($0)"></a>"# }.joined()
            let unrelated = #"<a class="ugc" data-appid="480" data-publishedfileid="909"></a>"#
            return Data((selected + #"<div class="workshopBrowsePagingInfo">Showing "# + counts + #" entries</div><div class="workshopBrowseItems">"# + cards + unrelated + "</div>").utf8)
        }
        let blank = try FavoriteService.parse(Data((selected + #"<div id="no_items"></div>"#).utf8))
        precondition(blank.ids.isEmpty && !blank.more)
        let published = String(decoding: page(["123"], "1-1 of 1"), as: UTF8.self).replacingOccurrences(of: "myfavorites", with: "myfiles")
        for bad in ["<html>private</html>", published, selected, "login"] {
            precondition((try? FavoriteService.parse(Data(bad.utf8))) == nil)
        }
        var requests = 0
        let ids = try await FavoriteService.publicIDs(profile) { req in
            requests += 1
            precondition(req.url == profile.favoritesURL(page: requests))
            return requests == 1 ? page(["32","21","32"], "1-2 of 4") : page(["21","12"], "3-4 of 4")
        }
        precondition(ids == ["32","21","12"] && requests == 2)
        do {
            _ = try await FavoriteService.publicIDs(profile) { _ in page(["42"],"1-1 of 5") }
            fatalError("Repeated pages must not loop")
        } catch FavoriteService.Failure.unexpected {}
        func item(_ id: String, app: Int = 431960, status: Int = 1) -> [String: Any] {
            ["publishedfileid":id, "title":"Test " + id, "consumer_app_id":app,
             "tags":[["tag":"Video"],["tag":"Nature"]], "result":status]
        }
        let resolved = try await FavoriteService.details(ids + ["32", "1&secret=abc"]) { req in
            precondition(req.httpMethod == "POST")
            let payload = String(decoding: req.httpBody!, as: UTF8.self)
            precondition(payload.hasPrefix("itemcount=3&") && !payload.contains("secret"))
            let rows = [item("12"), item("21", app:480), item("32"), item("33"), item("21",status:9)]
            return try JSONSerialization.data(withJSONObject: ["response":["publishedfiledetails":rows]])
        }
        precondition(resolved.map(\.id) == ["32","12"])
        precondition(WorkshopFilters(tags:["Nature"]).matches(resolved[0]))
        var batches = 0
        let large = try await FavoriteService.details((1...105).map { String($0) }) { request in
            let count = batches < 2 ? 50 : 5
            precondition(String(decoding: request.httpBody!, as: UTF8.self).hasPrefix("itemcount=\(count)&"))
            let start = 1 + batches * 50
            batches += 1
            let rows = (start..<(start+count)).map { item(String($0)) }
            return try JSONSerialization.data(withJSONObject: ["response":["publishedfiledetails":rows]])
        }
        precondition(batches == 3 && large.count == 105)
        print("Favorites tests passed. Recent account, visibility, empty state, pagination, duplicates, batching, order and app filtering.")
        let feed = SteamFavorites()
        precondition(feed.needsRefresh)
        feed.query = "Clouds"
        feed.kind = .scene
        feed.refresh(personal: { [] })
        precondition(feed.loading && !feed.needsRefresh)
        while feed.loading { try await Task.sleep(for: .milliseconds(10)) }
        precondition(feed.signedInList && feed.items.isEmpty && feed.error == nil)
        precondition(!feed.needsRefresh && feed.query == "Clouds" && feed.kind == .scene)
        feed.cancel()
        precondition(feed.needsRefresh && feed.query.isEmpty && feed.kind == nil)
        precondition(!feed.signedInList && feed.profile == nil && !feed.loading)
        if CommandLine.arguments.contains("--profile") {
            guard let local = SteamProfile.local() else { print("No active Steam profile"); exit(3) }
            let keys = try await FavoriteService.publicIDs(local)
            feed.refresh()
            while feed.loading { try await Task.sleep(for: .milliseconds(30)) }
            let live = feed.items
            precondition(feed.error == nil && feed.profile == local && !feed.signedInList)
            precondition(live.allSatisfy { keys.contains($0.id) })
            if let first = live.first, let tag = first.tags.first {
                let filtered = feed.filtered(first.id, kind: first.kind, filters: .init(tags: [tag]))
                precondition(filtered.contains(first))
                precondition(feed.filtered(first.title, kind: nil, filters: .init()).contains(first))
            }
            feed.cancel()
            precondition(feed.items.isEmpty && feed.profile == nil && feed.error == nil)
            print("Steam profile query passed. Favorites returned:", keys.count, "verified:", live.count, "with tags:", live.filter { !$0.tags.isEmpty }.count)
        }
    }
}
