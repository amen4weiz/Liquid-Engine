import AppKit
import SwiftUI

extension AppTests {
    static func checkLocalization(_ language: String) async throws {
        precondition(AppLanguage.code == language)
        let expected = ["ru": "Библиотека", "en": "Library", "zh-Hans": "壁纸库"]
        precondition(L(Tab.library.rawValue) == expected[language])
        precondition(L("Версия {0}", "v{0}").hasSuffix("v{0}"))
        let tokens = try NSRegularExpression(pattern: #"\{\d+\}"#)
        func placeholders(_ text: String) -> [String] {
            tokens.matches(in: text, range: NSRange(text.startIndex..., in:text))
                .map { (text as NSString).substring(with: $0.range) }.sorted()
        }
        let translations = try AppLanguage.choices.map { code in
            let url = Bundle.main.resourceURL!.appendingPathComponent("\(code).lproj/Localizable.strings")
            let data = try Data(contentsOf: url)
            return try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
        }
        for table in translations.dropFirst() {
            precondition(table.keys == translations[0].keys)
            for (key, value) in table {
                precondition(!value.isEmpty && placeholders(value) == placeholders(translations[0][key]!), key)
            }
        }
        print("Checked \(translations[0].count) strings, interface language \(language).")
        guard CommandLine.arguments.contains("--render") else { return }
        let model = LibraryModel()
        model.current = model.items.first
        let host = NSHostingView(rootView: LibraryView(model: model).ignoresSafeArea())
        host.sizingOptions = []
        let frame = NSRect(x: -5200, y: -5200, width: 1090, height: 685)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        try await snapshot(host, name: "\(language)-library")
        window.setContentSize(NSSize(width: 900, height: 600))
        try await snapshot(host, name: "\(language)-compact")
        model.tab = .settings
        try await snapshot(host, name: "\(language)-settings")
    }
}
