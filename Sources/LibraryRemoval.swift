import Foundation

/// A download belongs to Liquid Engine only if it lives in the application's
/// own library. Tags and workshop IDs from imported manifests are untrusted.
struct LibraryRemoval: Identifiable, Sendable {
    let item: Wallpaper
    let target: URL?
    var id: String { item.id }

    init?(_ item: Wallpaper) {
        guard !item.isBuiltin else { return nil }
        self.item = item
        let file = item.url.standardizedFileURL
        let workshop = WorkshopDownload.library.standardizedFileURL
        let pins = LibraryModel.pinFolder.standardizedFileURL
        let prefix = workshop.path + "/"
        if file.isFileURL, file.path.hasPrefix(prefix),
           let folder = file.path.dropFirst(prefix.count).split(separator: "/").first,
           let number = UInt64(folder), number > 0, String(number) == folder,
           file.path.hasPrefix(prefix + folder + "/") {
            target = workshop.appendingPathComponent(String(folder), isDirectory: true)
        } else if file.isFileURL, file.deletingLastPathComponent().path == pins.path,
                  item.kind == .image, file.lastPathComponent.hasPrefix("Pinterest · ") {
            target = file
        } else {
            target = nil
        }
    }

    var action: String { target == nil ? L("Убрать из библиотеки") : L("Удалить") }
    var question: String { target == nil ? L("Убрать обои из библиотеки?") : L("Удалить обои?") }

    func contains(_ path: String) -> Bool {
        guard let target else { return path == item.id }
        return path == target.path || path.hasPrefix(target.path + "/")
    }

    func message(current: Wallpaper?, items: [Wallpaper]) -> String {
        let title = L("«") + String(item.title.prefix(90)) + L("»")
        var message: String
        if let target {
            if target.hasDirectoryPath {
                let count = items.filter { contains($0.id) }.count
                message = L("Папка проекта ") + title + L(" будет перемещена в Корзину.")
                if count > 1 { message += L(" Обоев в папке — ") + String(count) + "." }
                message += L(" Подписки и избранное Steam сохранятся.")
            } else {
                message = L("Файл ") + title + L(" будет перемещён в Корзину.")
            }
        } else {
            message = L("Обои ") + title + L(" будут скрыты. Файлы останутся на диске.")
        }
        if let current, contains(current.id) { message += L(" На экран вернутся системные обои.") }
        return message
    }

    func moveToTrash(using trash: (URL) throws -> Void) throws {
        guard let target else { return }
        // Check fresh filesystem metadata at confirmation time. In particular,
        // never follow a replaced app directory into an external Steam library.
        let parent = target.deletingLastPathComponent()
        let root = WorkshopDownload.base.deletingLastPathComponent().resolvingSymlinksInPath()
        let expected = root.appendingPathComponent("Liquid Engine").appendingPathComponent(parent.lastPathComponent)
        let file = URL(fileURLWithPath: target.path)
        guard parent.resolvingSymlinksInPath().path == expected.path,
              try file.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType ==
                (target.hasDirectoryPath ? .directory : .regular) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try trash(file)
    }
}
