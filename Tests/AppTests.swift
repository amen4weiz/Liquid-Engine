import AppKit
import SwiftUI

@main @MainActor
struct AppTests {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) } catch { print(error); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws {
        precondition(IconStyle.useDark("system", style: "RegularDark", systemDark: false))
        precondition(!IconStyle.useDark("system", style: nil, systemDark: true))
        precondition(IconStyle.useDark("system", style: "RegularAutomatic", systemDark: true))
        precondition(!IconStyle.useDark("light", style: "RegularDark", systemDark: true))
        guard let domain = Bundle.main.bundleIdentifier, domain.hasPrefix("local.liquidengine.qa.") else {
            print("Use the temporary integration bundle from test.sh --app")
            exit(2)
        }
        let defaults = UserDefaults.standard
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        if let index = CommandLine.arguments.firstIndex(of: "--locale-check") {
            try await checkLocalization(CommandLine.arguments[index + 1])
            return
        }
        final class MemoryKeychain { var stored: SteamCredential? }
        let state = MemoryKeychain()
        let store = SteamVault(read: { state.stored }, save: { state.stored = $0 }, remove: { state.stored = nil })
        let firstLaunch = SteamAccount(vault: store)
        await firstLaunch.restore()
        precondition(!firstLaunch.connected)
        await firstLaunch.accept(.init(username: "fixture", token: "temporary"))
        let secondLaunch = SteamAccount(vault: store)
        await secondLaunch.restore()
        precondition(secondLaunch.credential?.token == "temporary" && secondLaunch.remembered)
        await secondLaunch.signOut()
        let thirdLaunch = SteamAccount(vault: store)
        await thirdLaunch.restore()
        precondition(!thirdLaunch.connected && !thirdLaunch.remembered)
        print("Session restoration and sign-out passed with isolated test vault.")
        let library = LibraryModel()
        for fps in GraphicsSettings.rates {
            defaults.set(fps, forKey: "renderFPS")
            precondition(GraphicsSettings.rate(automatic: 24).maximum == Float(fps == 0 ? 24 : fps))
        }
        defaults.removeObject(forKey: "renderFPS")
        for filter in ["linear", "trilinear", "nearest"] {
            defaults.set(filter, forKey: "renderFilter")
            let layer = CALayer()
            GraphicsSettings.smooth(layer)
            precondition(layer.minificationFilter.rawValue == filter)
        }
        defaults.removeObject(forKey: "renderFilter")
        let items = library.items
        guard items.count == 4 else { print("Copy built-in wallpapers into test bundle"); exit(2) }
        let first = items[0], second = items[1]
        library.togglePlaylistItem(first)
        library.togglePlaylistItem(second)
        precondition(library.playlist.upcoming(items, after: first.id) == second)
        precondition(library.playlist.upcoming(items, after: second.id) == first)
        precondition(library.playlist.upcoming(items, after: first.id, reverse:true) == second)
        library.playlist.shuffle = true
        precondition(library.playlist.upcoming(items, after: first.id) == second)
        precondition(SnowEmitter.crystals.count == 4 && SnowEmitter.crystals.allSatisfy { $0.width <= 128 })
        let effects = WallpaperEffects(brightness: 0.1, speed: 0.75, parallax: 0.5, ambience: .snow, intensity: 1,
                                       weather: WeatherSettings(wind: -0.22, custom: .init(style: .blizzard, depth: 0.85, swirl: 1.15)),
                                       overlay: WallpaperOverlay(cursor: .ripples, cursorSize: 1.12, cursorDuration: 0.65))
        library.save(effects, for: first)
        library.icons.choice = "light"
        precondition(library.icons.image != nil)
        let restored = LibraryModel()
        precondition(restored.playlist.ids == [first.id, second.id] && restored.playlist.shuffle)
        precondition(restored.presets[first.id] == effects && restored.presets[second.id] == nil)
        precondition(defaults.object(forKey: "hearts") == nil)
        precondition(restored.steam.items.isEmpty && restored.steam.kind == nil)
        precondition(restored.kind == .video && !restored.catalog.isEmpty)
        restored.steam.filters.tags.insert("Nature")
        precondition(restored.filters.tags.isEmpty)
        precondition(Tab.allCases.count == 5 && LibrarySection.allCases.count == 3)
        precondition(restored.librarySection == .downloaded && restored.libraryFeed == nil)
        restored.librarySection = .favorites
        precondition(restored.libraryFeed === restored.steam)
        restored.steam.query = "Star"
        restored.librarySection = .subscriptions
        precondition(restored.libraryFeed === restored.subscriptions)
        precondition(restored.subscriptions.query.isEmpty && restored.subscriptions.filters.tags.isEmpty)
        restored.subscriptions.kind = .scene
        restored.librarySection = .downloaded
        restored.libraryKind = .image
        precondition(restored.filtered.isEmpty && restored.steam.query == "Star" && restored.subscriptions.kind == .scene)
        restored.libraryKind = nil
        restored.steam.resetFilters()
        restored.subscriptions.resetFilters()
        precondition(restored.filtered.count == 4 && restored.steam.query.isEmpty && restored.steam.filters.tags.isEmpty)
        print("Unified library and independent section filters passed.")
        restored.icons.choice = "dark"
        precondition(restored.icons.image != nil)
        library.manualPause = true
        library.playlist.enabled = true
        library.scheduleNext()
        library.stop()
        precondition(!library.playlist.enabled)
        print("App settings, per-wallpaper effects, playlist, Steam-only favorites, independent filters, light and dark icons passed")
        let preview = MoviePlayback()
        for _ in 0..<2 {
            await preview.open(first.url)
            precondition(preview.player != nil && preview.playing && preview.duration > 0 && preview.problem == nil)
            preview.toggle()
            precondition(!preview.playing)
            preview.scrub(true)
            preview.position = preview.duration / 2
            preview.scrub(false)
            preview.toggle()
            precondition(preview.playing)
            preview.stop()
            precondition(preview.player == nil && !preview.playing)
        }
        await preview.open(Bundle.main.bundleURL.appendingPathComponent("missing.mp4"))
        precondition(preview.player == nil && preview.problem != nil)
        print("Video preview play, pause, scrub, reopening, missing file and graphics settings passed.")
        let catalog = LibraryModel()
        var attempts = [Int]()
        var failOnce = true
        catalog.getPage = { query, _, page, _ in
            attempts.append(page)
            if query == "cancel" { try? await Task.sleep(for: .milliseconds(95)) }
            if page == 2 && failOnce {
                failOnce = false
                throw URLError(.timedOut)
            }
            let start = 1 + (page - 1) * 29
            let rows = (start..<(start + 30)).map {
                WorkshopItem(id: String($0), title: query, kind: .video, preview: nil, bytes: 42, resolution: nil)
            }
            return Workshop.Page(items: rows, hasMore: page < 3)
        }
        func settle() async throws {
            for _ in 0..<100 {
                if !catalog.fetching { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            preconditionFailure("Feed timed out")
        }
        catalog.workshopQuery = "ocean"
        catalog.fetch()
        try await settle()
        precondition(catalog.remote.count == 30 && catalog.hasMore)
        catalog.prefetch(after: "1")
        precondition(!catalog.fetching)
        catalog.prefetch(after: "24")
        catalog.fetchMore()
        try await settle()
        precondition(catalog.remote.count == 30 && catalog.workshopError != nil && catalog.page == 1)
        catalog.fetchMore(retry: true)
        try await settle()
        precondition(catalog.remote.count == 59 && catalog.workshopError == nil && catalog.page == 2)
        catalog.fetchMore()
        try await settle()
        catalog.fetchMore()
        precondition(!catalog.hasMore && catalog.remote.count == 88 && Set(catalog.remote.map(\.id)).count == 88)
        precondition(attempts == [1, 2, 2, 3])
        catalog.workshopQuery = "cancel"
        catalog.fetch()
        await Task.yield()
        catalog.workshopQuery = "fresh"
        catalog.fetch()
        try await settle()
        precondition(catalog.remote.count == 30 && catalog.remote.allSatisfy { $0.title == "fresh" })
        print("Endless feed: prefetch, no concurrent fetch, retry, deduplication, final page, reset and cancellation passed.")
        let pinFolder = LibraryModel.pinFolder
        precondition(pinFolder == PinImage.folder)
        let fake = Bundle.main.url(forResource: "aurora", withExtension: "jpg")!
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!
        precondition(pinFolder.path.hasPrefix(home + "/"))
        let local = try PinImage.save(fake, in: pinFolder)
        let pins = LibraryModel()
        pins.tab = .pinterest
        pins.importPin(local)
        precondition(pins.editing?.url.path == local.path && pins.editing?.source == "Pinterest")
        pins.editing = nil
        pins.tab = .workshop
        pins.importPin(local)
        precondition(pins.items.count == 5 && pins.tab == .workshop && pins.editing == nil)
        print("Pin import opens the editor, merges duplicates and respects tab changes.")
        let photo = LibraryScanner.scan(roots: [fake])[0]
        let example = PhotoFraming(rotation: 14, zoom: 1.3, offsetX: 0.1, offsetY: 0, upscale: true)
        let overlay = WallpaperOverlay(clock: .classic, seconds: true, x: 0.6, y: 0.4, cursor: .glow)
        let atmosphere = WeatherSettings(wind: -0.22, tempo: 0.85, size: 1.15)
        restored.save(WallpaperEffects(ambience: .snow, weather: atmosphere, framing: example, overlay: overlay), for: photo)
        restored.shadeNotch = true
        let saved = LibraryModel()
        precondition(saved.shadeNotch && saved.presets[photo.id]?.framing == example)
        precondition(saved.presets[photo.id]?.overlay == overlay && saved.presets[photo.id]?.weather == atmosphere)
        let geo = DesktopGeometry.read(NSScreen.main)
        precondition(geo.size.width > 0 && geo.size.height > 0)
        print("Saved photo frame and notch preference. Widget zones detected:", geo.widgets.count)
        // Open a helper draft in an isolated profile, undo the replacement and
        // reload the saved native document with the original photo framing.
        guard let privateHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              StudioInbox.folder.path.hasPrefix(privateHome + "/") else { exit(6) }
        let proposal = Data(StudioRecipe.example.utf8)
        let draftID = try StudioInbox.submit(proposal)
        let drafts = try StudioInbox.entries()
        let candidate = try StudioRecipe.decode(StudioInbox.read(StudioInbox.path(draftID)))
        precondition(drafts.contains { $0.id == draftID && $0.name == candidate.name })
        let document = StudioDocument(saved.presets[photo.id]!)
        let previous = document.draft
        document.apply(candidate.style)
        precondition(document.dirty && document.draft.framing == example && document.layers == candidate.style.stack)
        document.undo()
        precondition(!document.dirty && document.draft == previous)
        document.redo()
        saved.save(document.draft, for: photo)
        precondition(LibraryModel().presets[photo.id] == document.draft)
        print("Studio inbox, import, crop preservation, undo, redo and persistence passed.")
        try await quickApply()
        try await pinRotation()
        try await pinMenu()
        try await libraryRemoval()
        try advancedGraphics()
        try effectBudgets()
        try await workshopDetail()
        guard CommandLine.arguments.contains("--render") else { return }
        let host = NSHostingView(rootView: LibraryView(model: restored).ignoresSafeArea())
        host.sizingOptions = []
        let frame = NSRect(x: -5200, y: -5200, width: 1090, height: 685)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        for tab in [Tab.library, .playlist, .settings] {
            restored.tab = tab
            try await snapshot(host, name: tab == .library ? "library" : tab == .playlist ? "playlist" : "settings")
        }
        restored.tab = .library
        restored.librarySection = .subscriptions
        window.setContentSize(NSSize(width: 900, height: 600))
        try await snapshot(host, name: "subscriptions")
        restored.librarySection = .downloaded
        try await snapshot(host, name: "compact-library")
        restored.editing = first
        try await snapshot(host, name: "editor")
        window.setContentSize(NSSize(width: 1090, height: 685))
        restored.editing = photo
        try await snapshot(host, name: "photo")
        restored.editing = nil
        restored.current = first
        restored.download.enqueue(WorkshopItem(id: "123", title: "Test", kind: .video, preview: nil, bytes: 42, resolution: nil))
        window.setContentSize(NSSize(width: 900, height: 600))
        try await snapshot(host, name: "queue")
        let movie = NSHostingView(rootView: VideoPreview(item: first))
        window.setContentSize(NSSize(width: 760, height: 535))
        movie.sizingOptions = []
        window.contentView = movie
        try await snapshot(movie, name: "video")
        let advanced = NSHostingView(rootView: AdvancedGraphicsView(settings: .economical, baseRate: 0) { _ in }.background(canvas))
        let size = advanced.fittingSize
        precondition(size.width <= 560 && size.height <= 550)
        window.setContentSize(size)
        window.contentView = advanced
        try await snapshot(advanced, name: "advanced-graphics")
        restored.suspendUI()
        precondition(!restored.download.isEmpty)
        restored.download.cancel()
    }
    static func snapshot(_ view: NSView, name: String) async throws {
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(420))
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(4) }
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = rep.representation(using: .png, properties: [:])!
        try data.write(to: URL(fileURLWithPath:".build/\(name).png"))
        print(name, view.bounds.size)
    }
}
