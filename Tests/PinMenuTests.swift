import AppKit

extension AppTests {
    @MainActor static func pinMenu() async throws {
        let prefs = UserDefaults.standard
        let saved = prefs.object(forKey: "pinFullSize")
        prefs.removeObject(forKey: "pinFullSize")
        let model = LibraryModel()
        let history = model.pinRotation.history
        let library = LibraryModel.pinFolder
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              history.folder.path.hasPrefix(home + "/"), library.path.hasPrefix(home + "/"),
              Bundle.main.bundleIdentifier?.hasPrefix("local.liquidengine.qa.") == true else {
            preconditionFailure("Requires a disposable app home")
        }
        let before = try FileManager.default.contentsOfDirectory(atPath: library.path)
        defer {
            model.pinMenu.reset()
            try? FileManager.default.removeItem(at: history.folder)
            for item in model.items where item.url.deletingLastPathComponent().path == library.path &&
                !before.contains(item.url.lastPathComponent) { try? FileManager.default.removeItem(at: item.url) }
            prefs.set(saved, forKey: "pinFullSize")
        }
        func photo(_ name: String, _ id: String?) throws -> Wallpaper {
            let resource = Bundle.main.url(forResource: name, withExtension: "jpg")!
            let file = try PinImage.save(resource, in: history.folder)
            history.commit(file)
            if let id { PinOrigin.write(id, to: file) }
            return PinRotation.wallpaper(file)
        }
        func menu(_ item: Wallpaper) -> NSMenu {
            let menu = NSMenu()
            model.pinMenu.addItems(to: menu, for: item)
            return menu
        }
        func tap(_ item: NSMenuItem) {
            guard let action = item.action, NSApp.sendAction(action, to: item.target, from: item)
            else { preconditionFailure("Missing menu action") }
        }
        func settle(_ item: Wallpaper) async throws {
            for _ in 0..<200 {
                if menu(item).items.first?.title != "Сохранение…" { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw URLError(.timedOut)
        }

        let first = try photo("dusk", "123")
        let second = try photo("tide", "456")
        let legacy = try photo("orbit", nil)
        let initialItems = model.items.count
        model.current = first
        precondition(menu(model.items[0]).items.isEmpty)
        let original = menu(first)
        let fit = original.item(withTitle: "Full Size")!
        precondition(fit.state == .on && model.pinFullSize)
        tap(fit)
        precondition(!model.pinFullSize && !LibraryModel().pinFullSize)
        precondition(menu(second).item(withTitle: "Full Size")?.state == .off)
        tap(fit)
        precondition(model.pinFullSize && LibraryModel().pinFullSize)
        model.presets[second.id] = WallpaperEffects(framing: PhotoFraming(zoom: 1.5))
        precondition(menu(second).item(withTitle: "Full Size") == nil)
        model.presets[second.id] = nil

        var attempts = [String]()
        model.pinMenu.react = { _, pin in
            attempts.append(pin.pinID!)
            try await Task.sleep(for: .milliseconds(30))
            return pin.pinID == "123"
        }
        // The timer changes the wallpaper between opening the menu and tapping.
        model.current = second
        let heart = original.item(withTitle: "Нравится")!
        tap(heart)
        tap(heart)
        precondition(menu(first).items[0].action == nil)
        try await settle(first)
        precondition(attempts == ["123"] && model.current == second && model.items.count == initialItems + 1)
        let copy = model.items[0]
        precondition(copy.url.lastPathComponent == first.url.lastPathComponent && PinOrigin.read(copy.url) == "123")
        precondition(menu(copy).items[0].action == nil && menu(first).items[0].action == nil)
        precondition(history.recent == [legacy.url, second.url, first.url])
        tap(menu(second).items[0])
        try await settle(second)
        precondition(attempts == ["123", "456"] && menu(second).items[0].title == "Проверить в Pinterest…")
        precondition(model.items.count == initialItems + 2 && PinOrigin.read(model.items[0].url) == "456")
        precondition(menu(legacy).items[0].title == "Сохранить в библиотеку")
        tap(menu(legacy).items[0])
        try await settle(legacy)
        precondition(menu(legacy).items[0].title == "В библиотеке" && attempts == ["123", "456"])
        precondition(model.items.count == initialItems + 3 && model.error == nil)
        model.pinterest.onSignOut?()
        precondition(menu(first).items[0].action != nil)
        precondition(FileManager.default.fileExists(atPath: copy.url.path))
        print("Pin menu passed. Full Size persistence, editor priority, exact pin after rotation, fallback and local-only copies.")
    }
}
