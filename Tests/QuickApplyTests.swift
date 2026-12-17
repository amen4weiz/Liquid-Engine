import AppKit

extension AppTests {
    @MainActor static func quickApply() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["CFFIXED_USER_HOME"], env["HOME"] == home,
              WorkshopDownload.library.path.hasPrefix(home + "/"),
              Bundle.main.bundleIdentifier?.hasPrefix("local.liquidengine.qa.") == true,
              Bundle.main.url(forAuxiliaryExecutable: "DepotDownloader") == nil,
              let sample = Bundle.main.url(forResource: "aurora", withExtension: "mp4") else {
            preconditionFailure("Use the disposable integration bundle without a Steam helper")
        }
        // DesktopEngine prepares the actual media, but this target matches no
        // NSScreen. No desktop surfaces or AppKit windows should be created.
        let target = UInt32.max
        precondition(!NSScreen.screens.contains {
            ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == target
        })
        let prefs = UserDefaults.standard
        let saved = ["current", "paused", "rotate", "pauseOnBattery"].map { ($0, prefs.object(forKey: $0)) }
        defer { for (key, value) in saved { prefs.set(value, forKey: key) } }
        let fm = FileManager.default
        try fm.createDirectory(at: WorkshopDownload.library, withIntermediateDirectories: true)
        var folders = [URL]()
        defer { for folder in folders { try? fm.removeItem(at: folder) } }
        func cached() throws -> WorkshopItem {
            let id = String(UInt64.random(in: 5_000_000_000...9_999_999_999))
            let folder = WorkshopDownload.library.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            folders.append(folder)
            try Data(#"{"type":"video","file":"loop.mp4"}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
            try fm.copyItem(at: sample, to: folder.appendingPathComponent("loop.mp4"))
            return WorkshopItem(id: id, title: "Test", kind: .video, preview: nil, bytes: 42, resolution: nil)
        }
        let first = try cached(), second = try cached()
        let model = LibraryModel()
        model.display = target
        model.power.pauseOnBattery = false
        model.download.credential = { SteamCredential(username: "fixture-user", token: "synthetic-only") }
        defer { model.stop() }
        func settle() async throws {
            for _ in 0..<300 {
                if !model.importing && !model.updating && model.download.isEmpty {
                    precondition(model.error == nil, model.error ?? "")
                    return
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            preconditionFailure("Quick installation timed out")
        }
        model.apply(model.items[0])
        try await settle()
        model.tab = .workshop
        model.remote = [first, second]
        model.workshopQuery = "ocean"
        model.librarySection = .subscriptions
        model.libraryQuery = "sky"
        model.libraryKind = .scene
        let feed = model.feedID
        model.download.enqueue(first)
        model.download.enqueue(second)
        model.tab = .settings
        model.togglePause()
        model.reload()
        try await settle()
        precondition(model.current?.workshopID == second.id && model.manualPause && prefs.bool(forKey: "paused"))
        precondition(model.tab == .settings && model.remote == [first, second] && model.feedID == feed)
        let local = model.current!
        model.tab = .workshop
        model.openWorkshopItem(first)
        precondition(model.updating && !model.account.presenting)
        try await settle()
        precondition(model.current?.workshopID == first.id && !model.manualPause && model.tab == .workshop)
        precondition(model.librarySection == .subscriptions && model.libraryKind == .scene)
        precondition(model.libraryQuery == "sky" && model.workshopQuery == "ocean" && model.feedID == feed)
        let focused = model.current!
        model.download.enqueue(first)
        model.apply(local)
        try await settle()
        precondition(model.current == local)
        model.download.enqueue(first)
        model.suspendUI()
        try await settle()
        precondition(model.current == focused)
        model.download.enqueue(second)
        model.download.cancel(second.id)
        try await settle()
        precondition(model.current == focused)
        model.download.enqueue(second)
        model.stop()
        try await settle()
        precondition(model.current == nil && prefs.string(forKey: "current") == nil)
        model.reload(focus: [focused.url])
        model.download.enqueue(second)
        try await settle()
        precondition(model.tab == .library && model.librarySection == .downloaded)
        precondition(model.libraryQuery.isEmpty && model.libraryKind == nil)
        precondition(model.selectedID == focused.id && model.current == local)
        print("Quick installation passed. Background import, pause, search, manual choice, cancellation, Stop and Finder focus.")
    }
}
