import Foundation

// Shared only by the two local binaries. MCP never takes an input or output
// filename from a client. Drafts are inert JSON until opened in the editor.
enum StudioInbox {
    static let maxBytes = 256 * 1024
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Liquid Engine/Studio/Inbox", isDirectory: true)
    }
    static func path(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString + ".json", isDirectory: false)
    }
    struct Entry: Identifiable, Sendable {
        let id: UUID
        let date: Date
        let name: String
    }
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ value: String) { errorDescription = value }
    }

    @MainActor static func submit(_ data: Data) throws -> UUID {
        guard data.count <= maxBytes else { throw Failure(L("Оформление больше 256 КиБ.")) }
        _ = try StudioRecipe.decode(data)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Failure(L("Папка для оформления недоступна."))
        }
        let count = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.count
        guard count < 500 else { throw Failure(L("Входящие заполнены. Удалите ненужные черновики в редакторе.")) }
        let id = UUID()
        try data.write(to: path(id), options: [.withoutOverwriting])
        return id
    }

    static func read(_ file: URL) throws -> Data {
        guard file.isFileURL, let info = try? file.resourceValues(forKeys: [.fileResourceTypeKey, .fileSizeKey]),
              info.fileResourceType == .regular, (info.fileSize ?? .max) <= maxBytes else {
            throw Failure(L("Нужен файл JSON размером до 256 КиБ."))
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else {
            throw Failure(L("Файл пуст или слишком велик."))
        }
        return data
    }

    static func entries() throws -> [Entry] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) { return [] }
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                               options: [.skipsHiddenFiles])
        return files.compactMap { file -> Entry? in
            guard file.pathExtension == "json",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let data = try? read(file), let decoded = try? JSONSerialization.jsonObject(with: data) as? [String:Any]
            else { return nil }
            let title = decoded["name"] as? String ?? L("Новое оформление")
            let time = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return Entry(id: id, date: time, name: String(title.prefix(80)))
        }.sorted { $0.date > $1.date }
    }
}
