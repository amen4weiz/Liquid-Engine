import AppKit
import Sparkle

// Linked into a disposable test bundle only. Do not start an update check.
@main
struct UpdateTests {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Updates.shared.start()
        let application = Updates.shared.menuItem("Check")
        let status = Updates.shared.menuItem("Check")
        guard let controller = application.target as? SPUStandardUpdaterController else {
            preconditionFailure("Missing Sparkle updater")
        }
        precondition(application !== status && status.target === controller)
        precondition(application.action == #selector(SPUStandardUpdaterController.checkForUpdates(_:)))
        precondition(!controller.updater.automaticallyChecksForUpdates)
        precondition(!controller.updater.automaticallyDownloadsUpdates)
        precondition(controller.updater.feedURL?.absoluteString == Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)
    }
}
