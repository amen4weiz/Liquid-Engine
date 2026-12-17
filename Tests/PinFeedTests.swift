import AppKit
import WebKit

@main @MainActor
struct PinFeedTests {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for home in ["https://pinterest.com", "https://www.pinterest.com/?a=1", "https://ru.pinterest.com/home/"] {
            precondition(PinFeed.isHome(URL(string: home)))
        }
        for other in ["http://www.pinterest.com/", "https://www.pinterest.com:123/", "https://evil.pinterest.com/",
                      "https://pinterest.com.invalid/", "https://www.pinterest.com/pin/42/", "https://www.pinterest.com/login/",
                      "https://www.pinterest.com/search/pins/", "https://name@pinterest.com/"] {
            precondition(!PinFeed.isHome(URL(string: other)))
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: config)
        let home = URL(string: "https://www.pinterest.com/")!
        let base = "https://i.pinimg.com/"
        let photo = URL(string: base + "originals/one.jpg")!
        for id in ["", "0", "0123", "-12", "１２３", "١٢٣", "123\n", "123/456", String(repeating: "1", count: 25)] {
            let pin = PinCandidate(url: photo, pinID: id)
            precondition(pin.pinID == nil && pin.page == nil)
        }
        let longID = String(repeating: "9", count: 24)
        precondition(PinCandidate(url: photo, pinID: longID).page?.absoluteString == "https://www.pinterest.com/pin/\(longID)/")
        // Load local pixels only. The isolated test world gives those pixels mock
        // CDN addresses. CSP disallows all network access, including image fetches.
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="300" height="180"><rect width="300" height="180"/></svg>"#
        let src = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        func card(_ path: String, _ extra: String = "", _ child: String = "") -> String {
            """
            <div data-grid-item><article data-test-id="pin"><a href="/pin/123/">
            <img src="\(src)" data-url="\(base)\(path)" \(extra)>
            </a>\(child)</article></div>
            """
        }
        let markup = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <title>Feed fixture</title><style>img{width:200px;height:120px}</style>
        \(card("236x/a.jpg", "data-set='\(base)736x/a.jpg 2x, \(base)originals/different.jpg 3x'"))
        \(card("474x/a.webp?other=1"))
        \(card("236x/b.jpeg", "data-set='\(base)originals/b.jpeg 1600w, https://example.invalid/b.jpeg 2000w'"))
        \(card("736x/ff/01/photo.png"))
        \(card("736x/c.gif"))
        \(card("736x/d.jpg", "style='display:none'"))
        \(card("736x/e.jpg", "style='opacity:0'"))
        \(card("736x/f.jpg", "style='width:32px;height:32px'"))
        \(card("736x/g.jpg", "", "<video></video>"))
        \(card("736x/h.jpg", "", "<div data-test-id='promoted-pin'></div>"))
        \(card("736x/i.jpg", "data-test-id='profile-image'"))
        \(card("736x/j.jpg", "data-test-id='logo'"))
        \(card("736x/k.jpg", "aria-hidden='true'"))
        \(card("736x/l.jpg#fragment"))
        <img src="\(src)" data-url="\(base)originals/not-a-pin.jpg">
        <a href="/pin/77/"><img src="\(src)" data-url="https://i.pinimg.com.invalid/736x/no.jpg"></a>
        <a href="/pin/78/"><img src="data:image/png;base64,AAAA" data-url="\(base)736x/broken.jpg"></a>
        """
        web.loadHTMLString(markup, baseURL: home)
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(40))
            if web.title == "Feed fixture", !web.isLoading { break }
        }
        guard !web.isLoading, web.title == "Feed fixture" else { throw URLError(.timedOut) }
        let world = WKContentWorld.world(name: "LiquidEngineFeedSampler")
        let fixture = """
        Object.defineProperty(HTMLImageElement.prototype, "currentSrc", {get() { return this.dataset.url; }});
        const attr = HTMLImageElement.prototype.getAttribute;
        HTMLImageElement.prototype.getAttribute = function(key) {
            return key === "srcset" ? this.dataset.set : attr.call(this,key);
        };
        """
        _ = try await web.callAsyncJavaScript(fixture, arguments: [:], in: nil, contentWorld: world)
        _ = try await web.evaluateJavaScript("window.clicks = 0; window.addEventListener('click', () => clicks++)")
        let urls = try await PinFeed.read(web)
        precondition(urls.map(\.absoluteString) == [base + "736x/a.jpg", base + "originals/b.jpeg", base + "736x/ff/01/photo.png"])
        let pins = try await PinFeed.candidates(web)
        precondition(pins == urls.map { PinCandidate(url: $0, pinID: "123") })
        let cases: [(String?, String, String?)] = [
            ("/pin/789/?ref=1", "", "789"),
            ("https://ru.pinterest.com/pin/title--567/", "", "567"),
            (nil, "data-test-pin-id='12345'", "12345"),
            (nil, "data-pin-id='12346'", "12346"),
            (nil, "", nil),
            ("/pin/123/", "data-pin-id='456'", nil),
            ("https://www.pinterest.com.invalid/pin/123/", "", nil),
            ("https://example.invalid/pin/123/", "data-pin-id='123'", nil),
            ("http://pinterest.com/pin/123/", "", nil),
            ("https://name@www.pinterest.com/pin/123/", "", nil),
            ("https://www.pinterest.com:123/pin/123/", "", nil),
            ("/pin/123/related/", "", nil),
            ("/pin/0123/", "", nil),
            ("/pin/123a/", "", nil)
        ]
        let identities = cases.enumerated().map { index, item in
            let img = "<img src='\(src)' data-url='\(base)736x/id-\(index).jpg'>"
            let content = item.0.map { "<a href='\($0)'>\(img)</a>" } ?? img
            return "<article data-test-id='pin' \(item.1)>\(content)<a href='/pin/555/'>Related</a></article>"
        }.joined() + """
        <article data-test-id='pin'><img src='\(src)' data-url='\(base)originals/shared.jpg'></article>
        <article data-test-id='pin'><a href='/pin/321/'><img src='\(src)' data-url='\(base)736x/shared.jpg'></a></article>
        """
        _ = try await web.callAsyncJavaScript("""
            document.body.innerHTML = markup;
            await Promise.all(Array.from(document.images, img => img.decode()));
            """, arguments: ["markup": identities], in: nil, contentWorld: world)
        let sampled = try await PinFeed.candidates(web)
        precondition(sampled.count == cases.count + 1)
        for (index, item) in cases.enumerated() {
            precondition(sampled[index].url.absoluteString == "\(base)736x/id-\(index).jpg")
            precondition(sampled[index].pinID == item.2, "Unexpected identity at \(index)")
        }
        precondition(sampled.last?.page?.absoluteString == "https://www.pinterest.com/pin/321/")
        precondition(sampled.last?.url.absoluteString == base + "736x/shared.jpg")
        let unchanged = try await web.evaluateJavaScript("clicks === 0 && scrollY === 0")
        precondition(unchanged as? Bool == true && web.url == home)

        _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend','<dialog open></dialog>')")
        do { _ = try await PinFeed.read(web); preconditionFailure("Accepted a modal") } catch PinImage.Problem.source {}
        _ = try await web.evaluateJavaScript("document.querySelector('dialog').remove(); document.body.replaceChildren()")
        let empty = try await PinFeed.read(web)
        precondition(empty.isEmpty)
        _ = try await web.evaluateJavaScript("history.pushState(null,'','/pin/43/')")
        do { _ = try await PinFeed.read(web); preconditionFailure("Accepted a detail page") } catch PinImage.Problem.source {}
        print("Pinterest feed passed. Offline loaded images, rendition identity, source checks, filters, modal and navigation.")
    }
}
