import Foundation
import Observation
import Darwin

/// Only the five most recently installed automatic wallpapers belong here.
/// Manual Pinterest imports live in a separate, permanent library.
@MainActor @Observable
final class PinHistory {
    let folder: URL
    private(set) var recent = [URL]()
    private let limit = 5
    private var index: URL { folder.appendingPathComponent(".order.json") }

    // The order file is replaced only after installing a photo. Its timestamp
    // also lets older installations restore their first pending interval.
    var lastChange: Date? {
        guard !recent.isEmpty, regularFile(index, limit: 4096) else { return nil }
        return try? index.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Liquid Engine/PinRotation",
                                                                  directoryHint: .isDirectory)) {
        self.folder = folder.standardizedFileURL
        guard safeFolder, let files = try? FileManager.default.contentsOfDirectory(atPath: self.folder.path) else { return }
        let photos = files.map { self.folder.appendingPathComponent($0) }.filter(isPhoto)
        // A transfer can finish just before the app exits. Restore the last
        // successful commit before considering any extra file for removal.
        if let order = savedOrder() {
            recent = order.compactMap { name in photos.first { $0.lastPathComponent == name } }
        } else {
            // Recover a missing or damaged index from local files only.
            func modified(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
            recent = Array(photos.sorted { modified($0) > modified($1) }.prefix(limit))
            guard !recent.isEmpty, saveOrder(recent) else { return }
        }
        for photo in photos where !recent.contains(photo) { discard(photo) }
    }

    func contains(_ url: URL) -> Bool {
        recent.contains(where: { $0.path == url.path }) && safeFolder && isPhoto(url)
    }

    func commit(_ final: URL) {
        guard safeFolder, isPhoto(final) else { return }
        let ordered = [final] + recent.filter { $0.path != final.path && isPhoto($0) }
        let kept = Array(ordered.prefix(limit))
        // Replace the small index atomically before dropping the oldest photo.
        guard saveOrder(kept) else { return }
        recent = kept
        for photo in ordered.dropFirst(limit) { discard(photo) }
    }

    func discard(_ final: URL) {
        guard !recent.contains(where: { $0.path == final.path }), safeFolder, isPhoto(final) else { return }
        // Never perform a recursive removal, even if an entry changes type.
        let directory = open(folder.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { return }
        defer { close(directory) }
        unlinkat(directory, final.lastPathComponent, 0)
    }

    private var safeFolder: Bool {
        folder.isFileURL && folder.path != PinImage.folder.standardizedFileURL.path &&
            folder.resolvingSymlinksInPath().path == folder.path &&
            (try? FileManager.default.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeDirectory
    }

    private func validName(_ name: String) -> Bool {
        name.wholeMatch(of: #/Pinterest · [0-9a-f]{24}\.(jpg|jpeg|png|webp|heic|gif|avif)/#) != nil
    }

    private func isPhoto(_ url: URL) -> Bool {
        url.isFileURL && url.deletingLastPathComponent().path == folder.path &&
            validName(url.lastPathComponent) && regularFile(url, limit: PinImage.maxBytes)
    }

    private func regularFile(_ url: URL, limit: Int) -> Bool {
        var metadata = stat()
        return lstat(url.path, &metadata) == 0 && metadata.st_mode & S_IFMT == S_IFREG &&
            metadata.st_size > 0 && metadata.st_size <= limit
    }

    private func savedOrder() -> [String]? {
        guard regularFile(index, limit: 4096), let bytes = try? Data(contentsOf: index),
              let names = try? JSONDecoder().decode([String].self, from: bytes),
              (1...limit).contains(names.count), Set(names).count == names.count, names.allSatisfy(validName)
        else { return nil }
        return names
    }

    private func saveOrder(_ urls: [URL]) -> Bool {
        var metadata = stat()
        guard lstat(index.path, &metadata) == 0 ? metadata.st_mode & S_IFMT == S_IFREG : errno == ENOENT else {
            return false
        }
        do {
            try JSONEncoder().encode(urls.map(\.lastPathComponent)).write(to: index, options: .atomic)
            return true
        } catch { return false }
    }
}

/// Keep only a validated pin number on each imported file. The association
/// follows the file through restarts and disappears with the five-photo cache.
enum PinOrigin {
    private static let key = "local.liquidengine.pinterest-id"

    static func write(_ pinID: String, to file: URL) {
        guard file.isFileURL, let value = PinCandidate(url: file, pinID: pinID).pinID,
              (try? file.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType) == .regular else { return }
        // On filesystems without extended attributes, local saving still works.
        _ = value.withCString { setxattr(file.path, key, $0, value.utf8.count, 0, XATTR_NOFOLLOW) }
    }

    static func read(_ file: URL) -> String? {
        guard file.isFileURL else { return nil }
        var bytes = [UInt8](repeating: 0, count: 24)
        let count = getxattr(file.path, key, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        guard count > 0 else { return nil }
        return PinCandidate(url: file, pinID: String(decoding: bytes.prefix(count), as: UTF8.self)).pinID
    }
}
