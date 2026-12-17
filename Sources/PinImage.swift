import Foundation
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

enum PinImage {
    static let maxBytes = 32 * 1024 * 1024
    static let folder = URL.applicationSupportDirectory.appending(path: "Liquid Engine/Pinterest", directoryHint: .isDirectory)

    enum Problem: LocalizedError {
        case format, size, source, save, interrupted
        var errorDescription: String? {
            switch self {
            case .format: L("Выберите пин с обычным фото. Видео, анимация и повреждённые изображения не поддерживаются.")
            case .size: L("Изображение слишком большое. Лимит — 32 МБ и 36 мегапикселей.")
            case .source: L("Можно загрузить только фото со страницы Pinterest.")
            case .save: L("Не удалось сохранить фото. Проверьте свободное место на диске.")
            case .interrupted: L("Не удалось скачать фото. Проверьте подключение и повторите попытку.")
            }
        }
    }

    static func https(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil &&
            (url.port == nil || url.port == 443)
    }

    static func site(_ url: URL?) -> Bool {
        guard https(url), let host = url?.host?.lowercased() else { return false }
        return host == "pinterest.com" || host.hasSuffix(".pinterest.com")
    }

    static func allowed(_ url: URL?, page: URL?) -> Bool {
        guard site(page), let url else { return false }
        if url.scheme == "blob" {
            guard let base = URL(string: String(url.absoluteString.dropFirst(5))) else { return false }
            return site(base) && page?.host?.lowercased() == base.host?.lowercased()
        }
        return site(url) || (https(url) && url.host?.lowercased() == "i.pinimg.com")
    }

    static func accepts(_ response: URLResponse) -> Bool {
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return false }
        switch response.mimeType?.lowercased() {
        case "image/jpeg", "image/jpg", "image/png", "image/webp", "image/avif", "image/heic", "image/gif", "application/octet-stream":
            return true
        default: return false
        }
    }

    // Treat MIME types and suggested filenames as hints only. Decode the full
    // raster off the main actor before admitting it to the wallpaper library.
    static func save(_ input: URL, in directory: URL) throws -> URL {
        var incoming = input
        incoming.removeAllCachedResourceValues()
        let info = try incoming.resourceValues(forKeys: [.fileResourceTypeKey, .fileSizeKey])
        guard info.fileResourceType == .regular, let count = info.fileSize, count > 0 else { throw Problem.format }
        guard count <= maxBytes else { throw Problem.size }
        let handle = try FileHandle(forReadingFrom: incoming)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: maxBytes + 1), bytes.count == count,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let id = CGImageSourceGetType(source) as String?,
              let type = UTType(id),
              [UTType.jpeg, .png, .webP, .heic, UTType(filenameExtension: "avif"), .gif].contains(type),
              let ext = type.preferredFilenameExtension, CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw Problem.format }
        guard (1...16384).contains(w), (1...16384).contains(h), w*h <= 36_000_000 else { throw Problem.size }
        try Task.checkCancellation()
        guard CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Problem.format }
        let key = SHA256.hash(data: bytes).prefix(12).map { String(format: "%02x", $0) }.joined()
        let url = directory.appendingPathComponent("Pinterest · " + key).appendingPathExtension(ext)
        try Task.checkCancellation()
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try directory.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType == .directory
        else { throw Problem.save }
        if fm.fileExists(atPath: url.path) {
            guard try url.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType == .regular,
                  fm.contentsEqual(atPath: url.path, andPath: incoming.path) else { throw Problem.save }
            return url
        }
        let staged = directory.appendingPathComponent(".pin-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staged) }
        try bytes.write(to: staged, options: .withoutOverwriting)
        try Task.checkCancellation()
        try fm.moveItem(at: staged, to: url)
        return url
    }
}
