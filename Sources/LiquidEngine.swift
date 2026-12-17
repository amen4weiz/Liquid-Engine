import SwiftUI
import AppKit

@main @MainActor
struct LiquidEngine {
    static func main() {
        let app = NSApplication.shared
        if let identifier = Bundle.main.bundleIdentifier,
           let prior = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first(where: {
               $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
           }) {
            if let url = prior.bundleURL { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
            return
        }
        let delegate = Coordinator()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class Coordinator: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let model = LibraryModel()
    private var window: NSWindow?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        WorkshopDownload.removeInterruptedJobs()
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "mountain.2.fill", accessibilityDescription: "Liquid Engine")
        status.button?.toolTip = "Liquid Engine"
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        statusItem = status
        Updates.shared.start()
        installMenus()
        model.pinMenu.openLibrary = { [weak self] in self?.openLibrary() }
        model.start()
        openLibrary()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openLibrary()
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) { model.icons.refresh() }
    private func confirmClosingEditor() -> Bool {
        guard let item = model.editing, model.activeDocument?.dirty == true else { return true }
        let alert = NSAlert()
        alert.messageText = L("Закрыть без сохранения?")
        alert.informativeText = L("В оформлении «{0}» есть несохранённые изменения.", item.title.prefix(90))
        alert.addButton(withTitle: L("Продолжить редактирование")).keyEquivalent = "\r"
        alert.addButton(withTitle: L("Не сохранять")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.dismissWorkshopDetail() { return false }
        return confirmClosingEditor()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmClosingEditor() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        model.account.cancel()
        model.suspendUI()
        model.pinRotation.suspend()
        model.pinMenu.reset()
        model.download.cancel()
        model.desktop.stop()
    }
    func windowWillClose(_ notification: Notification) {
        window = nil
        model.suspendUI()
        NSApp.setActivationPolicy(.accessory)
    }
    @objc func openLibrary() {
        if window == nil {
            let win = LibraryWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 685),
                               styleMask: [.titled,.resizable,.closable,.miniaturizable,.fullSizeContentView],
                               backing: .buffered, defer: false)
            win.model = model
            win.title = "Liquid Engine"
            win.appearance = NSAppearance(named: .darkAqua)
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            // Let AppKit inset the native controls and the sharing indicator
            // together. The empty transparent toolbar passes clicks to SwiftUI.
            win.toolbarStyle = .unified
            win.toolbar = NSToolbar(identifier: "LiquidEngineLibraryToolbar")
            win.titlebarSeparatorStyle = .none
            win.isReleasedWhenClosed = false
            win.isMovableByWindowBackground = true
            win.backgroundColor = NSColor(canvas)
            win.minSize = NSSize(width: 900, height: 600)
            let hosting = NSHostingView(rootView: LibraryView(model: model).ignoresSafeArea())
            hosting.sizingOptions = []
            win.contentView = hosting
            win.center()
            win.setFrameAutosaveName("LiquidEngineLibrary")
            win.delegate = self
            window = win
        }
        NSApp.setActivationPolicy(.regular)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    @objc private func nextPin() { model.pinRotation.advance(model) }
    @objc private func stopPins() { model.pinRotation.stop() }
    @objc private func nextWallpaper() { model.nextWallpaper() }
    @objc private func toggleRotation() { model.toggleRotation() }
    @objc private func pause() { model.togglePause() }
    @objc private func stop() { model.stop() }
    @objc private func powerToggle() { model.power.pauseOnBattery.toggle() }
    @objc private func options() { model.tab = .settings; openLibrary() }
    @objc private func browse() { model.tab = .workshop; openLibrary() }
    @objc private func add() { openLibrary(); model.chooseFiles() }
    @objc private func quit() { NSApp.terminate(nil) }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let current = model.current {
            menu.addItem(withTitle: String(current.title.prefix(45)), action: nil, keyEquivalent: "")
            menu.addItem(withTitle: model.status, action: nil, keyEquivalent: "")
            model.pinMenu.addItems(to: menu, for: current)
            if model.animates || model.pinRotation.enabled {
                let label = model.power.canPlayOnce ? L("Запустить от батареи один раз") : model.playbackHelp
                menu.addItem(action(label, model.playbackSymbol == "gearshape" ? #selector(options) : #selector(pause)))
            }
            menu.addItem(action(L("Вернуть системные обои"), #selector(stop)))
            menu.addItem(.separator())
        }
        if model.pinRotation.enabled {
            if model.canRotatePins && !model.pinRotation.busy {
                menu.addItem(action(L("Следующее фото Pinterest"), #selector(nextPin)))
            }
            menu.addItem(action(L("Остановить смену Pinterest"), #selector(stopPins)))
            menu.addItem(.separator())
        } else if model.playlist.ordered(model.items).count > 1 {
            menu.addItem(action(L("Следующие обои"), #selector(nextWallpaper)))
            menu.addItem(action(model.playlist.enabled ? L("Остановить смену") : L("Запустить плейлист"), #selector(toggleRotation)))
            menu.addItem(.separator())
        }
        let battery = action(L("Пауза от батареи"), #selector(powerToggle))
        battery.state = model.power.pauseOnBattery ? .on : .off
        menu.addItem(battery)
        menu.addItem(.separator())
        menu.addItem(action(L("Открыть Liquid Engine"), #selector(openLibrary)))
        menu.addItem(action(L("Мастерская Steam…"), #selector(browse)))
        menu.addItem(action(L("Настройки…"), #selector(options), key: ","))
        menu.addItem(Updates.shared.menuItem(L("Проверить обновления…")))
        menu.addItem(.separator())
        menu.addItem(action(L("Выйти из Liquid Engine"), #selector(quit), key: "q"))
    }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let submenu = NSMenu(title: title)
            let item = NSMenuItem()
            item.submenu = submenu
            bar.addItem(item)
            return submenu
        }
        let app = menu("Liquid Engine")
        app.addItem(Updates.shared.menuItem(L("Проверить обновления…")))
        app.addItem(action(L("Настройки…"), #selector(options), key: ","))
        app.addItem(.separator())
        app.addItem(action(L("Выйти из Liquid Engine"), #selector(quit), key: "q"))
        let file = menu(L("Файл"))
        file.addItem(action(L("Добавить обои…"), #selector(add), key: "o"))
        file.addItem(action(L("Мастерская Steam"), #selector(browse), key: "b"))
        file.addItem(withTitle: L("Закрыть окно"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu(L("Правка"))
        edit.addItem(withTitle: L("Отменить действие"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("Вырезать"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Копировать"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Вставить"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Выбрать всё"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = menu(L("Вид"))
        let full = view.addItem(withTitle: L("На весь экран"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.control, .command]
        NSApp.mainMenu = bar
    }
}
