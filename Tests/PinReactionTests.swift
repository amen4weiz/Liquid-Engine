import AppKit
import WebKit

@main @MainActor
struct PinReactionTests {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let photo = URL(string: "https://i.pinimg.com/originals/one.jpg")!
        let pin = PinCandidate(url: photo, pinID: "987654321012345678")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: config)
        // The URL only sets the origin for the local document. Never load a
        // remote page, use a real profile or permit requests from this fixture.
        func load(_ page: URL) async throws {
            web.loadHTMLString("""
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; form-action 'none'">
                <title>Reaction fixture</title><body></body>
                """, baseURL: page)
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(40))
                if web.title == "Reaction fixture", !web.isLoading, web.url == page { break }
            }
            guard !web.isLoading, web.title == "Reaction fixture", web.url == page else { throw URLError(.timedOut) }
            _ = try await web.evaluateJavaScript("""
                document.addEventListener("click", event => {
                    event.preventDefault();
                    window.clicks.push(event.target.id);
                    event.target.setAttribute("aria-pressed", "true");
                }, true)
                """)
        }
        func render(_ controls: String, extra: String = "") async throws {
            let markup = "<main data-grid-item><div data-test-id='closeup-action-items'>\(controls)</div></main>\(extra)"
            _ = try await web.callAsyncJavaScript("window.clicks = []; document.body.innerHTML = markup;",
                                                   arguments: ["markup": markup], in: nil, contentWorld: .page)
        }
        func checkClicks(_ expected: [String]) async throws {
            let clicks = try await web.evaluateJavaScript("window.clicks") as? [String]
            precondition(clicks == expected, "Unexpected clicks: \(String(describing: clicks))")
        }
        func button(_ label: String, _ attributes: String = "") -> String {
            "<button id='heart' data-test-id='react-button' aria-label='\(label)' \(attributes)>♡</button>"
        }
        let save = "<button id='save' data-test-id='save-button' aria-label='Save'>Save</button>"
        let related = """
            <aside data-grid-item><article data-test-id="pin" data-pin-id="123">
            <button id="other" data-test-id="react-button" aria-label="React">♡</button>
            </article></aside>
            """
        try await load(pin.page!)
        for control in [button("Отреагировать"), button("React", "aria-pressed='false'")] {
            try await render(save + control)
            let dryRun = try await PinReaction.inspect(web, pin: pin, perform: false)
            precondition(dryRun == .ready)
            try await checkClicks([])
            let sent = try await PinReaction.inspect(web, pin: pin, perform: true)
            precondition(sent == .sent)
            try await checkClicks(["heart"])
            let confirmed = try await PinReaction.inspect(web, pin: pin, perform: true)
            precondition(confirmed == .confirmed)
            try await checkClicks(["heart"])
        }
        try await render(button("Убрать реакцию"))
        let existing = try await PinReaction.inspect(web, pin: pin, perform: true)
        precondition(existing == .confirmed)
        try await checkClicks([])

        for control in [save, button("React", "hidden"), button("React", "aria-hidden='true'")] {
            try await render(control)
            let waiting = try await PinReaction.inspect(web, pin: pin, perform: true)
            precondition(waiting == .waiting)
            try await checkClicks([])
        }
        let react = button("React")
        for (controls, extra) in [
            (button("Save"), ""), (button("React", "disabled"), ""), (button("React", "aria-disabled='true'"), ""),
            (button("React", "aria-pressed='mixed'"), ""), (button("React", "data-selected='true'"), ""),
            ("", related), (react, related), ("<article data-pin-id='123'>\(react)</article>", ""),
            (react, "<div data-test-id='login-modal'>Sign in</div>")
        ] {
            try await render(controls, extra: extra)
            let result = try await PinReaction.inspect(web, pin: pin, perform: true)
            precondition(result == .blocked, "Accepted \(controls) \(extra)")
            try await checkClicks([])
        }
        try await render(react)
        for other in [PinCandidate(url: photo, pinID: "123"), PinCandidate(url: photo)] {
            let result = try await PinReaction.inspect(web, pin: other, perform: true)
            precondition(result == .blocked)
            try await checkClicks([])
        }
        precondition(web.url == pin.page)
        let path = "/pin/\(pin.pinID!)/"
        try await load(URL(string: "https://ru.pinterest.com" + path)!)
        try await render(react)
        let localized = try await PinReaction.inspect(web, pin: pin, perform: true)
        precondition(localized == .sent)
        try await checkClicks(["heart"])
        for address in ["https://unknown.pinterest.com" + path, "https://ru.pinterest.com.invalid" + path,
                        "https://ru.pinterest.com/pin/123/", "https://www.pinterest.com" + path + "related/"] {
            try await load(URL(string: address)!)
            try await render(react)
            let result = try await PinReaction.inspect(web, pin: pin, perform: true)
            precondition(result == .blocked, "Accepted \(address)")
            try await checkClicks([])
        }
        print("Pinterest reactions passed. Offline dry run, single click, confirmation, controls and pin identity.")
    }
}
