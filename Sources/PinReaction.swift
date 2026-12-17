import WebKit
import SwiftUI

/// An explicit menu action may react to one pin, using the same signed-in
/// Pinterest profile as the tab. The feed reader never invokes this code.
@MainActor
final class PinReaction: NSObject, WKNavigationDelegate {
    enum State: String { case waiting, ready, blocked, sent, confirmed }

    private let page: URL
    private var failed = false
    private init(page: URL) { self.page = page }

    static func send(to pin: PinCandidate, store: WKWebsiteDataStore) async throws -> Bool {
        guard let page = pin.page else { return false }
        let request = PinReaction(page: page)
        return try await request.run(pin, store: store)
    }

    private func run(_ pin: PinCandidate, store: WKWebsiteDataStore) async throws -> Bool {
        try Task.checkCancellation()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.inactiveSchedulingPolicy = .throttle
        config.mediaTypesRequiringUserActionForPlayback = .all
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1160, height: 910), configuration: config)
        web.navigationDelegate = self
        web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        let activity = Self.showActivity(web)
        defer {
            activity.orderOut(nil)
            web.navigationDelegate = nil
            web.stopLoading()
        }
        let success: Bool
        do {
            success = try await complete(in: web, pin: pin)
        } catch {
            try Task.checkCancellation()
            success = false
        }
        try Task.checkCancellation()
        web.stopLoading()
        web.removeFromSuperview()
        if let content = activity.contentView {
            content.subviews.forEach { $0.removeFromSuperview() }
            let result = NSHostingView(rootView: HStack(spacing: 10) {
                Image(systemName: success ? "heart.fill" : "exclamationmark.circle")
                    .foregroundStyle(success ? Color.pink : Color.secondary)
                if success {
                    Text(L("Нравится в Pinterest")).font(.body.weight(.medium))
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Фото в библиотеке")).font(.body.weight(.medium))
                        Text(L("Проверьте лайк через меню")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.frame(width: content.bounds.width, height: content.bounds.height)
             .background(Color(nsColor: .windowBackgroundColor)))
            result.frame = content.bounds
            content.addSubview(result)
            try await Task.sleep(for: .milliseconds(success ? 900 : 2400))
        }
        return success
    }

    private func complete(in web: WKWebView, pin: PinCandidate) async throws -> Bool {
        var deadline = ContinuousClock.now + .seconds(18)
        web.load(URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 14))
        var sent = false
        var ready = false
        var confirmed = false
        while !failed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(confirmed ? 1000 : 350))
            guard !failed, !web.isLoading, web.url != nil else { continue }
            // Let the pin hydrate before touching the control, then only observe.
            // Never repeat a click, even when the response is delayed or unclear.
            let state = try await Self.inspect(web, pin: pin, perform: ready && !sent)
            switch state {
            case .blocked: return false
            case .sent:
                sent = true
                deadline = .now + .seconds(5)
            case .confirmed where confirmed: return true
            default: break
            }
            ready = state == .ready
            confirmed = state == .confirmed
        }
        return false
    }

    // Pinterest only finishes rendering its controls in a visible WebKit
    // window. Give the user a non-activating progress panel for this action.
    private static func showActivity(_ web: WKWebView) -> NSPanel {
        let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let box = CGRect(x: frame.maxX - 240, y: frame.maxY - 66, width: 224, height: 50)
        let panel = NSPanel(contentRect: box, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
        let content = NSView(frame: CGRect(origin: .zero, size: box.size))
        content.wantsLayer = true
        content.layer?.cornerRadius = 16
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        panel.contentView = content
        web.setAccessibilityElement(false)
        web.setAccessibilityHidden(true)
        content.addSubview(web)
        let progress = NSHostingView(rootView: HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(L("Отметка в Pinterest…")).font(.body.weight(.medium))
        }.frame(width: box.width, height: box.height).background(Color(nsColor: .windowBackgroundColor)))
        progress.frame = content.bounds
        content.addSubview(progress)
        panel.orderFrontRegardless()
        return panel
    }

    // Pinterest localizes the host after sign-in. Never follow a different pin.
    private static func matches(_ url: URL?, page: URL) -> Bool {
        guard let url, PinImage.https(url), let host = url.host, url.query == nil, url.fragment == nil,
              url.path(percentEncoded: true) == page.path(percentEncoded: true) else { return false }
        return host.wholeMatch(of: #/(?:(?:www|m|[a-z]{2})\.)?pinterest\.com/#) != nil
    }

    static func inspect(_ web: WKWebView, pin: PinCandidate, perform: Bool) async throws -> State {
        try Task.checkCancellation()
        guard let page = pin.page, let id = pin.pinID, let url = web.url, matches(url, page: page), !web.isLoading else { return .blocked }
        let raw = try await web.callAsyncJavaScript(check, arguments: ["pinID": id, "perform": perform],
                                                    in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard web.url == url, !web.isLoading, let value = raw as? String else { return .blocked }
        return State(rawValue: value) ?? .blocked
    }

    private static let check = #"""
    if (window !== window.top || !/^https:\/\/(?:(?:www|m|[a-z]{2})\.)?pinterest\.com$/.test(location.origin) ||
        location.pathname !== "/pin/" + pinID + "/") return "blocked";
    if (document.querySelector('dialog[open],[role="dialog"][aria-modal="true"],[data-test-id="login-modal"],' +
        '[data-test-id="signup-modal"],[data-test-id*="captcha" i],form input[type="password"]')) return "blocked";
    const controls = document.querySelectorAll('button[data-test-id="react-button"],button[data-test-id="unreact-button"],' +
        'button[data-test-id="remove-reaction-button"]');
    if (!controls.length) return "waiting";
    if (controls.length !== 1) return "blocked";
    const button = controls[0];
    if (!button.checkVisibility({opacityProperty: true, visibilityProperty: true}) || button.closest('[hidden],[aria-hidden="true"]') || getComputedStyle(button).visibility !== 'visible' ||
        getComputedStyle(button).display === 'none') return "waiting";
    // The entire closeup, including its own action bar, can be a grid item.
    // Require that bar to be closer than any recommendation or nested card.
    const bar = button.closest('[data-test-id="closeup-action-items"],[data-grid-item],[data-test-id="pinWrapper"]');
    if (!bar || bar.dataset.testId !== "closeup-action-items" || button.disabled ||
        button.closest('[aria-disabled="true"],[inert],a[href]')) return "blocked";
    const owner = button.closest('[data-pin-id],[data-test-pin-id]');
    if (owner && (owner.dataset.pinId || owner.dataset.testPinId) !== pinID) return "blocked";
    const label = (button.getAttribute('aria-label') || '').toLowerCase().trim();
    const pressed = button.getAttribute("aria-pressed");
    if (button.dataset.testId !== "react-button" || pressed === "true" ||
        /^(remove (your )?reaction|unreact|unlike|убрать реакцию|удалить реакцию|отменить реакцию|больше не нравится|取消赞|取消点赞|移除回应|移除心情)$/.test(label))
        return "confirmed";
    if ((pressed !== null && pressed !== "false") || !/^(react|like|отреагировать|нравится|点赞|赞)$/.test(label)) return "blocked";
    // Some versions use the same label for both states. A colored heart or a
    // selected control without an explicit state should be checked by the user.
    if (pressed === null) {
        const icon = button.querySelector('svg');
        const rgb = icon && getComputedStyle(icon).color.match(/\d+/g);
        if (button.matches('[aria-checked=true],[data-selected=true],[data-state=active]') ||
            (rgb && Number(rgb[0]) > Number(rgb[1]) + 60)) return "blocked";
    }
    if (!perform) return "ready";
    button.click();
    return "sent";
    """#

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !failed, !action.shouldPerformDownload, let frame = action.targetFrame else { return .cancel }
        if !frame.isMainFrame { return .cancel }
        guard Self.matches(action.request.url, page: page), action.request.httpMethod == "GET" else {
            failed = true
            return .cancel
        }
        return .allow
    }

    func webView(_ view: WKWebView, decidePolicyFor navigation: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard navigation.isForMainFrame else { return .cancel }
        guard let response = navigation.response as? HTTPURLResponse, Self.matches(response.url, page: page),
              (200...299).contains(response.statusCode), response.mimeType == "text/html",
              response.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") != true else {
            failed = true
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed = true }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed = true }
}
