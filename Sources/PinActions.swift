import SwiftUI
import WebKit

// The isolated WebKit world can report a hover rectangle. It cannot start a
// download or modify the desktop. Only native buttons perform those actions.
@MainActor
final class PinActions: NSObject, ObservableObject, WKScriptMessageHandler {
    struct Hover: Equatable {
        let bounds: CGRect
        let serial: Int
    }
    @Published private(set) var hover: Hover?
    @Published private(set) var busy = false
    @Published var note: String?
    var onSavedPin: ((URL, String) -> Void)?
    private weak var web: WKWebView?
    private var transfer: Task<Void, Never>?
    private static let world = WKContentWorld.world(name: "LiquidEnginePhotoPicker")

    func configure(_ config: WKWebViewConfiguration) {
        let controller = config.userContentController
        controller.add(self, contentWorld: Self.world, name: "photoAnchor")
        controller.addUserScript(WKUserScript(source: Self.track, injectionTime: .atDocumentEnd,
                                               forMainFrameOnly: true, in: Self.world))
    }

    func attach(_ view: WKWebView) { web = view }
    func leave() { hover = nil }
    func cancel() {
        transfer?.cancel()
        transfer = nil
        busy = false
        note = nil
        leave()
    }
    func detach() {
        cancel()
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "photoAnchor", contentWorld: Self.world)
        web = nil
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web, message.webView === web, message.frameInfo.isMainFrame,
              PinImage.site(web.url), message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == web.url?.host else { return }
        guard let values = message.body as? [NSNumber], values.count == 5 else { leave(); return }
        let numbers = values.map(\.doubleValue)
        guard numbers.allSatisfy(\.isFinite), numbers[0] >= 0, numbers[1] >= 0, numbers[2] <= 1.001,
              numbers[3] <= 1.001, numbers[2] > numbers[0], numbers[3] > numbers[1] else { leave(); return }
        hover = Hover(bounds: CGRect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0],
                                     height: numbers[3] - numbers[1]), serial: values[4].intValue)
    }

    func selectedURL(_ target: Hover) async throws -> URL {
        try await selectedPin(target).url
    }

    func selectedPin(_ target: Hover) async throws -> PinCandidate {
        guard let web, let page = web.url, PinImage.site(page), target == hover else { throw PinImage.Problem.source }
        let raw = try await web.callAsyncJavaScript("return window.liquidPickedImage?.(serial) || null",
                                                     arguments: ["serial": target.serial], in: nil, contentWorld: Self.world)
        try Task.checkCancellation()
        guard page == web.url, self.web === web, let result = raw as? [String: String],
              let value = result["url"], value.utf8.count < 4096,
              let url = URL(string: value), PinMedia.allowed(url) else { throw PinImage.Problem.source }
        return PinCandidate(url: url, pinID: result["pinID"])
    }

    func pick(_ target: Hover, completion: @escaping (URL) -> Void) {
        guard transfer == nil else { return }
        busy = true
        note = nil
        transfer = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.busy = false
                    self.transfer = nil
                    self.leave()
                }
            }
            do {
                let pin = try await self.selectedPin(target)
                let photo = try await PinMedia.save(pin.url)
                try Task.checkCancellation()
                if let id = pin.pinID { self.onSavedPin?(photo, id) }
                completion(photo)
            } catch {
                if !Task.isCancelled {
                    self.note = L("Не удалось открыть фото. Откройте пин и попробуйте ещё раз или выберите «Скачать изображение».")
                }
            }
        }
    }

    private static let track = #"""
    (() => {
        if (location.protocol !== "https:" || !/(^|\.)pinterest\.com$/i.test(location.hostname)) return;
        const port = window.webkit.messageHandlers.photoAnchor;
        const auth = /^\/(login|settings|signup|password|verification|oauth|auth|messages|challenge)(\/|$)/;
        const tile = '[data-test-id="pin"],[data-test-id="pinWrapper"],[data-test-id="closeup-image"],[data-grid-item]';
        const card = tile + ',a[href*="/pin/"]';
        const barrier = 'dialog[open],[role="dialog"][aria-modal="true"],[data-test-id="login-modal"],[data-test-id="signup-modal"],[data-test-id*="captcha" i]';
        let picked = null, serial = 0, previous = null, anchor = null;
        function clear() {
            if (picked) port.postMessage(null);
            picked = previous = anchor = null;
        }
        function boxFor(img) {
            let r = img.getBoundingClientRect();
            const l = Math.max(0,r.left), t = Math.max(0,r.top);
            const b = Math.min(innerHeight,r.bottom), e = Math.min(innerWidth,r.right);
            if (e-l < 96 || b-t < 95) return null;
            return [l/innerWidth,t/innerHeight,e/innerWidth,b/innerHeight];
        }
        function eligible(img) {
            if (!(img instanceof HTMLImageElement) || !img.isConnected ||
                img.closest('button, [aria-hidden=true], [data-test-id*="avatar" i], [data-test-id*="profile-image"]')) return false;
            if (!img.closest(card) && !/^\/pin\/[0-9]+/.test(location.pathname)) return false;
            const style = getComputedStyle(img);
            return style.visibility === "visible" && Number(style.opacity) > 0;
        }
        function track(event) {
            if (event.buttons || auth.test(location.pathname)) return clear();
            const {clientX:x,clientY:y} = event;
            if (picked && picked.isConnected && previous &&
                x/innerWidth > previous[0] && y/innerHeight > previous[1] &&
                x/innerWidth < previous[2] && y/innerHeight < previous[3]) return;
            if (document.querySelector(barrier)) return clear();
            let img = null;
            // Only hit-test the point chosen by the user, never enumerate the feed.
            for (const layer of document.elementsFromPoint(x, y)) {
                if (layer instanceof HTMLVideoElement) return clear();
                if (eligible(layer)) { img = layer; break; }
            }
            if (!img) {
                const tile = event.target.closest?.(card);
                const candidate = tile?.querySelector("img");
                if (eligible(candidate)) img = candidate;
            }
            if (!img) return clear();
            const r = boxFor(img);
            if (!r || x/innerWidth < r[0] || x/innerWidth > r[2] ||
                y/innerHeight < r[1] || y/innerHeight > r[3]) return clear();
            picked = img;
            previous = anchor = r;
            port.postMessage([...r, ++serial]);
        }
        window.addEventListener("pointermove",track,{capture:true,passive:true});
        window.addEventListener("scroll",clear,{capture:true,passive:true});
        for (const event of ["resize","pagehide","popstate"]) window.addEventListener(event,clear);
        window.addEventListener("pointerout", e => { if (!e.relatedTarget) previous = null; }, true);
        \#(PinFeed.pinIDScript)
        function selectedID(img) {
            const container = img.closest(tile) || img.closest("a[href]") || img;
            const id = pinID(img, container);
            // A pin page also contains recommendations. Only its main image can
            // inherit the page ID, and a conflicting link must never override it.
            if (!container.matches('[data-test-id="closeup-image"]')) return id;
            const page = pinIDFromURL(location.href);
            if (id) return page && page !== id ? "" : id;
            if (img.closest("a[href],[data-test-pin-id],[data-pin-id],[data-grid-item]")) return "";
            return page;
        }
        // No image URL leaves the document before a native button is pressed.
        window.liquidPickedImage = token => {
            if (token !== serial || !anchor || !picked || !eligible(picked) ||
                auth.test(location.pathname) || document.querySelector(barrier)) return null;
            const box = boxFor(picked);
            if (!box || box.some((v, i) => Math.abs(v - anchor[i]) > 0.003)) return null;
            const valid = raw => {
                if (!raw || raw.length > 4096) return null;
                try {
                    const u = new URL(raw,document.baseURI);
                    if (u.protocol === 'https:' && u.hostname === 'i.pinimg.com' &&
                        !u.username && !u.password && !u.port && !u.hash &&
                        /\.(jpg|jpeg|png|webp|heic|gif|avif)$/i.test(u.pathname)) return u.href;
                } catch (_) {}
                return null;
            };
            let result = valid(picked.currentSrc || picked.src);
            if (!result) return null;
            const asset = url => new URL(url).pathname.replace(/^\/(?:originals|\d+x\d*)\//, "/");
            const key = asset(result);
            const set = picked.getAttribute("srcset") || "";
            let score = 0;
            if (set.length <= 16384) for (const entry of set.split(",").slice(0,20)) {
                const m = entry.trim().match(/^(\S+)\s+(\d+(?:\.\d+)?)(w|x)$/i);
                const url = m && valid(m[1]);
                if (!url || asset(url) !== key) continue;
                let width = Number(m[2]) * (m[3] === "x" ? picked.clientWidth : 1);
                if (width > score && width <= 16384) { result = url; score = width; }
            }
            return {url: result, pinID: selectedID(picked)};
        };
    })()
    """#
}

struct PinQuickButtons: View {
    @ObservedObject var actions: PinActions
    let choose: (URL, Bool) -> Void

    var body: some View {
        GeometryReader { proxy in
            if let target = actions.hover, !actions.busy {
                let rect = target.bounds.applying(.init(scaleX: proxy.size.width, y: proxy.size.height))
                // Leave room for Pinterest's share and menu buttons at the bottom of the pin.
                let centerY = max(rect.midY, rect.maxY - 82)
                ViewThatFits(in: .horizontal) {
                    bar(target, showTitle: true)
                    bar(target, showTitle: false)
                }
                .frame(width: max(0, rect.width - 12))
                .position(x: rect.midX, y: centerY)
            }
        }.onHover { if !$0 { actions.leave() } }
    }

    private func bar(_ target: PinActions.Hover, showTitle: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                actions.pick(target) { choose($0, true) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "desktopcomputer").foregroundStyle(aqua)
                    if showTitle { Text(L("Установить")).font(.system(size: 12, weight: .semibold)) }
                }
                .padding(.horizontal, showTitle ? 13 : 0)
                .frame(minWidth: 40, minHeight: 36)
                .contentShape(.rect)
            }
            .help(L("Установить обои")).accessibilityLabel(L("Установить обои"))
            .overlay(alignment: .trailing) {
                Rectangle().fill(.white.opacity(0.26)).frame(width: 1, height: 16).allowsHitTesting(false)
            }
            Button {
                actions.pick(target) { choose($0, false) }
            } label: {
                Image(systemName: "crop.rotate").frame(width: 40, height: 36).contentShape(.rect)
            }
            .help(L("Редактировать")).accessibilityLabel(L("Редактировать"))
        }
        .buttonStyle(.plain).font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
        .fixedSize()
        .glassEffect(.regular.tint(.black.opacity(0.38)), in: .capsule)
    }
}
