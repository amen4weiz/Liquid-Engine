import Foundation
import ImageIO
import os

// Every request is handled in memory, including redirects. No DNS, remote
// fixture, personal profile or application library is needed.
private final class PinFixture: URLProtocol, @unchecked Sendable {
    static let jpg: Data = {
        let context = CGContext(data: nil, width: 1200, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.1, green: 0.9, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 600))
        let bytes = NSMutableData()
        let writer = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
        precondition(CGImageDestinationFinalize(writer))
        return bytes as Data
    }()
    static let calls = OSAllocatedUnfairLock(initialState: [String: Int]())
    static func count(_ path: String) -> Int { calls.withLock { $0[path, default: 0] } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(PinMedia.allowed(url))
        precondition(request.httpMethod == "GET")
        for field in ["Cookie", "Authorization", "Referer"] { precondition(request.value(forHTTPHeaderField: field) == nil) }
        Self.calls.withLock { $0[url.path, default: 0] += 1 }
        var headers = ["Content-Type": "image/jpeg", "Set-Cookie": "synthetic=test; Secure; Path=/"]
        var status = 200
        var body = Self.jpg
        switch url.path {
        case "/stall": return
        case "/error": status = 403
        case "/mime": headers["Content-Type"] = "text/html"
        case "/broken": body = Data("invalid".utf8)
        case "/large": headers["Content-Length"] = String(PinImage.maxBytes + 1)
        case "/photo": precondition(url.query == "a=3%2F4&b=abc")
        case "/redirect", "/escape":
            let target = url.path == "/redirect" ? "https://i.pinimg.com:443/ok" : "https://example.invalid/blocked"
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        default: break
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path == "/chunked" {
            let block = Data(repeating: 0, count: 512 * 1024)
            for _ in 0..<17 { client?.urlProtocol(self, didLoad: block) }
        } else {
            client?.urlProtocol(self, didLoad: body.prefix(10))
            client?.urlProtocol(self, didLoad: body.dropFirst(10))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct PinMediaTests {
    static func pin(_ path: String) -> URL { URL(string: "https://i.pinimg.com/" + path)! }

    static func main() async throws {
        setbuf(stdout, nil)
        for invalid in ["http://i.pinimg.com/a", "file:///a", "https://i.pinimg.com.evil.invalid/a",
                        "https://i.pinimg.com:80/a", "https://i.pinimg.com:/a", "https://pinterest.com/a",
                        "https://@i.pinimg.com/a", "https://name:secret@i.pinimg.com/a", "https://%69.pinimg.com/a"] {
            precondition(!PinMedia.allowed(URL(string: invalid)), invalid)
        }
        precondition(PinMedia.allowed(URL(string: "https://I.PINIMG.COM:443/a")))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = PinMedia.Client(concurrency: 1, protocols: [PinFixture.self])
        let url = pin("photo?a=3%2F4&b=abc")
        let first = try await client.preview(url)
        precondition(first.width == 290 && first.height == 580)
        _ = try await client.preview(url)
        precondition(PinFixture.count("/photo") == 1)
        client.purge()
        _ = try await client.preview(url)
        precondition(PinFixture.count("/photo") == 2)
        let saved = try await client.save(url, in: folder)
        let copy = try await client.save(url, in: folder)
        let bytes = try Data(contentsOf: saved)
        precondition(saved == copy && bytes == PinFixture.jpg && PinFixture.count("/photo") == 4)
        print("PinMedia: EXIF, downsampling, cache isolation, original bytes and deduplication passed")

        _ = try await client.preview(pin("redirect"))
        precondition(PinFixture.count("/ok") == 1)
        do { _ = try await client.preview(pin("escape")); preconditionFailure() } catch PinImage.Problem.source {}
        do { _ = try await client.preview(pin("error")); preconditionFailure() } catch PinImage.Problem.interrupted {}
        do { _ = try await client.preview(pin("mime")); preconditionFailure() } catch PinImage.Problem.format {}
        do { _ = try await client.preview(pin("chunked")); preconditionFailure() } catch PinImage.Problem.size {}
        do { _ = try await client.save(pin("large"), in: folder); preconditionFailure() } catch PinImage.Problem.size {}
        do { _ = try await client.save(pin("broken"), in: folder); preconditionFailure() } catch PinImage.Problem.format {}
        print("PinMedia: restricted redirects, content type, status and byte limits passed")

        let active = Task { try await client.preview(pin("stall")) }
        let saving = Task { try await client.save(pin("stall"), in: folder) }
        for _ in 0..<100 {
            if PinFixture.count("/stall") == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(PinFixture.count("/stall") == 2)
        let waiting = Task { try await client.preview(pin("waiting")) }
        try await Task.sleep(for: .milliseconds(40))
        waiting.cancel()
        do { _ = try await waiting.value; preconditionFailure() } catch is CancellationError {}
        precondition(PinFixture.count("/waiting") == 0)
        active.cancel()
        saving.cancel()
        do { _ = try await active.value; preconditionFailure() } catch is CancellationError {}
        do { _ = try await saving.value; preconditionFailure() } catch is CancellationError {}
        _ = try await client.preview(pin("resume"))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        precondition(files.count == 1)
        print("PinMedia: concurrency, queue and transfer cancellation, no extra library files passed")
    }
}
