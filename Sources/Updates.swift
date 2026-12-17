#if canImport(Sparkle)
import AppKit
import Sparkle

// Keep a single controller alive when the library window is closed. Automatic
// checks and downloads default to off in Info.plist.
@MainActor
final class Updates {
    static let shared = Updates()
    private init() {}

    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    func start() {
        _ = controller
    }

    func menuItem(_ title: String) -> NSMenuItem {
        // Sparkle handles menu validation, progress, confirmation, installation
        // and relaunch. Separate menus need separate items with the same target.
        let item = NSMenuItem(title: title, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                              keyEquivalent: "")
        item.target = controller
        return item
    }

    func check() {
        guard controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }
}
#else
// The isolated model tests link no third-party frameworks or update helpers.
import AppKit

@MainActor
final class Updates {
    static let shared = Updates()
    private init() {}
    func start() {}
    func menuItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
    func check() {}
}
#endif
