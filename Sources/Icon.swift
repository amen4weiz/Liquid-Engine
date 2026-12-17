import AppKit
import Observation

@MainActor @Observable
final class IconStyle: NSObject {
    private(set) var image: NSImage?
    var choice = UserDefaults.standard.string(forKey: "iconOption") ?? "system" {
        didSet {
            UserDefaults.standard.set(choice, forKey: "iconOption")
            refresh()
        }
    }
    private var applied: String?
    private let keys = ["AppleIconAppearanceTheme","AppleInterfaceStyle"]
    override init() {
        super.init()
        for key in keys {
            UserDefaults.standard.addObserver(self, forKeyPath: key, options: [], context: nil)
        }
    }
    isolated deinit {
        for key in keys { UserDefaults.standard.removeObserver(self, forKeyPath: key) }
    }
    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey:Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }
    static func useDark(_ choice: String, style: String?, systemDark: Bool) -> Bool {
        if choice != "system" { return choice == "dark" }
        guard let style else { return false }
        return style.hasSuffix("Dark") || (style.hasSuffix("Automatic") && systemDark)
    }
    func refresh() {
        let dark = Self.useDark(choice, style: UserDefaults.standard.string(forKey: keys[0]),
                                systemDark: NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua)
        let title = dark ? "LiquidEngineDark" : "LiquidEngineLight"
        guard applied != title, let file = Bundle.main.url(forResource: title, withExtension: "icns"),
              let art = NSImage(contentsOf: file) else { return }
        applied = title
        image = art
        NSApp.applicationIconImage = art
    }
}
