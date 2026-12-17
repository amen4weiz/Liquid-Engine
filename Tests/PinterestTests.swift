import AppKit
import SwiftUI
import WebKit
import ImageIO

// Compile with the Pinterest components. The app and its private
// Pinterest profile are deliberately not loaded by this test target.
let aqua = Color.cyan
struct PinRotationControl: View {
    let model: LibraryModel
    var body: some View { EmptyView() }
}
@MainActor final class LibraryModel {
    let pinterest = PinterestBrowser(store: .nonPersistent())
    func importPin(_ url: URL, install: Bool = false) {}
    func chooseFiles() {}
}

@main
struct PinterestTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PinterestTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Library")
        let page = URL(string: "https://www.pinterest.com/")!
        let pin = URL(string: "https://i.pinimg.com/originals/x.png")!
        precondition(PinImage.allowed(pin, page: page))
        precondition(PinImage.allowed(URL(string: "blob:https://www.pinterest.com/abc"), page: page))
        precondition(!PinImage.allowed(pin, page: URL(string: "https://example.invalid/")))
        for bad in ["https://pinterest.com.example.com/x", "http://www.pinterest.com/x", "https://i.pinimg.com@x.invalid/",
                    "https://www.pinterest.com:123/x", "blob:https://evil.invalid/x", "blob:https://ru.pinterest.com/x",
                    "blob:null/123", "data:image/png;base64,ABCD", "file:///tmp/fixture"] {
            precondition(!PinImage.allowed(URL(string: bad), page: page))
        }
        let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 256,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.3, green: 0.6, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        let original = root.appendingPathComponent("pin")
        let destination = CGImageDestinationCreateWithURL(original as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        let bytes = try Data(contentsOf: original)
        let first = try PinImage.save(original, in: folder)
        let second = try PinImage.save(original, in: folder)
        precondition(first == second && first.pathExtension == "png" && fm.contentsEqual(atPath: first.path, andPath: original.path))
        try fm.removeItem(at: first)
        try Data("<html>Not an image</html>".utf8).write(to: original)
        do { _ = try PinImage.save(original, in: folder); preconditionFailure("Accepted HTML") }
        catch PinImage.Problem.format {}
        let large = try FileHandle(forWritingTo: original)
        try large.truncate(atOffset: UInt64(PinImage.maxBytes + 1))
        try large.close()
        do { _ = try PinImage.save(original, in: folder); preconditionFailure("Accepted oversized file") }
        catch PinImage.Problem.size {}
        print("Image validation, duplicate handling, origin and size limits passed")

        var imported: URL?
        let browser = PinterestBrowser(store: .nonPersistent(), folder: folder)
        browser.show(loadHome: CommandLine.arguments.contains("--public")) { imported = $0 }
        guard let web = browser.web else { throw URLError(.unknown) }
        if CommandLine.arguments.contains("--public") {
            for _ in 0..<150 {
                try await Task.sleep(for: .milliseconds(200))
                if !web.isLoading && web.url != nil { break }
            }
            print("Public Pinterest:", web.url?.host ?? "-", web.title ?? "-", browser.message ?? "-")
            guard PinImage.site(web.url), browser.message == nil, !web.isLoading else { throw URLError(.badServerResponse) }
        }
        web.stopLoading()
        // Local fixture, including the bytes and the download link. Network
        // access is disabled by CSP. Exercise WKDownload's blob path end to end.
        let markup = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
        <title>Download fixture</title><a download="../../ignore.exe" id="link">Download</a>
        <script>
          const bytes = Uint8Array.from(atob('\(bytes.base64EncodedString())'), ch => ch.charCodeAt(0));
          document.getElementById("link").href = URL.createObjectURL(new Blob([bytes], {type:'image/png'}));
        </script>
        """
        web.loadHTMLString(markup, baseURL: page)
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if web.title == "Download fixture" && !web.isLoading { break }
        }
        guard web.title == "Download fixture" else { throw URLError(.cannotLoadFromNetwork) }
        browser.hide()
        browser.show {
            precondition(!Task.isCancelled, "The library scan needs a live task")
            imported = $0
        }
        precondition(web === browser.web && web.title == "Download fixture")
        _ = try await web.evaluateJavaScript("document.getElementById('link').click()")
        for _ in 0..<120 {
            try await Task.sleep(for: .milliseconds(50))
            if browser.confirmDownload { browser.approve() }
            if imported != nil || browser.message != nil { break }
        }
        guard let imported, imported == first else {
            print("No validated pin:", browser.message ?? "-", "busy:", browser.working)
            throw URLError(.cannotDecodeContentData)
        }
        let restored = try Data(contentsOf: imported)
        precondition(restored == bytes)
        // The isolated page has no network access. A user hover reports only the
        // location, with no transfer or import until an explicit native action.
        web.frame = NSRect(x: 0, y: 0, width: 700, height: 480)
        let example = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>Picker fixture</title><article data-test-id="pin"><a href="/pin/789/">
        <img width="365" height="300" src="https://i.pinimg.com/236x/photo.png"
        srcset="https://i.pinimg.com/236x/photo.png 1x, https://i.pinimg.com/736x/photo.png 2x,
                https://i.pinimg.com/originals/unrelated.png 8x">
        </a><a href="/pin/222/">Related</a></article>
        """
        web.loadHTMLString(example, baseURL: page.appendingPathComponent("pin/456/"))
        for _ in 0..<90 {
            try await Task.sleep(for: .milliseconds(50))
            if web.title == "Picker fixture" && !web.isLoading { break }
        }
        let hover = "document.querySelector('img').dispatchEvent(new PointerEvent('pointermove',{bubbles:true, clientX:120,clientY:100}))"
        _ = try await web.evaluateJavaScript(hover)
        try await Task.sleep(for: .milliseconds(150))
        guard let anchor = browser.quick.hover else { preconditionFailure("Photo buttons missing") }
        precondition(!browser.quick.busy && !browser.working && anchor.bounds.width > 0.3)
        let selected = try await browser.quick.selectedURL(anchor)
        precondition(selected.absoluteString == "https://i.pinimg.com/736x/photo.png")
        let pinPhoto = try await browser.quick.selectedPin(anchor)
        precondition(pinPhoto == PinCandidate(url: selected, pinID: "789"))
        for (href, expected) in [
            ("https://ru.pinterest.com/pin/987654321012345678/?source=feed", "987654321012345678"),
            ("https://www.pinterest.com.example.org/pin/111/", nil),
            ("https://evil@www.pinterest.com/pin/111/", nil),
            ("http://www.pinterest.com/pin/111/", nil),
            ("/redirect/?url=/pin/111/", nil), ("/pin/111/edit/", nil), ("/pin/0/", nil)
        ] {
            _ = try await web.evaluateJavaScript("document.querySelector('a').href='\(href)'")
            let candidate = try await browser.quick.selectedPin(anchor)
            precondition(candidate.url == selected && candidate.pinID == expected)
        }
        // A related image cannot inherit the surrounding page or a sibling's ID.
        _ = try await web.evaluateJavaScript("document.querySelector('a').removeAttribute('href')")
        let unrelated = try await browser.quick.selectedPin(anchor)
        precondition(unrelated.pinID == nil)
        _ = try await web.evaluateJavaScript("document.querySelector('article').dataset.testId='closeup-image'")
        let main = try await browser.quick.selectedPin(anchor)
        precondition(main.pinID == "456")
        _ = try await web.evaluateJavaScript("document.querySelector('a').href='/pin/789/'")
        let conflict = try await browser.quick.selectedPin(anchor)
        precondition(conflict.pinID == nil)
        _ = try await web.evaluateJavaScript("document.querySelector('img').style.marginLeft='100px'")
        do { _ = try await browser.quick.selectedURL(anchor); preconditionFailure("Accepted a moved photo") }
        catch PinImage.Problem.source {}
        _ = try await web.evaluateJavaScript("document.querySelector('img').remove()")
        do { _ = try await browser.quick.selectedURL(anchor); preconditionFailure("Accepted a stale photo") }
        catch PinImage.Problem.source {}
        _ = try await web.evaluateJavaScript("window.dispatchEvent(new Event('scroll'))")
        try await Task.sleep(for: .milliseconds(100))
        precondition(browser.quick.hover == nil)
        print("Picker hover, pin identity, explicit rendition, disconnected nodes and scroll cancellation passed")
        browser.suspend()
        precondition(browser.web == nil)
        print("WKDownload blob, file type and filename, retained tab state, suspend passed")
    }
}
