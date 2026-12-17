import AppKit
import Observation

// DepotDownloader's QR text is a square matrix with two terminal cells per module.
// Keep the sign-in challenge in memory and discard it immediately after sign-in.
struct SteamQR {
    private var lines = [[UInt8]]()
    var reading = false
    mutating func ingest(_ line: String) -> CGImage? {
        if line.contains("Use the Steam Mobile App") {
            lines.removeAll()
            reading = true
            return nil
        }
        guard reading else { return nil }
        let text = Array(line)
        guard text.count.isMultiple(of: 2), (58...370).contains(text.count),
              text.allSatisfy({ $0 == " " || $0 == "█" }),
              lines.isEmpty || text.count == lines[0].count * 2 else {
            reading = false
            lines.removeAll()
            return nil
        }
        let size = text.count / 2
        lines.append(stride(from: 0, to: text.count, by: 2).map { text[$0] == " " ? UInt8(255) : 0 })
        guard lines.count == size else { return nil }
        defer { lines.removeAll(); reading = false }
        let pixels = lines.flatMap { $0 }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: data,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

@Observable @MainActor
final class WorkshopDownload {
    nonisolated static let base = URL.applicationSupportDirectory.appendingPathComponent("Liquid Engine", isDirectory: true)
    nonisolated static let library = base.appendingPathComponent("431960", isDirectory: true)
    private(set) var item: WorkshopItem?
    private(set) var status = ""
    private(set) var failed = false
    private(set) var fraction: Double?
    @ObservationIgnored var onImport: ((URL) -> Void)?
    @ObservationIgnored var onExpired: (() -> Void)?
    @ObservationIgnored var onFailure: ((String) -> Void)?
    @ObservationIgnored var onCancelled: (() -> Void)?
    @ObservationIgnored private var current: Process?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var lastProgress = ContinuousClock.now
    @ObservationIgnored private var interruption: Interruption?
    private enum Interruption { case cancelled, timedOut }

    // Only the single app instance calls this, before accepting new downloads.
    static func removeInterruptedJobs() {
        let fm = FileManager.default
        for path in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.fileResourceTypeKey])) ?? [] {
            let name = path.lastPathComponent
            guard name.hasPrefix(".download-"), UUID(uuidString: String(name.dropFirst(10))) != nil,
                  (try? path.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType) == .directory else { continue }
            try? fm.removeItem(at: path)
        }
    }

    func start(_ entry: WorkshopItem, credential: SteamCredential) {
        guard current == nil, let number = UInt64(entry.id), String(number) == entry.id, number > 0 else { return }
        item = entry
        fraction = nil
        failed = false
        status = L("Подключение к Steam…")
        guard entry.kind != .application else { fail(L("Liquid Engine не запускает обои-программы Windows.")); return }
        let folder = Self.library.appendingPathComponent(entry.id, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path) {
            item = nil
            onImport?(folder)
            return
        }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "DepotDownloader") else {
            fail(L("В комплекте приложения нет DepotDownloader. Соберите Liquid Engine повторно."))
            return
        }
        let job = Self.base.appendingPathComponent(".download-" + UUID().uuidString, isDirectory: true)
        let contents = job.appendingPathComponent("files", isDirectory: true)
        let process = Process()
        let pipe = Pipe()
        process.executableURL = helper
        process.currentDirectoryURL = job
        let input = Pipe()
        let writer = input.fileHandleForWriting
        // Suppress SIGPIPE only for this descriptor. A cancelled download or a
        // helper that exits before reading stdin must never terminate the app.
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            fail(L("Не удалось создать защищённый канал для входа в Steam."))
            return
        }
        process.arguments = ["download", entry.id]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = input
        process.environment = ["HOME": job.path,"TMPDIR": job.path,"CFFIXED_USER_HOME": job.path,
                               "XDG_DATA_HOME": job.path,"XDG_CONFIG_HOME":job.path,"PATH": "/usr/bin:/bin", "LANG":"en_US.UTF-8",
                               "DOTNET_CLI_TELEMETRY_OPTOUT":"1", "DOTNET_BUNDLE_EXTRACT_BASE_DIR":job.path,
                               "DOTNET_EnableDiagnostics":"0"]
        do {
            try fm.createDirectory(at: Self.library, withIntermediateDirectories: true)
            try fm.createDirectory(at: job, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: job)
            fail(L("Не удалось запустить загрузчик Steam. Повторите попытку."))
            return
        }
        current = process
        // Write separately from the output reader, then discard our copy.
        // If the reader has already exited, its exit code takes precedence.
        DispatchQueue.global(qos: .utility).async {
            defer { try? writer.close() }
            guard var payload = try? JSONEncoder().encode(credential) else { return }
            payload.append(0x0A)
            defer { payload.resetBytes(in: payload.startIndex..<payload.endIndex) }
            try? writer.write(contentsOf: payload)
        }
        lastProgress = .now
        timeout = Task { [weak self] in
            // A large transfer may run for hours. Limit inactivity, not its duration.
            while let last = self?.lastProgress {
                try? await Task.sleep(until: last + .seconds(180), clock: .continuous)
                guard !Task.isCancelled, self?.current === process else { return }
                if last == self?.lastProgress { self?.interrupt(.timedOut); return }
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var data = Data()
            let reader = pipe.fileHandleForReading
            while true {
                let chunk = reader.availableData
                guard !chunk.isEmpty else { break }
                data.append(chunk)
                while let end = data.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    let line = String(decoding: data[..<end], as: UTF8.self)
                    data.removeSubrange(...end)
                    if !line.isEmpty {
                        DispatchQueue.main.async { [weak self] in
                            if self?.current === process, self?.interruption == nil { self?.receive(line) }
                        }
                    }
                }
                if data.count > 32768 { data.removeAll() }
            }
            process.waitUntilExit()
            let project = contents.appendingPathComponent("project.json")
            let code = process.terminationReason == .exit ? process.terminationStatus : -1
            let valid = code == 0 &&
                (try? project.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType) == .regular &&
                LibraryScanner.scan(roots: [contents]).contains { $0.issue == nil }
            DispatchQueue.main.async { [weak self] in
                defer { DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: job) } }
                guard let self, self.current === process else { return }
                self.timeout?.cancel()
                self.current = nil
                if let reason = self.interruption {
                    self.interruption = nil
                    if reason == .timedOut {
                        self.fail(L("Steam не ответил вовремя. Повторите попытку."))
                    } else {
                        self.item = nil
                        self.onCancelled?()
                    }
                    return
                }
                if code == 20 {
                    self.item = nil
                    self.onExpired?()
                    return
                }
                guard valid else {
                    switch code {
                    case 21:
                        self.fail(L("Steam отклонил загрузку. Проверьте, что Wallpaper Engine куплен на этом аккаунте и обои доступны."))
                    case 0:
                        self.fail(L("Полученный проект повреждён или неполон. Повторите загрузку."))
                    default:
                        self.fail(L("Не удалось загрузить обои из Steam. Проверьте подключение и повторите попытку."))
                    }
                    return
                }
                do {
                    try FileManager.default.moveItem(at: contents, to: folder)
                    self.item = nil
                    self.onImport?(folder)
                } catch { self.fail(L("Не удалось сохранить обои. Проверьте свободное место и доступ к папке загрузок.")) }
            }
        }
    }

    private func receive(_ line: String) {
        if line.hasPrefix("Downloaded "),
           let match = line.firstMatch(of: #/([0-9]{1,3}(?:\.[0-9]+)?)%/#),
           let percent = Double(match.1) {
            fraction = min(percent / 100, 1)
        } else if !line.hasPrefix("Logged on") { return }
        lastProgress = .now
        if status != L("Загрузка из Мастерской…") { status = L("Загрузка из Мастерской…") }
    }

    private func interrupt(_ reason: Interruption) {
        guard let process = current else { return }
        interruption = reason
        timeout?.cancel()
        // Partial files stay in the job’s private staging directory.
        // Wait for the worker's exit callback before starting another job.
        if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    private func fail(_ message: String) {
        status = message
        failed = true
        onFailure?(message)
    }

    func cancel() {
        if current != nil { interrupt(.cancelled); return }
        item = nil
    }
}
