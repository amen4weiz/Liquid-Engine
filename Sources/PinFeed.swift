import WebKit

/// Keep the photo and its originating pin together. A CDN address alone
/// doesn't identify a pin because different users can repost the same photo.
struct PinCandidate: Hashable, Sendable {
    let url: URL
    let pinID: String?

    init(url: URL, pinID: String? = nil) {
        self.url = url
        if let pinID, (1...24).contains(pinID.utf8.count), pinID.first != "0",
           pinID.utf8.allSatisfy({ (48...57).contains($0) }) {
            self.pinID = pinID
        } else {
            self.pinID = nil
        }
    }

    var page: URL? { pinID.flatMap { URL(string: "https://www.pinterest.com/pin/\($0)/") } }
}

/// Samples loaded photo cards on demand. No navigation, events or page observers.
@MainActor
enum PinFeed {
    private static let world = WKContentWorld.world(name: "LiquidEngineFeedSampler")

    static func isHome(_ url: URL?) -> Bool {
        guard PinImage.site(url), let url, let host = url.host?.lowercased(),
              ["", "/", "/home", "/home/"].contains(url.path(percentEncoded: true)) else { return false }
        if host == "pinterest.com" || host == "www.pinterest.com" || host == "m.pinterest.com" { return true }
        let country = host.dropLast(".pinterest.com".count)
        return country.count == 2 && country.allSatisfy { $0.isASCII && $0.isLetter }
    }

    static func read(_ web: WKWebView, background: Bool = false) async throws -> [URL] {
        try await candidates(web, background: background).map(\.url)
    }

    static func candidates(_ web: WKWebView, background: Bool = false) async throws -> [PinCandidate] {
        try Task.checkCancellation()
        guard !web.isLoading, let page = web.url, isHome(page), let host = page.host else {
            throw PinImage.Problem.source
        }
        let result = try await web.callAsyncJavaScript(sample, arguments: ["host": host.lowercased(), "background": background],
                                                       in: nil, contentWorld: world)
        try Task.checkCancellation()
        guard !web.isLoading, web.url == page, let values = result as? [[String: String]] else {
            throw PinImage.Problem.source
        }
        return values.prefix(64).compactMap { value in
            guard let raw = value["url"], raw.utf8.count <= 4096, let url = URL(string: raw),
                  PinMedia.allowed(url), url.fragment == nil else { return nil }
            return PinCandidate(url: url, pinID: value["pinID"])
        }
    }

    nonisolated static let pinIDScript = #"""
    function pinIDFromURL(raw) {
        if (!raw || raw.length > 4096) return "";
        let link;
        try { link = new URL(raw, document.baseURI); } catch { return ""; }
        if (!/^https:\/\/(?:(?:www|m|[a-z]{2})\.)?pinterest\.com$/.test(link.origin) ||
            link.protocol !== "https:" || link.username || link.password) return "";
        const match = link.pathname.match(/^\/pin\/(?:[^/]+--)?([1-9][0-9]{0,23})\/?$/);
        return match ? match[1] : "";
    }
    function pinID(img, card) {
        // Only use the image's own link or explicit metadata in its ancestor
        // chain. Sibling links can point to related pins, even inside a card.
        if (!card || !card.contains(img)) return "";
        const anchor = img.closest("a[href]");
        let id = "";
        if (anchor) {
            id = pinIDFromURL(anchor.getAttribute("href"));
            if (!id) return "";
        }
        for (let node = img; node; node = node.parentElement) {
            for (const attr of ["data-test-pin-id", "data-pin-id"]) {
                const explicit = node.getAttribute(attr);
                if (explicit === null) continue;
                if (!/^[1-9][0-9]{0,23}$/.test(explicit) || (id && id !== explicit)) return "";
                id = explicit;
            }
            if (node === card) break;
        }
        return id;
    }
    """#

    private static let sample = #"""
    if (window !== window.top || location.origin !== "https://" + host ||
        !/^\/(?:home\/?)?$/.test(location.pathname)) return null;
    const barrier = 'dialog[open],[role="dialog"][aria-modal="true"],[data-test-id="login-modal"],' +
        '[data-test-id*="captcha" i],form input[type="password"]';
    if (document.querySelector(barrier)) return null;

    const skip = 'video,[data-test-id*="video" i],[data-test-id*="promoted" i],[data-test-id*="sponsor" i],' +
        '[data-test-id="ad"],[data-test-id*="advertisement" i],[data-ad-id],[data-is-promoted="true"],' +
        '[aria-label^="Promoted by " i],[aria-label^="Реклама от " i]';
    const chrome = 'button,[aria-hidden="true"],[data-test-id*="avatar" i],' +
        '[data-test-id*="profile-image" i],[data-test-id*="logo" i]';
    function photo(raw) {
        if (!raw || raw.length > 4096) return null;
        let url;
        try { url = new URL(raw, document.baseURI); } catch { return null; }
        if (url.origin !== "https://i.pinimg.com" || url.username || url.password || url.hash) return null;
        const path = url.pathname.toLowerCase().match(/^\/(originals|(\d{2,5})x\d{0,5})\/(.+)\.(?:jpe?g|png|webp|heic|avif)$/);
        if (!path) return null;
        return {key: path[3], url: url.href, size: path[1] === "originals" ? Infinity : Number(path[2])};
    }
    \#(pinIDScript)
    const photos = new Map(), images = document.images;
    for (let i = 0; i < Math.min(images.length, 320) && photos.size < 64; i++) {
        const img = images[i];
        if (!img.complete || img.naturalWidth < 96 || img.naturalHeight < 72 || img.closest(chrome)) continue;
        const card = img.closest('[data-grid-item]') || img.closest('[data-test-id="pinWrapper"]') ||
            img.closest('[data-test-id="pin"]') || img.closest('a[href*="/pin/"]');
        if (!card || img.closest(skip) || card.querySelector(skip)) continue;
        const hidden = img.closest("[hidden]");
        if (hidden && (!background || card.contains(hidden))) continue;
        // Detached pages can have fully decoded home cards but no painted boxes.
        if (!background) {
            const rect = img.getBoundingClientRect();
            if (rect.width < 96 || rect.height < 72 || !img.checkVisibility({opacityProperty:true,visibilityProperty:true})) continue;
        }
        let best = photo(img.currentSrc || img.src);
        if (!best) continue;
        // Only use explicit renditions for this exact asset, never guess an original URL.
        const set = img.getAttribute("srcset") || "";
        if (set.length <= 16384) for (const entry of set.split(",").slice(0,20)) {
            const m = entry.trim().match(/^(\S+)(?:\s+\d+(?:\.\d+)?[wx])?$/i);
            if (!m) continue;
            const candidate = photo(m[1]);
            if (candidate && candidate.key === best.key && candidate.size > best.size) best = candidate;
        }
        best.pinID = pinID(img, card);
        const old = photos.get(best.key);
        if (!old || (!old.pinID && best.pinID) ||
            (!!old.pinID === !!best.pinID && old.size < best.size)) photos.set(best.key,best);
    }
    return Array.from(photos.values(), p => ({url: p.url, pinID: p.pinID}));
    """#
}
