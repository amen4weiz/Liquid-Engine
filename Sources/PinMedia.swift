import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

enum PinMedia {
    private static let client = Client()

    static func preview(_ url: URL) async throws -> CGImage { try await client.preview(url) }
    static func save(_ url: URL, in folder: URL = PinImage.folder) async throws -> URL { try await client.save(url, in: folder) }
    static func purge() { client.purge() }

    static func allowed(_ url: URL?) -> Bool {
        guard let url, PinImage.https(url), url.host(percentEncoded: true)?.lowercased() == "i.pinimg.com"
        else { return false }
        let authority = url.absoluteString.dropFirst("https://".count).prefix { !"/?#".contains($0) }.lowercased()
        return authority == "i.pinimg.com" || authority == "i.pinimg.com:443"
    }

    final class Client: Sendable {
        private let session: URLSession
        private let previews: Slots
        private let originals = Slots(1)
        private let cache = OSAllocatedUnfairLock(initialState: Cache())

        init(concurrency: Int = 4, protocols: [AnyClass]? = nil) {
            let count = min(max(concurrency, 1), 8)
            previews = Slots(count)
            let config = URLSessionConfiguration.ephemeral
            config.httpMaximumConnectionsPerHost = count + 1
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 60
            if let protocols { config.protocolClasses = protocols }
            session = URLSession(configuration: config)
        }

        deinit { session.invalidateAndCancel() }

        // A request already in flight must not repopulate the cache after a purge.
        func purge() { cache.withLock { $0 = Cache() } }

        func preview(_ url: URL) async throws -> CGImage {
            try Task.checkCancellation()
            guard allowed(url) else { throw PinImage.Problem.source }
            let (cached, generation) = cache.withLock { ($0.images[url], $0.generation) }
            if let cached { return cached }
            return try await previews.run {
                guard self.cache.withLock({ $0.generation == generation }) else { throw CancellationError() }
                if let hit = self.cache.withLock({ $0.images[url] }) { return hit }
                let data = try await self.fetch(url)
                let image = try Self.thumbnail(data)
                try Task.checkCancellation()
                try self.cache.withLock {
                    guard $0.generation == generation else { throw CancellationError() }
                    $0.insert(image, for: url)
                }
                return image
            }
        }

        func save(_ url: URL, in folder: URL) async throws -> URL {
            guard allowed(url) else { throw PinImage.Problem.source }
            return try await originals.run {
                let fm = FileManager.default
                let stage = fm.temporaryDirectory.appendingPathComponent("Pin-" + UUID().uuidString, isDirectory: true)
                do {
                    try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    defer { try? fm.removeItem(at: stage) }
                    let file = stage.appendingPathComponent("photo")
                    try Data().write(to: file, options: .withoutOverwriting)
                    let handle = try FileHandle(forWritingTo: file)
                    do {
                        defer { try? handle.close() }
                        _ = try await self.fetch(url, output: handle)
                    }
                    try Task.checkCancellation()
                    return try PinImage.save(file, in: folder)
                } catch is CancellationError { throw CancellationError() }
                catch let error as PinImage.Problem { throw error }
                catch { throw PinImage.Problem.save }
            }
        }

        private func fetch(_ url: URL, output: FileHandle? = nil) async throws -> Data {
            let active = OSAllocatedUnfairLock<URLSessionTask?>(initialState: nil)
            let bytes: Data = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { reply in
                    let task = session.dataTask(with: url)
                    task.delegate = Transfer(output, reply)
                    active.withLock { $0 = task }
                    if Task.isCancelled { task.cancel() } else { task.resume() }
                }
            } onCancel: { active.withLock { $0 }?.cancel() }
            try Task.checkCancellation()
            return bytes
        }

        private static func thumbnail(_ data: Data) throws -> CGImage {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let id = CGImageSourceGetType(source) as String?, let type = UTType(id),
                  [UTType.jpeg, .png, .webP, .heic, UTType(filenameExtension: "avif"), .gif].contains(type),
                  CGImageSourceGetCount(source) == 1,
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
            else { throw PinImage.Problem.format }
            guard (1...16384).contains(w), (1...16384).contains(h), w * h <= 36_000_000 else { throw PinImage.Problem.size }
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 580
            ] as CFDictionary), CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
            else { throw PinImage.Problem.format }
            return image
        }
    }

    private struct Cache {
        let generation = UUID()
        var images = [URL: CGImage]()
        var order = [URL]()
        var cost = 0

        mutating func insert(_ image: CGImage, for url: URL) {
            guard images[url] == nil else { return }
            images[url] = image
            order.append(url)
            cost += image.bytesPerRow * image.height
            while cost > 32 * 1024 * 1024 || order.count > 72 {
                if let old = images.removeValue(forKey: order.removeFirst()) { cost -= old.bytesPerRow * old.height }
            }
        }
    }

    // HTTP/2 can multiplex many requests over one connection. Limit the entire
    // fetch and decode operation, including tasks waiting as the grid scrolls.
    private actor Slots {
        private var available: Int
        private var waiting: [(UUID, CheckedContinuation<Void, Error>)] = []
        init(_ limit: Int) { available = limit }

        func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
            try Task.checkCancellation()
            if available > 0 { available -= 1 }
            else {
                let id = UUID()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { waiting.append((id, $0)) }
                } onCancel: { Task { await self.cancel(id) } }
            }
            defer {
                if waiting.isEmpty { available += 1 }
                else { waiting.removeFirst().1.resume() }
            }
            try Task.checkCancellation()
            return try await operation()
        }

        private func cancel(_ id: UUID) {
            if let index = waiting.firstIndex(where: { $0.0 == id }) {
                waiting.remove(at: index).1.resume(throwing: CancellationError())
            }
        }
    }

    // All callbacks for a task run on URLSession's serial delegate queue.
    // Count delivered bytes as well as Content-Length, including chunked data.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let reply: CheckedContinuation<Data, Error>
        let file: FileHandle?
        let limit: Int
        var data = Data()
        var received = 0
        var failure: PinImage.Problem?

        init(_ file: FileHandle?, _ reply: CheckedContinuation<Data, Error>) {
            self.file = file
            self.reply = reply
            limit = file == nil ? 8 * 1024 * 1024 : PinImage.maxBytes
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, allowed(url) else {
                failure = .source
                completionHandler(nil)
                return
            }
            completionHandler(URLRequest(url: url))
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if !allowed(response.url) { failure = .source }
            else if failure == nil {
                if (response as? HTTPURLResponse)?.statusCode != 200 { failure = .interrupted }
                else if !PinImage.accepts(response) { failure = .format }
                else if response.expectedContentLength > limit { failure = .size }
            }
            completionHandler(failure == nil ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive bytes: Data) {
            guard failure == nil else { return }
            guard bytes.count <= limit - received else { failure = .size; dataTask.cancel(); return }
            received += bytes.count
            if let file {
                do { try file.write(contentsOf: bytes) } catch { failure = .save; dataTask.cancel() }
            } else { data.append(bytes) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let failure { reply.resume(throwing: failure) }
            else if (error as? URLError)?.code == .cancelled { reply.resume(throwing: CancellationError()) }
            else if error != nil || received == 0 { reply.resume(throwing: PinImage.Problem.interrupted) }
            else { reply.resume(returning: data) }
        }
    }
}
