import Foundation
import CryptoKit

/// Only unseen photos enter the draw. Keep short identifiers rather than
/// persisting the home feed or any signed CDN URLs.
struct PinPool {
    private struct Pin {
        let candidate: PinCandidate
        let key: String
        let quality: Int

        init?(_ candidate: PinCandidate) {
            let url = candidate.url
            guard url.absoluteString.utf8.count <= 4096, PinMedia.allowed(url) else { return nil }
            var path = url.path.lowercased().split(separator: "/")[...]
            guard let folder = path.first else { return nil }
            if folder == "originals" {
                quality = Int.max
                path = path.dropFirst()
            } else if let size = folder.wholeMatch(of: #/([0-9]+)x[0-9]*/#), let width = Int(size.1) {
                quality = width
                path = path.dropFirst()
            } else {
                quality = 0
            }
            guard !path.isEmpty else { return nil }
            // Only normalize the identity. Requests use the exact rendition
            // advertised by Pinterest, including any query parameters.
            let asset = path.joined(separator: "/") as NSString
            guard !asset.deletingPathExtension.isEmpty else { return nil }
            let digest = SHA256.hash(data: Data(asset.deletingPathExtension.utf8))
            key = Data(digest.prefix(12)).base64EncodedString()
            self.candidate = candidate
        }

        // Keep a matched photo and pin together, even across samples. Another
        // rendition of the same image may belong to a different repost.
        func preferred(over other: Pin) -> Bool {
            let hasID = candidate.pinID != nil
            if hasID != (other.candidate.pinID != nil) { return hasID }
            return quality > other.quality
        }
    }

    static let historyLimit = 256
    private static let limit = 128
    private var pins = [Pin]()
    private(set) var seen: [String]
    var remaining: Int { pins.count }

    init(seen: [String] = []) {
        self.seen = Array(seen.suffix(Self.historyLimit))
    }

    mutating func merge(_ urls: [URL]) {
        merge(urls.prefix(Self.limit * 4).map { PinCandidate(url: $0) })
    }

    mutating func merge(_ candidates: [PinCandidate]) {
        let used = Set(seen)
        var fresh = [String: Pin]()
        for candidate in candidates.prefix(Self.limit * 4) {
            guard let pin = Pin(candidate), !used.contains(pin.key),
                  fresh[pin.key]?.preferred(over: pin) != true else { continue }
            fresh[pin.key] = pin
        }
        guard !fresh.isEmpty else { return }
        for pin in pins {
            if let incoming = fresh[pin.key], pin.preferred(over: incoming) { fresh[pin.key] = pin }
        }
        // Prefer recent feed samples, retaining older photos for sparse feeds.
        // Randomize the cutoff too, so placement in a large grid carries no weight.
        let older = pins.filter { fresh[$0.key] == nil }
        pins = Array((fresh.values.shuffled() + older).prefix(Self.limit))
    }

    mutating func draw() -> URL? {
        drawCandidate()?.url
    }

    mutating func drawCandidate() -> PinCandidate? {
        guard let index = pins.indices.randomElement() else { return nil }
        let pin = pins.remove(at: index)
        seen.append(pin.key)
        if seen.count > Self.historyLimit { seen.removeFirst() }
        return pin.candidate
    }

    // Drop a failed download from this batch. The next fresh page may supply
    // a working rendition, so don't record this as a displayed wallpaper.
    mutating func reject(_ url: URL) {
        guard let key = Pin(PinCandidate(url: url))?.key else { return }
        pins.removeAll { $0.key == key }
    }

    mutating func discardPending() { pins.removeAll() }
}
