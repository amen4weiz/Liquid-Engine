import Foundation
import Observation

/// Owned by the application model, independently of any window or Workshop tab.
/// Pending jobs hold public Workshop metadata. Only the active transfer requests
/// the current Steam session, so reauthentication never reuses a stale key.
@Observable @MainActor
final class DownloadQueue {
    struct Failure: Identifiable {
        let item: WorkshopItem
        let message: String
        var id: String { item.id }
    }

    private let transfer = WorkshopDownload()
    private(set) var entries: [WorkshopItem] = []
    private(set) var failures: [Failure] = []
    private(set) var activeID: String?
    private(set) var needsLogin = false
    @ObservationIgnored var credential: () -> SteamCredential? = { nil }
    @ObservationIgnored var onImport: ((URL) -> Void)?
    @ObservationIgnored var onExpired: (() -> Void)?
    @ObservationIgnored var onSelection: (() -> Void)?

    // Installation follows the last explicit selection, not the order of
    // transfers. Keep it through a login interruption and any rescans.
    @ObservationIgnored private var selection: String?
    @ObservationIgnored private var readyFolder: URL?

    var item: WorkshopItem? { entries.first }
    var fraction: Double? { transfer.fraction }
    var status: String { transfer.status }
    var isEmpty: Bool { entries.isEmpty && failures.isEmpty }

    init() {
        transfer.onImport = { [weak self] url in
            guard let self, let activeID else { return }
            if selection == activeID { readyFolder = url }
            finished()
            onImport?(url)
        }
        transfer.onFailure = { [weak self] error in
            guard let self else { return }
            if selection == activeID { clearInstallation() }
            if let item, activeID == item.id { failures.append(Failure(item: item, message: error)) }
            finished()
        }
        transfer.onExpired = { [weak self] in
            guard let self else { return }
            activeID = nil
            needsLogin = true
            onExpired?()
        }
        transfer.onCancelled = { [weak self] in
            self?.activeID = nil
            self?.startNext()
        }
    }

    func contains(_ id: String) -> Bool { entries.contains { $0.id == id } }

    func enqueue(_ entry: WorkshopItem) {
        guard let id = UInt64(entry.id), id > 0, String(id) == entry.id, !contains(entry.id),
              entry.kind != .application, !entry.tags.contains("Asset"), !entry.tags.contains("Preset") else { return }
        selection = entry.id
        readyFolder = nil
        onSelection?()
        failures.removeAll { $0.id == entry.id }
        entries.append(entry)
        startNext()
    }

    func clearInstallation() {
        selection = nil
        readyFolder = nil
    }

    func takeInstallation() -> URL? {
        guard let readyFolder else { return nil }
        clearInstallation()
        return readyFolder
    }

    /// Keep the interrupted job and its successors in order for the next login.
    func pauseForLogin() {
        guard !entries.isEmpty else { return }
        needsLogin = true
        if activeID != nil { transfer.cancel() }
    }

    func resume() {
        needsLogin = false
        startNext()
    }

    func cancel(_ id: String) {
        if selection == id { clearInstallation() }
        entries.removeAll { $0.id == id }
        failures.removeAll { $0.id == id }
        if activeID == id { transfer.cancel() }
        if entries.isEmpty { needsLogin = false }
    }

    func cancel() {
        clearInstallation()
        entries.removeAll()
        failures.removeAll()
        needsLogin = false
        transfer.cancel()
    }

    private func startNext() {
        guard activeID == nil, !needsLogin, let item else { return }
        guard let session = credential() else { needsLogin = true; return }
        activeID = item.id
        transfer.start(item, credential: session)
    }

    private func finished() {
        guard let id = activeID else { return }
        if entries.first?.id == id { entries.removeFirst() }
        activeID = nil
        // Cached folders and launch errors can complete synchronously. Yield
        // between jobs to avoid a recursive chain on the main actor.
        if !entries.isEmpty { Task { [weak self] in self?.startNext() } }
    }
}
