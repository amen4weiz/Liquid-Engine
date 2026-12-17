import AppKit
import Observation

enum Tab: String, CaseIterable {
    case library = "Библиотека", workshop = "Мастерская", pinterest = "Pinterest", playlist = "Плейлист", settings = "Настройки"
    var symbol: String {
        switch self {
        case .library: "square.grid.2x2.fill"
        case .workshop: "globe"
        case .pinterest: "pin.fill"
        case .playlist: "list.bullet.rectangle"
        case .settings: "gearshape.fill"
        }
    }
}

enum LibrarySection: String, CaseIterable {
    case downloaded = "Скачанные"
    case subscriptions = "Подписки"
    case favorites = "Избранное"

    var symbol: String {
        switch self {
        case .downloaded: "arrow.down.circle"
        case .subscriptions: "rectangle.stack"
        case .favorites: "star"
        }
    }

    var placeholder: String {
        switch self {
        case .downloaded: L("Поиск по обоям")
        case .subscriptions: L("Поиск в подписках")
        case .favorites: L("Поиск в избранном")
        }
    }
}

extension WallpaperKind {
    var name: String {
        switch self {
        case .video: L("Видео")
        case .web: L("Веб-обои")
        case .image: L("Изображение")
        case .scene: L("Сцена")
        case .application: L("Только Windows")
        case .unknown: L("Неизвестный формат")
        }
    }
    var details: String {
        switch self {
        case .video: L("Ролик повторяется по кругу без звука.")
        case .image: L("Неподвижный фон. В редакторе можно добавить часы, движение и эффекты.")
        case .scene: L("Слои могут двигаться, реагировать на курсор и показывать время. Часть эффектов Wallpaper Engine на Mac недоступна.")
        case .web: L("Анимация на основе веб-страницы. Доступны только локальные файлы.")
        case .application: L("Для запуска этих обоев требуется Windows.")
        case .unknown: L("Формат обоев не удалось определить.")
        }
    }
    static let helpText = L("Форматы обоев. Описание")
    var symbol: String {
        switch self {
        case .video: "play.fill"
        case .web: "globe"
        case .image: "photo"
        case .scene: "square.3.layers.3d"
        default: "exclamationmark.triangle"
        }
    }
}

extension Wallpaper {
    static func builtins() -> [Wallpaper] {
        [("aurora", L("Северное сияние")), ("dusk", L("Тихий закат")), ("tide", L("Прилив")), ("orbit", L("Орбита"))].compactMap { key, title in
            guard let url = Bundle.main.url(forResource: key, withExtension: "mp4") else { return nil }
            return Wallpaper(id: "liquidengine:" + key, title: title, kind: .video, url: url,
                             preview: Bundle.main.url(forResource: key, withExtension: "jpg"), workshopID: nil, issue: nil)
        }
    }
    var isBuiltin: Bool { id.hasPrefix("liquidengine:") }
    var source: String {
        if isBuiltin { return "Liquid Engine" }
        if url.deletingLastPathComponent().path == LibraryModel.pinFolder.path { return "Pinterest" }
        return workshopID == nil ? L("На Mac") : "Steam Workshop"
    }
}

@Observable @MainActor
final class LibraryModel {
    private let prefs = UserDefaults.standard
    let desktop = DesktopEngine()
    let power: PowerMonitor
    let playlist = Playlist()
    let pinRotation = PinRotation()
    let icons = IconStyle()
    let download = DownloadQueue()
    nonisolated static let pinFolder = PinImage.folder
    let pinterest = PinterestBrowser()
    let pinMenu = PinMenu()
    var pinFullSize = UserDefaults.standard.object(forKey: "pinFullSize") as? Bool ?? true {
        didSet {
            prefs.set(pinFullSize, forKey: "pinFullSize")
            if let current, canFitPin(current) { desktop.setPhotoFit(pinFullSize) }
        }
    }

    func isPinterestPhoto(_ item: Wallpaper) -> Bool {
        guard item.kind == .image, item.url.isFileURL else { return false }
        let folder = item.url.deletingLastPathComponent().standardizedFileURL.path
        return folder == Self.pinFolder.path || folder == pinRotation.history.folder.path
    }

    // An explicit crop or photo parallax in the editor takes priority.
    func canFitPin(_ item: Wallpaper) -> Bool {
        guard isPinterestPhoto(item) else { return false }
        let style = presets[item.id]
        return style?.framing == nil && (style?.parallax ?? 0) == 0
    }

    var editing: Wallpaper?
    @ObservationIgnored weak var activeDocument: StudioDocument?
    var shadeNotch = UserDefaults.standard.bool(forKey: "shadeNotch") {
        didSet {
            prefs.set(shadeNotch, forKey: "shadeNotch")
            desktop.setNotchShading(shadeNotch)
        }
    }
    var tab = Tab.library {
        didSet { if oldValue != tab { dismissWorkshopDetail() } }
    }
    var workshopDetail: WorkshopItem?

    @discardableResult
    func dismissWorkshopDetail() -> Bool {
        guard workshopDetail != nil else { return false }
        workshopDetail = nil
        return true
    }
    var librarySection = LibrarySection.downloaded
    var libraryQuery = ""
    var libraryKind: WallpaperKind?
    var libraryFeed: SteamFavorites? {
        switch librarySection {
        case .downloaded: nil
        case .subscriptions: subscriptions
        case .favorites: steam
        }
    }
    var workshopQuery = ""
    var kind: WallpaperKind? = .video
    var filters = WorkshopFilters()
    var catalog = Workshop.defaultCatalog
    let steam = SteamFavorites()
    let subscriptions = SteamFavorites()
    let account = SteamAccount()
    @ObservationIgnored private var pendingDownload: WorkshopItem?
    @ObservationIgnored private var categoryDate: Date?
    var remote: [WorkshopItem] = []
    var workshopError: String?
    private(set) var page = 0
    private(set) var hasMore = false
    private(set) var feedID = UUID()
    @ObservationIgnored private var remoteIDs: Set<String> = []
    @ObservationIgnored var getPage: (String, WallpaperKind?, Int, WorkshopFilters) async throws -> Workshop.Page = Workshop.searchPage
    var searched = ""
    var fetching = false
    var importing = false
    // Steam cards and clicks resolve the same local copy in constant time.
    // Prefer a playable import when several sources contain the same project.
    private(set) var installed: [String: Wallpaper] = [:]
    var items = Wallpaper.builtins() {
        didSet {
            var index = [String: Wallpaper]()
            for item in items {
                guard let id = item.workshopID else { continue }
                if index[id] == nil || (index[id]?.issue != nil && item.issue == nil) { index[id] = item }
            }
            installed = index
        }
    }
    var roots = UserDefaults.standard.stringArray(forKey: "imports") ?? []
    private(set) var hiddenFiles = Set(UserDefaults.standard.stringArray(forKey: "hiddenFiles") ?? []) {
        didSet { prefs.set(hiddenFiles.sorted(), forKey: "hiddenFiles") }
    }
    private(set) var removing = false
    var selectedID: String?
    var current: Wallpaper?
    var currentKind: WallpaperKind?
    var updating = false
    var renderingNote: String?
    var presets: [String: WallpaperEffects] = UserDefaults.standard.data(forKey: "wallpaperEffects")
        .flatMap { try? JSONDecoder().decode([String: WallpaperEffects].self, from: $0) } ?? [:]

    func save(_ value: WallpaperEffects, for item: Wallpaper) {
        if value == WallpaperEffects() { presets[item.id] = nil }
        else { presets[item.id] = value.normalized }
        if let data = try? JSONEncoder().encode(presets) { prefs.set(data, forKey: "wallpaperEffects") }
        if current?.id == item.id {
            desktop.setEffects(value)
            if isPinterestPhoto(item) { desktop.setPhotoFit(pinFullSize && canFitPin(item)) }
        }
    }

    var animates: Bool {
        guard let current else { return false }
        let style = presets[current.id] ?? WallpaperEffects()
        return currentKind != .image || style.desktopStyle.hasMotion
    }
    @ObservationIgnored private var pauseRevision = 0
    @ObservationIgnored private var downloadPauseRevision = 0
    var manualPause = false
    var onHomeSpace = true
    var error: String?
    var display: UInt32 = UInt32(truncatingIfNeeded: UserDefaults.standard.integer(forKey: "display"))
    var screens = NSScreen.screens
    @ObservationIgnored private var remoteJob: Task<Void, Never>?
    @ObservationIgnored private var scanJob: Task<Void, Never>?
    @ObservationIgnored private var scanFocus: [URL] = []
    @ObservationIgnored private var applying: Task<Void, Never>?
    @ObservationIgnored private var applyingChoice = false
    @ObservationIgnored private var preparingID: String?
    @ObservationIgnored private var pendingGraphicsRefresh = false
    @ObservationIgnored private var deferredPowerRefresh = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var screenToken: Any?
    @ObservationIgnored private var shouldRestore = true

    var filtered: [Wallpaper] {
        let query = libraryQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let workshopID = query.isEmpty ? nil : Workshop.parseID(query)
        return items.filter {
            (libraryKind == nil || $0.kind == libraryKind) &&
            (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
             (workshopID != nil && $0.workshopID == workshopID))
        }
    }
    var selected: Wallpaper? {
        let list = filtered
        return list.first { $0.id == selectedID } ?? list.first
    }
    var pauseReason: String? {
        if !animates && !pinRotation.enabled { return nil }
        if manualPause { return L("Пауза") }
        if let reason = power.reason { return reason }
        if !pinRotation.enabled && current != nil && !onHomeSpace { return L("Другой рабочий стол") }
        return nil
    }
    var status: String {
        guard current != nil else { return power.onBattery && power.pauseOnBattery ? L("Экономия заряда") : L("Готово к работе") }
        if pinRotation.enabled {
            if let pauseReason { return pauseReason }
            if pinRotation.busy { return L("Загрузка фото…") }
            return pinRotation.notice ?? L("Автосмена · {0} мин", pinRotation.minutes)
        }
        if !animates { return L("Статичные обои") }
        return pauseReason ?? L("Воспроизведение")
    }

    init(power: PowerMonitor? = nil) {
        self.power = power ?? PowerMonitor()
        pinMenu.model = self
        pinterest.quick.onSavedPin = { file, id in PinOrigin.write(id, to: file) }
        pinterest.onSignOut = { [weak self] in
            self?.pinMenu.reset()
            self?.pinRotation.signOut()
        }
        download.credential = { [weak self] in self?.account.credential }
        download.onExpired = { [weak self] in self?.sessionExpired() }
        download.onSelection = { [weak self] in
            guard let self else { return }
            pinRotation.stop()
            downloadPauseRevision = pauseRevision
            cancelPendingChoice()
        }
        download.onImport = { [weak self] _ in
            // A transfer can finish while Finder's explicit import is scanning.
            guard let self else { return }
            reload(focus: scanFocus)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        desktop.setNotchShading(shadeNotch)
        icons.refresh()
        Task { await account.restore() }
        desktop.onHomeSpaceChange = { [weak self] value in
            self?.onHomeSpace = value
            self?.refreshAfterPause()
            self?.scheduleNext()
        }
        desktop.onError = { [weak self] text in self?.error = text; self?.stop() }
        GraphicsSettings.setBattery(power.onBattery)
        power.onChange = { [weak self] in
            guard let self else { return }
            if GraphicsSettings.setBattery(power.onBattery) { deferredPowerRefresh.toggle() }
            syncPause()
        }
        screenToken = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screens = NSScreen.screens }
        }
        reload()
    }

    func reload(focus: [URL] = []) {
        scanJob?.cancel()
        scanFocus = focus
        importing = true
        let paths = roots.map { URL(fileURLWithPath: $0) }
        let previous = Set(items.map(\.id))
        let hidden = hiddenFiles
        scanJob = Task {
            let job = Task.detached(priority: .utility) {
                let steam = LibraryScanner.steamRoots()
                let roots = [WorkshopDownload.library, Self.pinFolder] + steam + paths
                let visible = LibraryScanner.scan(roots: roots).filter { !hidden.contains($0.id) }
                return LibraryScanner.recentFirst(visible, workshopRoots: [WorkshopDownload.library] + steam,
                                                  pinFolder: Self.pinFolder)
            }
            let found = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            guard !Task.isCancelled else { return }
            scanFocus = []
            importing = false
            items = found + Wallpaper.builtins()
            scheduleNext()
            if !focus.isEmpty {
                dismissWorkshopDetail()
                tab = .library
                librarySection = .downloaded
                libraryQuery = ""
                libraryKind = nil
                let chosen = found.first { entry in
                    focus.contains { entry.url.path == $0.path || entry.url.path.hasPrefix($0.path + "/") ||
                        ($0.lastPathComponent.lowercased() == "project.json" &&
                         entry.url.path.hasPrefix($0.deletingLastPathComponent().path + "/")) }
                } ?? found.first { !previous.contains($0.id) }
                if let chosen {
                    selectedID = chosen.id
                    if focus.count == 1, chosen.kind == .image, chosen.url.path == focus.first?.path,
                       editing == nil, chosen.issue == nil { editing = chosen }
                }
                else { error = L("Новых обоев нет. Выберите видео, project.json, папку проекта или библиотеку 431960.") }
            }
            // Consume only after this scan wins. A replacement scan, a newer
            // choice or Stop may have intervened while the worker was running.
            if let folder = download.takeInstallation() {
                let prefix = folder.deletingLastPathComponent().resolvingSymlinksInPath().path + "/" + folder.lastPathComponent + "/"
                if let entry = found.first(where: { $0.url.path.hasPrefix(prefix) }) {
                    if focus.isEmpty { selectedID = entry.id }
                    apply(entry, downloaded: true)
                } else {
                    error = L("Не удалось найти загруженные обои в библиотеке.")
                }
            }
            if shouldRestore {
                shouldRestore = false
                if let id = prefs.string(forKey: "current"),
                   let saved = items.first(where: { $0.id == id }) ?? pinRotation.restored(id) {
                    manualPause = prefs.bool(forKey: "paused")
                    if !pinRotation.history.contains(saved.url) { selectedID = saved.id }
                    apply(saved, restoring: true)
                } else {
                    scheduleNext()
                }
            }
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = L("Добавить")
        panel.message = L("Выберите папку 431960, проект Wallpaper Engine, видео, изображение или HTML.")
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    func importPin(_ url: URL, install: Bool = false) {
        guard url.isFileURL, url.deletingLastPathComponent().standardizedFileURL.path == Self.pinFolder.path,
              let pin = LibraryScanner.scan(roots: [url]).first, pin.kind == .image else {
            error = L("Не удалось добавить изображение из Pinterest.")
            return
        }
        // Keep the feed in place. If a download finishes after the user has left
        // Pinterest, add the pin to the library without interrupting their work.
        if !items.contains(where: { $0.id == pin.id }) { items.insert(pin, at: 0) }
        if install {
            if tab == .pinterest { selectedID = pin.id }
            apply(pin)
        } else if tab == .pinterest && editing == nil {
            selectedID = pin.id
            editing = pin
        }
        if importing { reload() }
    }

    func add(_ urls: [URL]) {
        let local = urls.filter(\.isFileURL)
        guard !local.isEmpty else { return }
        if !hiddenFiles.isEmpty {
            let paths = local.map { url in
                let folder = url.lastPathComponent.lowercased() == "project.json" ? url.deletingLastPathComponent() : url
                return LibraryScanner.canonicalPath(folder) ?? folder.standardizedFileURL.path
            }
            hiddenFiles = hiddenFiles.filter { file in
                !paths.contains { file == $0 || file.hasPrefix($0 + "/") }
            }
        }
        for url in local where !roots.contains(url.path) { roots.append(url.path) }
        prefs.set(roots, forKey: "imports")
        reload(focus: local)
    }

    func forget(_ path: String) {
        roots.removeAll { $0 == path }
        prefs.set(roots, forKey: "imports")
        if let file = current?.url.path, file == path || file.hasPrefix(path + "/") { stop() }
        reload()
    }

    func restoreHiddenFiles() {
        hiddenFiles.removeAll()
        reload(focus: scanFocus)
    }

    func remove(_ removal: LibraryRemoval, trash: @escaping @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) async {
        guard !removing, items.contains(removal.item) else { return }
        removing = true
        defer { removing = false }
        if let target = removal.target {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try removal.moveToTrash(using: trash)
                }.value
            } catch {
                self.error = L("Не удалось переместить обои в Корзину. ") + error.localizedDescription
                return
            }
            if target.hasDirectoryPath { download.cancel(target.lastPathComponent) }
            roots.removeAll { removal.contains($0) }
            prefs.set(roots, forKey: "imports")
        } else {
            // Imported folders can contain many wallpapers. Hide just the
            // selected file, even when Steam discovers it again on its own.
            hiddenFiles.insert(removal.id)
        }
        if let preparingID, removal.contains(preparingID) { cancelPreparation() }
        if let current, removal.contains(current.id) { clearCurrent() }
        if let selectedID, removal.contains(selectedID) { self.selectedID = nil }
        if let editing, removal.contains(editing.id) { self.editing = nil }
        playlist.ids.removeAll { removal.contains($0) }
        if removal.target != nil {
            for item in items where removal.contains(item.id) && (item.kind == .web || item.kind == .scene) {
                WebProperties.save([:], for: item.url)
            }
            presets = presets.filter { !removal.contains($0.key) }
            if let data = try? JSONEncoder().encode(presets) { prefs.set(data, forKey: "wallpaperEffects") }
        }
        items.removeAll { removal.contains($0.id) }
        if playlist.ordered(items).count < 2 { playlist.enabled = false }
        scheduleNext()
        if importing { reload(focus: scanFocus.filter { !removal.contains($0.path) }) }
    }

    func refreshGraphics() {
        // Never interrupt a user's pending wallpaper selection. Apply any
        // changes made while it was decoding once it has finished.
        pendingGraphicsRefresh = updating
        if !updating, let current { apply(current, restoring: true) }
    }

    // If switching to battery also pauses playback, leave the frozen frame
    // intact. Returning to AC before resuming cancels the pending change.
    private func refreshAfterPause() {
        guard deferredPowerRefresh, onHomeSpace, !manualPause, power.reason == nil else { return }
        deferredPowerRefresh = false
        if updating || animates { refreshGraphics() }
    }

    func syncPause() {
        desktop.setPaused(manualPause || power.reason != nil)
        refreshAfterPause()
        scheduleNext()
    }
    var playbackSymbol: String {
        if manualPause || power.canPlayOnce { return "play.fill" }
        return power.reason == nil ? "pause.fill" : "gearshape"
    }
    var playbackHelp: String {
        if manualPause { return L("Продолжить") }
        if power.canPlayOnce { return L("Воспроизвести на батарее до смены обоев, сна или блокировки") }
        return power.reason == nil ? L("Пауза") : L("Настройки автопаузы")
    }
    func togglePause() {
        pauseRevision &+= 1
        if power.canPlayOnce {
            manualPause = false
            power.playOnce()
        } else {
            manualPause.toggle()
            if manualPause { power.endOverride() }
        }
        prefs.set(manualPause, forKey: "paused")
        syncPause()
    }
    func changeDisplay(_ value: UInt32) {
        display = value
        prefs.set(Int(value), forKey: "display")
        if let current { apply(current, restoring: true) }
    }

    // A user choice can overtake a previous asynchronous scene/video prepare.
    // Startup restoration and scheduled rotation can continue until replacement.
    private func cancelPendingChoice() {
        pendingDownload = nil
        guard updating, applyingChoice else { return }
        cancelPreparation()
        scheduleNext()
    }

    private func cancelPreparation() {
        applying?.cancel()
        preparingID = nil
        updating = false
        pendingGraphicsRefresh = false
    }

    func apply(_ entry: Wallpaper, restoring: Bool = false, fromPlaylist: Bool = false,
               automatic: Bool = false, downloaded: Bool = false) {
        if !restoring && !automatic {
            pinRotation.stop()
            download.clearInstallation()
            cancelPendingChoice()
        }
        if let issue = entry.issue { error = issue; return }
        applying?.cancel()
        applyingChoice = !restoring && !automatic
        preparingID = entry.id
        deferredPowerRefresh = false
        pendingGraphicsRefresh = false
        shouldRestore = false
        updating = true
        scheduleNext()
        // A transfer can span a deliberate pause or a change of Space.
        // Completion is not another click on the current desktop.
        let initialPauseRevision = downloaded ? downloadPauseRevision : pauseRevision
        let target: Set<UInt32> = display == 0 ? [] : [display]
        applying = Task {
            defer {
                if !Task.isCancelled {
                    preparingID = nil
                    updating = false
                    scheduleNext()
                    if pendingGraphicsRefresh { refreshGraphics() }
                }
            }
            do {
                var url = entry.url
                var format = entry.kind
                var scene: LiveScene?
                var note: String?
                if format == .scene {
                    let worker = Task.detached(priority: .userInitiated) { () throws -> (URL, WallpaperKind, LiveScene?) in
                        if let live = try? SceneDecoder.layers(entry.url) { return (entry.url, .scene, live) }
                        let result = try SceneDecoder.resolve(entry.url)
                        return (result.url, result.kind, nil)
                    }
                    (url, format, scene) = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                    if let scene {
                        var summary = [L("Слоёв — ") + String(scene.layers.count)]
                        if !scene.particles.isEmpty { summary.append(L("Систем частиц — ") + String(scene.particles.count)) }
                        let missing = scene.unsupportedEffects
                        if !missing.isEmpty {
                            var limits = [String]()
                            if missing.contains("SceneSound") { limits.append(L("звук")) }
                            if missing.contains("SceneScript") { limits.append(L("часть сценариев")) }
                            if missing.contains(where: { $0.lowercased().contains("audio_bars") }) { limits.append(L("аудиовизуализация")) }
                            if missing.contains(where: { $0 != "SceneSound" && $0 != "SceneScript" &&
                                !$0.lowercased().contains("audio_bars") }) { limits.append(L("отдельные эффекты")) }
                            summary.append(L("Без поддержки — ") + limits.joined(separator: ", "))
                        }
                        note = summary.joined(separator: ". ") + "."
                    } else { note = format == .image ? L("Статичная версия сцены") : L("Видео из сцены") }
                }
                try Task.checkCancellation()
                syncPause()
                let fit = pinFullSize && canFitPin(entry)
                try await desktop.apply(url: url, kind: format, displays: target, scene: scene,
                                        options: presets[entry.id] ?? .init(), automatic: automatic,
                                        preserveSpace: restoring || downloaded, fitPhoto: fit) {
                    !automatic || (self.playlist.enabled && self.playlist.ids.contains(entry.id)
                        && self.pauseRevision == initialPauseRevision)
                }
                try Task.checkCancellation()
                if !restoring && !fromPlaylist { playlist.enabled = false }
                if automatic { selectedID = entry.id }
                let currentFit = pinFullSize && canFitPin(entry)
                if fit != currentFit { desktop.setPhotoFit(currentFit) }
                current = entry
                currentKind = format
                renderingNote = note
                if !restoring && initialPauseRevision == pauseRevision {
                    power.endOverride()
                    manualPause = false
                }
                prefs.set(entry.id, forKey: "current")
                prefs.set(manualPause, forKey: "paused")
                syncPause()
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    if fromPlaylist { playlist.enabled = false }
                    self.error = error.localizedDescription
                }
            }
        }
    }

    var canRotatePins: Bool {
        !shouldRestore && !updating && !manualPause && power.reason == nil && !playlist.enabled
    }

    func beginPinRotation() {
        shouldRestore = false
        pendingDownload = nil
        download.clearInstallation()
        playlist.enabled = false
        cancelPreparation()
        scheduleNext()
    }

    // Keep an automatic pin out of the permanent library and don't move focus
    // in the user's current tab. The normal desktop prepare still runs off-main.
    func installPin(_ file: URL) async throws {
        guard pinRotation.enabled, canRotatePins,
              file.deletingLastPathComponent().standardizedFileURL.path == pinRotation.history.folder.path else {
            throw CancellationError()
        }
        let target: Set<UInt32> = display == 0 ? [] : [display]
        let fit = pinFullSize
        // The photo surface is shared by all Spaces. Preserve the playback
        // anchor and recheck actual pause reasons after the asynchronous decode.
        try await desktop.apply(url: file, kind: .image, displays: target,
                                preserveSpace: true, fitPhoto: fit) {
            !Task.isCancelled && self.pinRotation.enabled && self.canRotatePins
        }
        if fit != pinFullSize { desktop.setPhotoFit(pinFullSize) }
        let item = PinRotation.wallpaper(file)
        current = item
        currentKind = .image
        renderingNote = nil
        prefs.set(item.id, forKey: "current")
        prefs.set(false, forKey: "paused")
        power.endOverride()
        syncPause()
    }

    func keepPin(_ file: URL) {
        guard pinRotation.history.contains(file) else { return }
        let pin = PinCandidate(url: file, pinID: PinOrigin.read(file))
        Task {
            do { try await savePinCopy(pin) }
            catch { self.error = L("Не удалось сохранить фото в библиотеку.") }
        }
    }

    func savePinCopy(_ pin: PinCandidate) async throws {
        if pin.url.deletingLastPathComponent().standardizedFileURL.path == Self.pinFolder.path,
           items.contains(where: { $0.url == pin.url }), FileManager.default.fileExists(atPath: pin.url.path) { return }
        guard pinRotation.history.contains(pin.url) else { throw PinImage.Problem.save }
        let copy = try await Task.detached(priority: .userInitiated) {
            try PinImage.save(pin.url, in: Self.pinFolder)
        }.value
        if let id = pin.pinID { PinOrigin.write(id, to: copy) }
        guard let item = LibraryScanner.scan(roots: [copy]).first else { throw PinImage.Problem.save }
        if !items.contains(where: { $0.id == item.id }) { items.insert(item, at: 0) }
        if importing { reload(focus: scanFocus) }
    }

    func stop() {
        shouldRestore = false
        pendingDownload = nil
        download.clearInstallation()
        cancelPreparation()
        clearCurrent()
    }

    private func clearCurrent() {
        pinRotation.stop()
        playlist.enabled = false
        playlist.schedule(allowed: false) {}
        desktop.stop(preservingPreparation: updating)
        power.endOverride()
        current = nil
        currentKind = nil
        renderingNote = nil
        manualPause = false
        prefs.removeObject(forKey: "current")
    }

    func refreshCategories() async {
        if let categoryDate, categoryDate.timeIntervalSinceNow > -3600 { return }
        guard let fresh = try? await Workshop.catalog(), !Task.isCancelled else { return }
        catalog = fresh
        categoryDate = Date()
    }

    func leaveWorkshop() {
        remoteJob?.cancel()
        fetching = false
    }

    func fetch() {
        leaveWorkshop()
        workshopError = nil
        remote = []
        remoteIDs.removeAll(keepingCapacity: false)
        feedID = UUID()
        page = 0
        hasMore = true
        searched = workshopQuery
        fetchMore()
    }

    func fetchMore(retry: Bool = false) {
        guard hasMore, !fetching, workshopError == nil || retry else { return }
        fetching = true
        workshopError = nil
        let text = searched
        let selectedKind = kind
        let requested = filters
        let expected = feedID
        remoteJob = Task {
            defer { if !Task.isCancelled && expected == feedID { fetching = false } }
            do {
                // Very occasionally Steam repeats a page while its rankings are changing.
                // Skip overlaps without triggering a request loop for a broken response.
                for _ in 0..<3 {
                    let next = page + 1
                    let batch = try await getPage(text, selectedKind, next, requested)
                    guard !Task.isCancelled && expected == feedID else { return }
                    let fresh = batch.items.filter { remoteIDs.insert($0.id).inserted }
                    page = next
                    hasMore = batch.hasMore
                    if !fresh.isEmpty {
                        remote.append(contentsOf: fresh)
                        return
                    }
                    if !hasMore { return }
                }
                hasMore = false
            } catch {
                if !Task.isCancelled && expected == feedID { workshopError = error.localizedDescription }
            }
        }
    }

    func prefetch(after id: String) {
        guard !remote.isEmpty, id == remote[max(0, remote.count - 7)].id else { return }
        fetchMore()
    }

    func openWorkshopItem(_ item: WorkshopItem) {
        if let local = installed[item.id] {
            selectedID = local.id
            apply(local)
        } else if account.connected && !account.busy {
            download.enqueue(item)
        } else if !account.busy && !account.presenting {
            download.clearInstallation()
            cancelPendingChoice()
            pendingDownload = item
            account.presenting = true
        }
    }

    func afterLogin() {
        let next = pendingDownload
        pendingDownload = nil
        account.cancel()
        if account.connected {
            download.resume()
            if let next { openWorkshopItem(next) }
        }
    }

    func sessionExpired() {
        guard account.connected else { return }
        download.pauseForLogin()
        // A manual retry of Keychain storage can coincide with a background
        // download's expiry. Wait for that write before clearing the session.
        if account.busy {
            withObservationTracking { _ = account.busy } onChange: { [weak self] in
                Task { @MainActor in self?.sessionExpired() }
            }
            return
        }
        Task { await account.signOut(expired: true) }
    }

    // Lists live only in this window. A quick switch keeps both feeds
    // and their independent filters warm without another Steam login.
    @ObservationIgnored private var listOwner: String?
    func accountChanged() {
        let owner = account.credential?.username
        guard owner != listOwner else { return }
        subscriptions.cancel()
        steam.cancel()
        listOwner = owner
    }

    func loadList(subscribed: Bool, force: Bool = true) {
        guard !account.busy else { return }
        accountChanged()
        let feed = subscribed ? subscriptions : steam
        guard force || feed.needsRefresh else { return }
        guard let credential = account.credential else {
            if subscribed { feed.cancel() } else { feed.refresh() }
            return
        }
        feed.refresh(personal: {
            try await SteamBridge.ids(credential, subscriptions: subscribed)
        }, onExpired: { [weak self] in self?.sessionExpired() })
    }

    func suspendUI() {
        dismissWorkshopDetail()
        pinterest.suspend()
        editing = nil
        leaveWorkshop()
        steam.cancel()
        subscriptions.cancel()
        account.cancel()
        account.presenting = false
        pendingDownload = nil
        remote = []
        remoteIDs = []
        ThumbnailCache.purge()
    }
}
