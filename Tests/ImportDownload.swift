import Foundation

// Isolated test bundle with FixtureWriter.sh in place of the network helper.
// Never reads Steam, Keychain or the actual library.
@main
struct ImportDownload {
    @MainActor static func main() async throws {
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!
        precondition(WorkshopDownload.base.path.hasPrefix(home + "/"))
        let download = WorkshopDownload()
        let fixture = SteamCredential(username: "fixture-user", token: "synthetic-only")
        var inserted: Wallpaper?
        var expired = 0
        download.onImport = { dir in inserted = LibraryScanner.scan(roots: [dir]).first }
        download.onExpired = { [weak download] in
            precondition(download?.item == nil && download?.failed == false)
            expired += 1
        }
        func exercise(_ id: String, credential: SteamCredential? = nil) async throws {
            let item = WorkshopItem(id: id, title: "Test", kind: .video, preview: nil, bytes: 10, resolution: nil)
            download.start(item, credential: credential ?? fixture)
            for _ in 1...100 {
                if download.item == nil || download.failed { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            precondition(download.item == nil || download.failed, "Fixture timed out")
            precondition(!download.status.contains(fixture.username) && !download.status.contains(fixture.token))
        }

        try await exercise("12345")
        precondition(!download.failed, download.status)
        precondition(download.item == nil && inserted?.workshopID == "12345" && inserted?.kind == .video)
        precondition(inserted?.title == "Аврора" && inserted?.issue == nil)
        precondition(inserted?.url.lastPathComponent == "loop.mp4")
        precondition(abs((download.fraction ?? 0) - 0.5251) < 0.00001)

        try await exercise("9999")
        precondition(download.failed && download.status.contains("неполон"))
        try await exercise("9002")
        precondition(download.failed && download.item?.id == "9002" && download.status.contains("отклонил"))
        try await exercise("9003")
        precondition(download.failed && download.item?.id == "9003" && download.status.contains("подключение"))
        precondition(expired == 0)
        try await exercise("9001")
        precondition(expired == 1)
        let large = SteamCredential(username: fixture.username, token: String(repeating: "x", count: 262_144))
        try await exercise("9004", credential: large)
        precondition(expired == 2 && inserted?.workshopID == "12345")
        try await exercise("12346")
        precondition(!download.failed && inserted?.workshopID == "12346" && expired == 2)
        try await Task.sleep(for: .milliseconds(200))
        let files = try FileManager.default.contentsOfDirectory(atPath: WorkshopDownload.base.path)
        let imported = try FileManager.default.contentsOfDirectory(atPath: WorkshopDownload.library.path)
        precondition(files == ["431960"] && imported.sorted() == ["12345", "12346"])
        print("Offline download tests passed. Private input, progress, expiration, refusal, retry, broken pipe, import and cleanup.")

        // Move only these fixture results aside to exercise real async launches again.
        try FileManager.default.moveItem(at: WorkshopDownload.library,
            to: URL(fileURLWithPath: home).appendingPathComponent("fixture-" + UUID().uuidString))
        let queue = DownloadQueue()
        var imports = [String]()
        var starts = [String]()
        var available = true
        queue.credential = { [weak queue] in
            guard available else { return nil }
            starts.append(queue!.item!.id)
            return fixture
        }
        queue.onImport = { imports.append($0.lastPathComponent) }
        queue.onExpired = { available = false }
        func entry(_ id: String) -> WorkshopItem {
            WorkshopItem(id: id, title: "Test", kind: .video, preview: nil, bytes: 10, resolution: nil)
        }
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<200 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            preconditionFailure("Queue did not settle")
        }

        for id in ["12345", "12345", "9002", "12346", "9003"] { queue.enqueue(entry(id)) }
        precondition(queue.entries.count == 4 && starts == ["12345"])
        queue.cancel("9003")
        queue.cancel("12345")
        try await wait { queue.item == nil && queue.activeID == nil }
        precondition(starts == ["12345", "9002", "12346"] && imports == ["12346"])
        precondition(queue.takeInstallation() == nil, "Cancelling the latest choice must not promote an older job")
        precondition(queue.failures.count == 1 && queue.failures[0].id == "9002")
        queue.enqueue(queue.failures[0].item)
        precondition(queue.failures.isEmpty && queue.activeID == "9002")
        try await wait { queue.failures.count == 1 }
        queue.cancel("9002")
        precondition(queue.isEmpty)

        queue.enqueue(entry("9001"))
        queue.enqueue(entry("12345"))
        try await wait { queue.needsLogin }
        precondition(queue.entries.map(\.id) == ["9001", "12345"] && !available)
        queue.cancel("9001")
        queue.resume()
        precondition(queue.needsLogin && queue.activeID == nil)
        available = true
        queue.resume()
        try await wait { queue.isEmpty }
        precondition(imports == ["12346", "12345"])
        precondition(queue.takeInstallation()?.lastPathComponent == "12345")
        precondition(queue.takeInstallation() == nil, "A second library scan must not reinstall a project")
        queue.enqueue(entry("9003"))
        queue.enqueue(entry("9002"))
        queue.cancel()
        try await wait { queue.activeID == nil }
        precondition(queue.isEmpty && starts.last == "9003")
        try await Task.sleep(for: .milliseconds(200))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: WorkshopDownload.base.path)
        precondition(remaining == ["431960"])
        print("Background queue passed. FIFO, deduplication, cancellation, retry, session expiry, resume and cleanup.")

        // A cache hit calls onImport synchronously, before enqueue returns.
        // Taking the selection happens later, after the library scan commits.
        var choices = 0
        queue.onSelection = { choices += 1 }
        queue.enqueue(entry("12345"))
        queue.enqueue(entry("12346"))
        precondition(choices == 2 && queue.takeInstallation()?.lastPathComponent == "12346")
        queue.enqueue(entry("12345"))
        queue.clearInstallation()
        precondition(queue.takeInstallation() == nil)
        queue.enqueue(entry("12346"))
        queue.cancel()
        precondition(queue.takeInstallation() == nil)

        try FileManager.default.moveItem(at: WorkshopDownload.library,
            to: URL(fileURLWithPath: home).appendingPathComponent("fixture-" + UUID().uuidString))
        var decisions = [String]()
        queue.onImport = { [weak queue] _ in
            if let folder = queue?.takeInstallation() { decisions.append(folder.lastPathComponent) }
        }
        queue.enqueue(entry("12345"))
        queue.enqueue(entry("12346"))
        try await wait { queue.isEmpty }
        precondition(decisions == ["12346"], "Only the last selection may change the desktop")
        try FileManager.default.moveItem(at: WorkshopDownload.library,
            to: URL(fileURLWithPath: home).appendingPathComponent("fixture-" + UUID().uuidString))
        queue.enqueue(entry("12345"))
        queue.clearInstallation() // User picked a local wallpaper or pressed Stop.
        try await wait { queue.isEmpty }
        precondition(decisions == ["12346"])
        queue.enqueue(entry("9003"))
        try await wait { queue.failures.count == 1 }
        precondition(decisions == ["12346"] && queue.takeInstallation() == nil)
        // Simulate the missing content becoming available before retry.
        try FileManager.default.copyItem(at: WorkshopDownload.library.appendingPathComponent("12345"),
                                         to: WorkshopDownload.library.appendingPathComponent("9003"))
        queue.enqueue(queue.failures[0].item)
        try await wait { queue.isEmpty }
        precondition(decisions == ["12346", "9003"])
        print("Quick installation passed. Latest selection, cache, cancellation, manual override and retry.")
    }
}
