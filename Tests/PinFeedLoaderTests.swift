import AppKit
import WebKit

@main @MainActor
struct PinFeedLoaderTests {
    private nonisolated static let home = URL(string: "https://www.pinterest.com/")!

    private static func fixture(_ web: WKWebView, count: Int, modal: Bool = false, delayed: Bool = false,
                                replacementOffset: Int = 0, page: URL = home) {
        let local = #"<svg xmlns="http://www.w3.org/2000/svg" width="300" height="180"><rect width="300" height="180"/></svg>"#
        let pixels = Data(local.utf8).base64EncodedString()
        let cards = (0..<count).map { index in
            """
            <div data-test-id="pin"><img src="data:image/svg+xml;base64,\(pixels)"
                data-url="https://i.pinimg.com/originals/\(index).jpg"
                data-id="\(index + 1000)"
                data-next="https://i.pinimg.com/originals/\(index + replacementOffset).jpg"></div>
            """
        }.joined()
        // Local pixels, synthetic addresses, no external traffic or profile data.
        // Simulate hydration immediately after the first snapshot, independently
        // of any timer throttling WebKit applies to a detached page.
        let fake = """
        Object.defineProperty(HTMLImageElement.prototype, 'currentSrc', {get() {
            const first = this.dataset.url;
            if (first !== this.dataset.next) queueMicrotask(() => { this.dataset.url = this.dataset.next });
            else queueMicrotask(() => { this.parentElement.setAttribute('data-test-pin-id', this.dataset.id) });
            return first;
        }});
        """
        let world = WKContentWorld.world(name: "LiquidEngineFeedSampler")
        let script = WKUserScript(source: fake, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
        web.configuration.userContentController.addUserScript(script)
        web.loadHTMLString("""
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; script-src 'unsafe-inline'">
            <section hidden><div id="grid" \(delayed ? "hidden" : "")>\(cards)</div></section>
            <script>setTimeout(() => {document.getElementById("grid").hidden = false}, 80)</script>
            \(modal ? "<dialog open></dialog>" : "")
            """, baseURL: page)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let store = WKWebsiteDataStore.nonPersistent()
        weak var browser: WKWebView?
        let urls = try await PinFeedLoader.load(store: store, timeout: .seconds(5)) { web in
            browser = web
            precondition(web.configuration.websiteDataStore === store)
            precondition(web.window == nil && web.bounds.size == CGSize(width: 1200, height: 900))
            precondition(!web.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
            precondition(web.configuration.mediaTypesRequiringUserActionForPlayback == .all)
            fixture(web, count: 8, delayed: true)
        }
        precondition(urls.count == 8 && urls.allSatisfy(PinMedia.allowed))
        try await Task.sleep(for: .milliseconds(200))
        precondition(browser == nil)
        // The image loads first and the matching pin ID appears on the second sample.
        let pins = try await PinFeedLoader.candidates(store: store, timeout: .seconds(5)) {
            fixture($0, count: 8)
        }
        precondition(pins.count == 8)
        for index in 0..<8 {
            let pin = pins.first { $0.url.lastPathComponent == "\(index).jpg" }
            precondition(pin?.pinID == String(index + 1000))
        }
        let swapped = try await PinFeedLoader.load(store: store, timeout: .seconds(5)) {
            fixture($0, count: 6, replacementOffset: 3)
        }
        precondition(swapped.count == 9 && Set(swapped.map(\.lastPathComponent)) == Set((0..<9).map { "\($0).jpg" }))
        let partial = try await PinFeedLoader.load(store: store, timeout: .seconds(2)) { fixture($0, count: 2) }
        precondition(partial.count == 2)
        for page in [home, home.appendingPathComponent("login/")] {
            do {
                _ = try await PinFeedLoader.load(store: store, timeout: .seconds(3)) {
                    fixture($0, count: 8, modal: page == home, page: page)
                }
                preconditionFailure("Accepted login or modal")
            } catch PinImage.Problem.source {}
        }
        do {
            _ = try await PinFeedLoader.load(store: store, timeout: .milliseconds(100)) { _ in }
            preconditionFailure("Expected deadline")
        } catch PinImage.Problem.interrupted {}
        let run = Task { @MainActor in
            try await PinFeedLoader.load(store: store, timeout: .seconds(5)) { browser = $0 }
        }
        try await Task.sleep(for: .milliseconds(80))
        precondition(browser != nil)
        run.cancel()
        do { _ = try await run.value; preconditionFailure("Expected cancellation") }
        catch is CancellationError {}
        try await Task.sleep(for: .milliseconds(200))
        precondition(browser == nil)
        print("Background Pinterest feed passed. Isolated store, full and partial loads, login, modal, timeout, cancellation and release.")
    }
}
