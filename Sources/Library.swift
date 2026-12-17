import Foundation

enum WallpaperKind: String, Codable, Sendable {
    case video, web, image, scene, application, unknown
}

struct Wallpaper: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let kind: WallpaperKind
    let url: URL
    let preview: URL?
    let workshopID: String?
    let issue: String?
}

enum LibraryScanner {
    private static let fm = FileManager.default
    private static let projects = ["myprojects", "defaultprojects", "backup", "431960"]

    static func steamRoots() -> [URL] {
        let home = fm.homeDirectoryForCurrentUser
        return steamRoots(in: home.appendingPathComponent("Library/Application Support/Steam"))
    }

    // Only the user's Steam configuration can add external library locations.
    // A project or imported folder cannot point this scanner at other volumes.
    static func steamRoots(in steam: URL) -> [URL] {
        var libraries = [steam]
        if let config = child("steamapps/libraryfolders.vdf", in: steam),
           let data = smallFile(config), let vdf = String(data: data, encoding: .utf8) {
            // Modern "path" entries and older numbered library entries.
            for match in vdf.matches(of: #/"(?i:path|[0-9]+)"\s*"([^"\r\n]+)"/#) {
                let path = String(match.1).replacingOccurrences(of: #"\\"#, with: "\\")
                guard path.hasPrefix("/"), !path.contains("\0") else { continue }
                libraries.append(URL(fileURLWithPath: path, isDirectory: true))
            }
        }
        var seen = Set<String>()
        return libraries.flatMap { library -> [URL] in
            guard let apps = child("steamapps", in: library, directory: true) else { return [] }
            return steamFolders(apps)
        }.filter { seen.insert($0.path).inserted }
    }

    private static func steamFolders(_ apps: URL) -> [URL] {
        var paths = ["workshop/content/431960"]
        paths += projects.map { "common/wallpaper_engine/projects/" + $0 }
        return paths.compactMap { child($0, in: apps, directory: true) }
    }

    static func canonicalPath(_ url: URL) -> String? {
        guard url.isFileURL, let path = realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    // Workshop moves an entire project into the library when its download
    // completes. The media inside it can be much older than the project.
    static func recentFirst(_ items: [Wallpaper], workshopRoots: [URL], pinFolder: URL) -> [Wallpaper] {
        guard items.count > 1 else { return items }
        let roots = workshopRoots.compactMap(canonicalPath).map { $0 + "/" }
        let pins = (canonicalPath(pinFolder) ?? pinFolder.path) + "/"
        func source(_ file: URL) -> URL {
            let path = file.path
            guard !path.hasPrefix(pins),
                  let root = roots.first(where: { path.hasPrefix($0) }),
                  let end = path.dropFirst(root.count).firstIndex(of: "/") else { return file }
            return URL(fileURLWithPath: String(path[..<end]), isDirectory: true)
        }

        var dates = [URL: Date]()
        var dated = [(item: Wallpaper, date: Date)]()
        dated.reserveCapacity(items.count)
        for item in items {
            guard !Task.isCancelled else { return [] }
            let url = source(item.url)
            let date: Date
            if let cached = dates[url] {
                date = cached
            } else {
                let info = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey])
                date = info?.addedToDirectoryDate ?? info?.creationDate ?? info?.contentModificationDate ?? .distantPast
                dates[url] = date
            }
            dated.append((item, date))
        }
        // Swift's stable sort preserves scan's title and ID order for ties.
        dated.sort { $0.date > $1.date }
        return dated.map(\.item)
    }

    static func scan(roots: [URL]) -> [Wallpaper] {
        var visited = Set<String>()
        var items = [String: Wallpaper]()

        func visit(_ folder: URL, depth: Int) {
            guard !Task.isCancelled, visited.insert(folder.path).inserted else { return }
            let name = folder.lastPathComponent.lowercased()
            if depth > 0, let apps = child("steamapps", in: folder, directory: true) {
                for root in steamFolders(apps) { visit(root, depth: 1) }
                return
            }
            if name == "steamapps" {
                for root in steamFolders(folder) { visit(root, depth: 1) }
                return
            }
            let special: [String]
            switch name {
            case "workshop": special = ["content/431960"]
            case "content": special = ["431960"]
            case "common": special = projects.map { "wallpaper_engine/projects/" + $0 }
            case "wallpaper_engine": special = projects.map { "projects/" + $0 }
            case "projects": special = projects
            default: special = []
            }
            let known = special.compactMap { child($0, in: folder, directory: true) }
            if !known.isEmpty || ["workshop", "common", "wallpaper_engine"].contains(name)
                || (name == "content" && folder.deletingLastPathComponent().lastPathComponent.lowercased() == "workshop") {
                for root in known { visit(root, depth: 1) }
                return
            }

            // Do not crawl an arbitrary user folder recursively. A library contains
            // standalone files and one level of project folders, each self-contained.
            let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileResourceTypeKey],
                                                      options: [.skipsHiddenFiles])) ?? []
            if let json = named("project.json", in: entries) {
                let entry = project(folder, manifest: json, files: entries)
                items[entry.id] = entry
                return
            }
            if let main = named("scene.pkg", in: entries) ?? named("scene.json", in: entries) ?? named("index.html", in: entries) {
                items[main.path] = standalone(main, folder: folder, preview: defaultPreview(entries))
                return
            }
            for entry in entries {
                guard !Task.isCancelled else { return }
                switch type(entry) {
                case .directory where depth > 0:
                    if !entry.pathExtension.isEmpty && (try? entry.resourceValues(forKeys: [.isPackageKey]).isPackage) == true { continue }
                    visit(entry, depth: depth - 1)
                case .regular where kind(entry) != .unknown:
                    if kind(entry) != .application && entry.deletingPathExtension().lastPathComponent.lowercased() != "preview"
                        && items[entry.path] == nil {
                        items[entry.path] = standalone(entry)
                    }
                default: break
                }
            }
        }

        for path in roots where path.isFileURL && !Task.isCancelled {
            guard type(path) != .symbolicLink else { continue }
            guard let canonical = canonicalPath(path) else { continue }
            let url = URL(fileURLWithPath: canonical)
            switch type(url) {
            case .directory: visit(url, depth: 1)
            case .regular:
                if url.lastPathComponent.lowercased() == "project.json" {
                    visit(url.deletingLastPathComponent(), depth: 0)
                } else if kind(url) != .unknown && kind(url) != .application && items[url.path] == nil {
                    items[url.path] = standalone(url)
                }
            default: break
            }
        }

        return items.values.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func project(_ folder: URL, manifest: URL, files: [URL]) -> Wallpaper {
        let metadata = smallFile(manifest).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let title = (metadata?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = (metadata?["workshopid"] as? String) ?? (metadata?["workshopid"] as? NSNumber)?.stringValue
        let workshopID = digits(id) ?? digits(folder.lastPathComponent)
        let preview = (metadata?["preview"] as? String).flatMap { child($0, in: folder) }
            .flatMap { kind($0) == .image ? $0 : nil } ?? defaultPreview(files)
        let declared = (metadata?["type"] as? String)?.lowercased() ?? ""
        let file = (metadata?["file"] as? String) ?? ""
        var target = child(file, in: folder)
        var format = WallpaperKind(rawValue: declared) ?? .unknown
        if format == .unknown, let target { format = kind(target) }
        if format == .scene || (declared.isEmpty && target == nil && file.isEmpty) {
            // Published scenes usually reference scene.json inside scene.pkg.
            if let scene = named("scene.pkg", in: files) ?? named("scene.json", in: files) {
                target = scene
                format = .scene
            }
        }
        if file.isEmpty && target == nil {
            if format == .web || format == .unknown { target = named("index.html", in: files) }
            if target == nil && (format == .video || format == .unknown) {
                target = files.filter { kind($0) == .video && type($0) == .regular }.min { $0.path < $1.path }
            }
            if let target { format = kind(target) }
        }
        let issue: String?
        if metadata == nil { issue = L("Не удалось прочитать project.json") }
        else if format == .application || target.map(kind) == .application {
            format = .application
            issue = L("Обои-программы Windows не поддерживаются")
        } else if target == nil { issue = L("Файл обоев отсутствует или находится вне папки проекта") }
        else if format == .unknown || target.map(kind) != format { issue = L("Формат файла не поддерживается") }
        else { issue = nil }
        let url = issue == nil ? (target ?? manifest) : manifest
        return Wallpaper(id: url.path, title: title.isEmpty ? folder.lastPathComponent : title, kind: format,
                         url: url, preview: preview, workshopID: workshopID, issue: issue)
    }

    private static func standalone(_ file: URL, folder: URL? = nil, preview: URL? = nil) -> Wallpaper {
        var title = folder?.lastPathComponent ?? file.deletingPathExtension().lastPathComponent
        if title.hasPrefix("Pinterest · "), file.deletingLastPathComponent().lastPathComponent == "Pinterest",
           let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate {
            let format = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLanguage.locale)
            title = "Pinterest · " + date.formatted(format)
        }
        return Wallpaper(id: file.path, title: title, kind: kind(file), url: file,
                         preview: preview ?? (kind(file) == .image ? file : nil),
                         workshopID: digits(file.deletingLastPathComponent().lastPathComponent), issue: nil)
    }

    private static func kind(_ url: URL) -> WallpaperKind {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mov", "webm", "mkv": return .video
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "tiff", "bmp": return .image
        case "html", "htm": return .web
        case "exe", "scr", "bat", "cmd", "com": return .application
        case "pkg" where url.lastPathComponent.lowercased() == "scene.pkg": return .scene
        case "json" where url.lastPathComponent.lowercased() == "scene.json": return .scene
        default: return .unknown
        }
    }

    private static func digits(_ text: String?) -> String? {
        guard let text, let number = UInt64(text), number > 0 else { return nil }
        return String(number)
    }

    private static func type(_ url: URL) -> URLFileResourceType? {
        try? url.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType
    }

    private static func named(_ name: String, in files: [URL]) -> URL? {
        files.first { $0.lastPathComponent.lowercased() == name && type($0) == .regular }
    }

    private static func defaultPreview(_ files: [URL]) -> URL? {
        files.first { $0.deletingPathExtension().lastPathComponent.lowercased() == "preview"
            && kind($0) == .image && type($0) == .regular }
    }

    // Accept Windows separators, never Windows drive letters, parent traversal
    // or symbolic links (including links in intermediate path components).
    private static func child(_ relative: String, in folder: URL, directory: Bool = false) -> URL? {
        let path = relative.replacingOccurrences(of: "\\", with: "/")
        guard !path.hasPrefix("/"), !path.contains(":"), !path.contains("\0") else { return nil }
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard !parts.isEmpty, parts.count <= 64, !parts.contains("..") else { return nil }
        var current = folder
        for (index, part) in parts.enumerated() {
            let expected: URLFileResourceType = index == parts.count - 1 && !directory ? .regular : .directory
            let candidate = current.appendingPathComponent(String(part), isDirectory: expected == .directory)
            if type(candidate) == expected {
                current = candidate
            } else {
                // A Windows project may have mismatched casing on a case-sensitive disk.
                guard !directory, let entries = try? fm.contentsOfDirectory(at: current, includingPropertiesForKeys: [.fileResourceTypeKey]),
                      let match = entries.first(where: { $0.lastPathComponent.caseInsensitiveCompare(String(part)) == .orderedSame && type($0) == expected })
                else { return nil }
                current = match
            }
        }
        return current
    }

    private static func smallFile(_ file: URL) -> Data? {
        let limit = 4 * 1024 * 1024
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }
}
