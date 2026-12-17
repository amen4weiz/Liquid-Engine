import Foundation

/// Resolve once per launch, like AppKit's menus. Plain Swift errors, the
/// menu-bar app and the embedded MCP executable use the same string tables.
enum AppLanguage {
    static let overrideKey = "interfaceLanguage"
    static let choices = ["ru", "en", "zh-Hans"]
    static let code: String = {
        guard Bundle.main.url(forResource: "en", withExtension: "lproj") != nil else { return "ru" }
        if let value = UserDefaults.standard.string(forKey: overrideKey), choices.contains(value) {
            return value
        }
        let preferred = Bundle.main.preferredLocalizations.first ?? "en"
        if preferred.hasPrefix("zh") { return "zh-Hans" }
        return preferred.hasPrefix("ru") ? "ru" : "en"
    }()
    static let locale = Locale(identifier: code == "ru" ? "ru_RU" : code == "zh-Hans" ? "zh_CN" : "en_US")
    static let steam = code == "ru" ? "russian" : code == "zh-Hans" ? "schinese" : "english"
    static let bundle: Bundle? = Bundle.main.url(forResource: code, withExtension: "lproj").flatMap(Bundle.init(url:))
}

func L(_ key: String, _ arguments: Any...) -> String {
    let pattern = AppLanguage.bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    guard !arguments.isEmpty else { return pattern }
    // Substitute numbered placeholders once. A title containing "{1}" must
    // remain literal even when other arguments follow it.
    var result = ""
    var tail = pattern[...]
    while let start = tail.firstIndex(of: "{"), let end = tail[start...].firstIndex(of: "}") {
        result += tail[..<start]
        if let index = Int(tail[tail.index(after: start)..<end]), arguments.indices.contains(index) {
            result += String(describing: arguments[index])
        } else {
            result += tail[start...end]
        }
        tail = tail[tail.index(after: end)...]
    }
    return result + tail
}
