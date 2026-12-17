import AppKit

extension AppTests {
    @MainActor static func libraryRemoval() async throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = Bundle.main
        guard let domain = bundle.bundleIdentifier, domain.hasPrefix("local.liquidengine.qa."),
              let home = env["CFFIXED_USER_HOME"], env["HOME"] == home,
              bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("private").path == home,
              WorkshopDownload.library.path.hasPrefix(home + "/"), LibraryModel.pinFolder.path.hasPrefix(home + "/"),
              bundle.url(forAuxiliaryExecutable: "DepotDownloader") == nil,
              let sample = bundle.url(forResource: "dusk", withExtension: "jpg") else {
            preconditionFailure("Use the disposable integration bundle from test.sh --app")
        }
        let prefs = UserDefaults.standard
        let saved = prefs.persistentDomain(forName: domain) ?? [:]
        prefs.removePersistentDomain(forName: domain)
        defer { prefs.setPersistentDomain(saved, forName: domain) }

        let fm = FileManager.default
        let sandbox = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: sandbox) }
        try fm.createDirectory(at: WorkshopDownload.library, withIntermediateDirectories: true)
        func project(_ id: String) throws -> URL {
            let folder = WorkshopDownload.library.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try fm.createDirectory(at: folder.appendingPathComponent("media"), withIntermediateDirectories: false)
            try Data(#"{"type":"video","file":"media/loop.mp4"}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
            try Data().write(to: folder.appendingPathComponent("media/loop.mp4"))
            return folder
        }
        let id = String(UInt64.random(in: 5_000_000_000...9_999_999_999))
        let folder = try project(id)
        let neighboring = try project(id + "1")
        defer { try? fm.removeItem(at: folder); try? fm.removeItem(at: neighboring) }
        let photo = try PinImage.save(sample, in: LibraryModel.pinFolder)
        // Simulate an external Steam project with a numeric folder and multiple
        // media files. Neither the folder nor its contents belong to the app.
        let external = sandbox.appendingPathComponent("431960/123", isDirectory: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        let source = external.appendingPathComponent("first.mp4")
        let sibling = external.appendingPathComponent("second.mp4")
        try Data().write(to: source)
        try Data().write(to: sibling)
        func settle(_ model: LibraryModel) async throws {
            for _ in 0..<300 {
                if !model.importing && !model.updating {
                    precondition(model.error == nil, model.error ?? "")
                    return
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            preconditionFailure("Library scan timed out")
        }

        let model = LibraryModel()
        defer { model.stop() }
        precondition(LibraryRemoval(model.items[0]) == nil)
        model.add([external])
        try await settle(model)
        let item = model.installed[id]!
        let other = model.installed[id + "1"]!
        let removal = LibraryRemoval(item)!
        precondition(removal.target?.path == folder.path)
        let effects = WallpaperEffects(brightness: 0.1)
        model.save(effects, for: item)
        model.save(effects, for: other)
        model.playlist.ids = [item.id, other.id]
        model.selectedID = item.id
        // Simulate an installed wallpaper without creating a desktop surface.
        model.current = item
        model.currentKind = item.kind
        prefs.set(item.id, forKey: "current")
        await model.remove(removal, trash: { url in
            precondition(url.path == folder.path)
            throw CocoaError(.fileWriteNoPermission)
        })
        precondition(model.error != nil && model.current == item && model.selectedID == item.id)
        precondition(model.installed[id] == item && prefs.string(forKey: "current") == item.id)
        precondition(model.playlist.ids == [item.id, other.id] && model.presets[item.id] == effects)
        precondition(fm.fileExists(atPath: item.url.path))
        model.error = nil

        let archived = sandbox.appendingPathComponent("removed", isDirectory: true)
        await model.remove(removal, trash: { url in
            precondition(url.path == folder.path)
            try FileManager.default.moveItem(at: url, to: archived)
        })
        try await settle(model)
        precondition(fm.fileExists(atPath: archived.appendingPathComponent("media/loop.mp4").path))
        precondition(model.current == nil && model.currentKind == nil && prefs.string(forKey: "current") == nil)
        precondition(model.selectedID != item.id && model.installed[id] == nil && model.installed[id + "1"] == other)
        precondition(model.playlist.ids == [other.id] && model.presets[item.id] == nil && model.presets[other.id] == effects)
        model.reload()
        try await settle(model)
        precondition(!model.items.contains(item) && model.items.contains(other) && fm.fileExists(atPath: other.url.path))

        let pin = model.items.first { $0.url.path == photo.path }!
        let pinRemoval = LibraryRemoval(pin)!
        precondition(pinRemoval.target?.path == photo.path)
        model.current = other
        model.currentKind = other.kind
        model.selectedID = other.id
        await model.remove(pinRemoval, trash: { url in
            precondition(url.path == photo.path)
            try FileManager.default.moveItem(at: url, to: sandbox.appendingPathComponent("removed.jpg"))
        })
        try await settle(model)
        precondition(!model.items.contains(pin) && !fm.fileExists(atPath: photo.path))
        precondition(model.current == other && model.selectedID == other.id)
        model.stop()

        let imported = model.items.first { $0.url.path == source.path }!
        let hide = LibraryRemoval(imported)!
        precondition(imported.workshopID == "123" && hide.target == nil)
        await model.remove(hide, trash: { _ in preconditionFailure("External file sent to Trash") })
        try await settle(model)
        precondition(!model.items.contains(imported) && model.items.contains { $0.url.path == sibling.path })
        precondition(fm.fileExists(atPath: source.path) && fm.fileExists(atPath: sibling.path))
        let restored = LibraryModel()
        restored.reload()
        try await settle(restored)
        precondition(restored.items.contains(other) && !restored.items.contains(item) && !restored.items.contains(pin))
        precondition(restored.presets[item.id] == nil && restored.presets[other.id] == effects && restored.playlist.ids == [other.id])
        precondition(!restored.items.contains(imported) && restored.items.contains { $0.url.path == sibling.path })
        restored.add([source])
        try await settle(restored)
        precondition(restored.items.contains(imported) && restored.selectedID == imported.id)
        print("Library removal passed. Trash failure, project, pin, playlist, presets, external files, reload and re-import.")
    }
}
