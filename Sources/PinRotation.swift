import Foundation
import Observation

@MainActor @Observable
final class PinRotation {
    static let intervals = [1, 5, 15, 30, 60, 180]
    let history: PinHistory
    private let prefs: UserDefaults
    private(set) var enabled: Bool
    private(set) var busy = false
    private(set) var minutes: Int
    private(set) var notice: String?
    @ObservationIgnored private var pool: PinPool
    @ObservationIgnored private var seenFiles: [String]
    @ObservationIgnored private var lastRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var nextChange: Date? {
        didSet { prefs.set(nextChange, forKey: "pinRotationNextChange") }
    }
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var immediate = false
    @ObservationIgnored private var useOpenPage = false
    @ObservationIgnored var getFeed: (PinterestBrowser, Bool) async throws -> [PinCandidate] = { browser, useOpen in
        try await browser.rotationFeed(useOpenPage: useOpen)
    }
    @ObservationIgnored var download: (URL, URL) async throws -> URL = { url, folder in
        try await PinMedia.save(url, in: folder)
    }
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var wait: (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(1))
    }

    init(prefs: UserDefaults = .standard, history: PinHistory? = nil) {
        self.prefs = prefs
        self.history = history ?? PinHistory()
        let seen = prefs.dictionary(forKey: "pinRotationSeen") as? [String: [String]]
        pool = PinPool(seen: seen?["assets"] ?? [])
        // Older versions have five content-addressed photos but no skip history.
        let cached = self.history.recent.reversed().map { $0.deletingPathExtension().lastPathComponent }
        let older = (seen?["files"] ?? []).filter { !cached.contains($0) }
        seenFiles = Array((older + cached).suffix(PinPool.historyLimit))
        let saved = prefs.integer(forKey: "pinRotationInterval")
        minutes = Self.intervals.contains(saved) ? saved : 5
        enabled = prefs.bool(forKey: "pinRotationEnabled")
        if enabled, !prefs.bool(forKey: "paused"),
           let file = self.history.recent.first, file.path == prefs.string(forKey: "current") {
            nextChange = prefs.object(forKey: "pinRotationNextChange") as? Date
                ?? self.history.lastChange?.addingTimeInterval(TimeInterval(minutes * 60))
        }
    }

    func setMinutes(_ value: Int, model: LibraryModel) {
        guard Self.intervals.contains(value), value != minutes else { return }
        minutes = value
        prefs.set(value, forKey: "pinRotationInterval")
        nextChange = nil
        timer?.cancel()
        timer = nil
        sync(model)
    }

    func start(_ model: LibraryModel) {
        guard !enabled else { return }
        enabled = true
        prefs.set(true, forKey: "pinRotationEnabled")
        useOpenPage = true
        immediate = true
        model.beginPinRotation()
    }

    func stop() {
        guard enabled else { return }
        enabled = false
        prefs.set(false, forKey: "pinRotationEnabled")
        nextChange = nil
        suspend()
        pool.discardPending()
        notice = nil
        lastRefresh = nil
        immediate = false
        useOpenPage = false
    }

    func signOut() {
        stop()
        pool = PinPool()
        seenFiles.removeAll()
        prefs.removeObject(forKey: "pinRotationSeen")
    }

    private func remember() {
        prefs.set(["assets": pool.seen, "files": seenFiles], forKey: "pinRotationSeen")
    }

    // Only suspend for a real pause or a conflicting desktop operation.
    // Switching Spaces or closing the library must not interrupt a download.
    func suspend() {
        timer?.cancel()
        timer = nil
        work?.cancel()
        work = nil
        busy = false
    }

    func sync(_ model: LibraryModel) {
        guard enabled else { return }
        guard model.canRotatePins else {
            if model.manualPause, nextChange != nil { nextChange = nil }
            suspend()
            return
        }
        guard work == nil else { return }
        // Keep the original deadline through sleep, a display change or a
        // relaunch. If several intervals elapsed, install just one new photo.
        let start = now()
        let interval = TimeInterval(minutes * 60)
        let remaining = nextChange?.timeIntervalSince(start) ?? interval
        if immediate || remaining <= 0 {
            advance(model)
            return
        }
        guard timer == nil else { return }
        let delay = min(interval, remaining)
        if nextChange == nil || remaining > interval {
            nextChange = start.addingTimeInterval(delay)
        }
        timer = Task { [weak self, weak model, delay, wait] in
            do { try await wait(delay) } catch { return }
            guard !Task.isCancelled, let self, let model else { return }
            self.timer = nil
            self.advance(model)
        }
    }

    func advance(_ model: LibraryModel) {
        guard enabled, model.canRotatePins, work == nil else { return }
        timer?.cancel()
        timer = nil
        busy = true
        notice = nil
        work = Task { [weak self, weak model] in
            guard let self, let model, !Task.isCancelled else { return }
            await self.rotate(model)
            if !Task.isCancelled {
                self.immediate = false
                self.nextChange = nil
                self.work = nil
                self.busy = false
                self.sync(model)
            }
        }
    }

    private func rotate(_ model: LibraryModel) async {
        // A manual skip can exhaust a batch long before the timer fires.
        // Consult the visible grid once, then allow one fresh home request per change.
        if useOpenPage {
            useOpenPage = false
            let photos = try? await getFeed(model.pinterest, true)
            guard !Task.isCancelled else { return }
            if let photos {
                pool.merge(photos)
                if pool.remaining > 0 { lastRefresh = .now }
            }
        }
        var refreshed = false
        var failures = 0
        var attempts = 0
        while !Task.isCancelled, model.canRotatePins, attempts < 6, failures < 3 {
            let stale = lastRefresh.map { $0.duration(to: .now) >= .seconds(1800) } ?? true
            if !refreshed && (pool.remaining == 0 || stale) {
                refreshed = true
                do {
                    let photos = try await getFeed(model.pinterest, false)
                    try Task.checkCancellation()
                    pool.merge(photos)
                    lastRefresh = .now
                } catch {
                    guard !Task.isCancelled else { return }
                    if case PinImage.Problem.source = error {
                        pool.discardPending()
                        notice = L("Откройте ленту Pinterest и проверьте вход.")
                        return
                    }
                    if pool.remaining == 0 {
                        notice = L("Лента недоступна. Проверьте подключение.")
                        return
                    }
                }
            }

            // Work on a copy so cancellation leaves the candidate available.
            var candidates = pool
            guard let photo = candidates.drawCandidate() else { break }
            attempts += 1
            var staged: URL?
            do {
                let file = try await download(photo.url, history.folder)
                staged = file
                try Task.checkCancellation()
                // PinImage.save names files after their bytes. Reposts can have
                // different CDN identities even when the file itself is identical.
                let key = file.deletingPathExtension().lastPathComponent
                if file == model.current?.url || history.contains(file) || seenFiles.contains(key) {
                    if file != model.current?.url { history.discard(file) }
                    pool = candidates
                    remember()
                    continue
                }
                try await model.installPin(file)
                history.commit(file)
                guard history.contains(file) else {
                    stop()
                    notice = L("Не удалось обновить историю. Проверьте свободное место.")
                    return
                }
                if let pinID = photo.pinID { PinOrigin.write(pinID, to: file) }
                pool = candidates
                seenFiles = Array((seenFiles + [key]).suffix(PinPool.historyLimit))
                remember()
                return
            } catch {
                if let staged { history.discard(staged) }
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                pool.reject(photo.url)
                failures += 1
            }
        }
        guard !Task.isCancelled else { return }
        notice = failures > 0 ? L("Не удалось сменить фото. Текущие обои сохранены.")
                              : L("Новых фото пока нет. Проверим ленту при следующей смене.")
    }

    func restored(_ id: String) -> Wallpaper? {
        guard let file = history.recent.first(where: { $0.path == id }) else { return nil }
        return Self.wallpaper(file)
    }

    static func wallpaper(_ file: URL) -> Wallpaper {
        Wallpaper(id: file.path, title: "Pinterest", kind: .image, url: file, preview: file,
                  workshopID: nil, issue: nil)
    }
}
