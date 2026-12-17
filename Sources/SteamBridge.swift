import Foundation
import CoreGraphics
import Darwin

enum SteamBridge {
    enum Failure: LocalizedError {
        case expired, unavailable, timeout, denied, invalid

        var errorDescription: String? {
            switch self {
            case .expired: return L("Сеанс Steam истёк. Войдите в Steam заново.")
            case .unavailable: return L("Не удалось подключиться к Steam. Проверьте соединение и повторите попытку.")
            case .timeout: return L("Время ожидания Steam истекло. Повторите попытку.")
            case .denied: return L("Steam отказал в доступе. Проверьте аккаунт и доступ к Wallpaper Engine.")
            case .invalid: return L("Steam вернул неполные данные. Обновите список или повторите вход.")
            }
        }
    }

    @MainActor
    static func login(onQR: @escaping @MainActor (CGImage) -> Void) async throws -> SteamCredential {
        let data = try await request("login", credential: nil, onQR: onQR)
        guard let value = try? JSONDecoder().decode(SteamCredential.self, from: data),
              [value.username, value.token].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                      $0.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { throw Failure.invalid }
        return value
    }

    static func ids(_ credential: SteamCredential, subscriptions: Bool) async throws -> [String] {
        let data = try await request(subscriptions ? "subscriptions" : "favorites", credential: credential, onQR: nil)
        guard let items = try? JSONDecoder().decode([String].self, from: data),
              items.count <= 3000 else { throw Failure.invalid }
        var seen = Set<String>()
        var output = [String]()
        for id in items {
            guard let number = UInt64(id), number > 0, String(number) == id else { throw Failure.invalid }
            if seen.insert(id).inserted { output.append(id) }
        }
        try Task.checkCancellation()
        return output
    }

    private typealias QRHandler = @MainActor (CGImage) -> Void

    // The blocking pipe and process operations belong to one worker. Task
    // cancellation only sets a flag, even if it races Process.run().
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var cancelled: Bool { lock.withLock { stopped } }
        func cancel() { lock.withLock { stopped = true } }
    }

    private static func request(_ command: String, credential: SteamCredential?, onQR: QRHandler?) async throws -> Data {
        let state = Cancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let response = try run(command, credential: credential, onQR: onQR, state: state)
                        continuation.resume(returning: response)
                    } catch let error as Failure {
                        continuation.resume(throwing: error)
                    } catch is CancellationError {
                        continuation.resume(throwing: CancellationError())
                    } catch {
                        // Never surface process output, paths, or decoder diagnostics.
                        continuation.resume(throwing: Failure.unavailable)
                    }
                }
            }
            try Task.checkCancellation()
            return data
        } onCancel: { state.cancel() }
    }

    private static func run(_ command: String, credential: SteamCredential?,
                            onQR: QRHandler?, state: Cancellation) throws -> Data {
        guard !state.cancelled else { throw CancellationError() }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "DepotDownloader") else { throw Failure.unavailable }
        let fm = FileManager.default
        let job = fm.temporaryDirectory.appendingPathComponent("LiquidEngine-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: job, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: job) }
        let process = Process()
        let input = credential == nil ? nil : Pipe()
        let output = Pipe()
        process.executableURL = helper
        process.currentDirectoryURL = job
        process.arguments = [command]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if let input { process.standardInput = input } else { process.standardInput = FileHandle.nullDevice }
        process.environment = [
            "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "HOME": job.path, "TMPDIR": job.path,
            "CFFIXED_USER_HOME": job.path, "XDG_DATA_HOME": job.path, "XDG_CONFIG_HOME": job.path,
            "DOTNET_BUNDLE_EXTRACT_BASE_DIR": job.path, "DOTNET_CLI_TELEMETRY_OPTOUT": "1",
            "DOTNET_EnableDiagnostics": "0"
        ]
        let deadline = DispatchTime.now() + (credential == nil ? .seconds(180) : .seconds(120))
        try process.run()
        defer {
            if process.isRunning {
                // A cancelled QR challenge must not survive its sheet.
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            try? input?.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }

        var sent = true
        if let input, let credential {
            guard !state.cancelled else { throw CancellationError() }
            let writer = input.fileHandleForWriting
            guard var request = try? JSONEncoder().encode(credential), request.count < 8192,
                  fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw Failure.invalid }
            request.append(10)
            // Bound the write below pipe capacity. An early exit is reported
            // by its status code below, even if it closed stdin immediately.
            sent = (try? writer.write(contentsOf: request)) != nil
            try? writer.close()
        }

        var qr = SteamQR()
        var line = Data()
        var result: Data?
        let prefix = Data((credential == nil ? "SESSION " : "IDS ").utf8)
        func consume() throws {
            defer { line.removeAll(keepingCapacity: true) }
            guard !line.isEmpty else { return }
            if line.starts(with: prefix) {
                guard result == nil, line.count > prefix.count else { throw Failure.invalid }
                result = Data(line.dropFirst(prefix.count))
            } else if let onQR, result == nil, line.count <= 2048,
                      let image = qr.ingest(String(decoding: line, as: UTF8.self)) {
                DispatchQueue.main.async {
                    if !state.cancelled { onQR(image) }
                }
            }
        }

        var stream = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 8192)
        var eof = false
        while !eof || process.isRunning {
            if state.cancelled { throw CancellationError() }
            if DispatchTime.now() >= deadline { throw Failure.timeout }
            if eof { usleep(25_000); continue }
            let ready = poll(&stream, 1, 100)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { throw Failure.unavailable }
            if ready == 0 { continue }
            let size = Darwin.read(stream.fd, &buffer, buffer.count)
            if size < 0 && errno == EINTR { continue }
            guard size >= 0 else { throw Failure.unavailable }
            if size == 0 { eof = true; continue }
            for byte in buffer.prefix(size) {
                if byte == 10 || byte == 13 { try consume() }
                else if line.count < 128 * 1024 { line.append(byte) }
                else { throw Failure.invalid }
            }
        }
        try consume()
        switch process.terminationStatus {
        case 0:
            guard sent, let result else { throw Failure.invalid }
            return result
        case 20: throw Failure.expired
        case 21: throw Failure.denied
        case 22: throw Failure.invalid
        default: throw Failure.unavailable
        }
    }
}
