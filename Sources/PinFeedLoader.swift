import WebKit

/// One short-lived home-page load using the Pinterest tab's own WebKit profile.
/// The reader never drives the visible tab or follows individual pins.
@MainActor
final class PinFeedLoader: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let home = URL(string: "https://www.pinterest.com/")!

    static func load(store: WKWebsiteDataStore) async throws -> [URL] {
        try await candidates(store: store).map(\.url)
    }

    static func candidates(store: WKWebsiteDataStore) async throws -> [PinCandidate] {
        try await candidates(store: store, timeout: .seconds(18)) { view in
            view.load(URLRequest(url: home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 16))
        }
    }

    // Tests supply an offline page and short deadline using the same lifecycle.
    static func load(store: WKWebsiteDataStore, timeout: Duration,
                     start: (WKWebView) -> Void) async throws -> [URL] {
        try await candidates(store: store, timeout: timeout, start: start).map(\.url)
    }

    static func candidates(store: WKWebsiteDataStore, timeout: Duration,
                           start: (WKWebView) -> Void) async throws -> [PinCandidate] {
        try Task.checkCancellation()
        let loader = PinFeedLoader(store: store)
        return try await loader.run(timeout: timeout, start: start)
    }

    private let web: WKWebView
    private var reply: CheckedContinuation<[PinCandidate], Error>?
    private var sampling: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var available = [URL: PinCandidate]()

    private init(store: WKWebsiteDataStore) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.inactiveSchedulingPolicy = .throttle
        config.mediaTypesRequiringUserActionForPlayback = .all
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
    }

    private func run(timeout: Duration, start: (WKWebView) -> Void) async throws -> [PinCandidate] {
        defer {
            deadline?.cancel()
            sampling?.cancel()
            web.navigationDelegate = nil
            web.uiDelegate = nil
            web.stopLoading()
        }
        let result: [PinCandidate] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                self.reply = reply
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    guard let self else { return }
                    finish(available.isEmpty ? .failure(PinImage.Problem.interrupted) : .success(Array(available.values)))
                }
                start(web)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finish(.failure(CancellationError())) }
        }
        try Task.checkCancellation()
        return result
    }

    private func finish(_ result: Result<[PinCandidate], Error>) {
        guard let reply else { return }
        self.reply = nil
        reply.resume(with: result)
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard reply != nil, let frame = action.targetFrame, !action.shouldPerformDownload else { return .cancel }
        let url = action.request.url
        if !frame.isMainFrame {
            return PinImage.site(url) || url?.absoluteString == "about:blank" ? .allow : .cancel
        }
        guard PinFeed.isHome(url), action.request.httpMethod == "GET" else {
            finish(.failure(PinImage.Problem.source))
            return .cancel
        }
        return .allow
    }

    func webView(_ view: WKWebView, decidePolicyFor navigation: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard reply != nil else { return .cancel }
        let response = navigation.response
        if !navigation.isForMainFrame {
            return navigation.canShowMIMEType && (PinImage.site(response.url) || response.url?.absoluteString == "about:blank") ? .allow : .cancel
        }
        let http = response as? HTTPURLResponse
        guard PinFeed.isHome(response.url), navigation.canShowMIMEType, response.mimeType == "text/html",
              http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") != true else {
            finish(.failure(PinImage.Problem.source))
            return .cancel
        }
        if let http, !(200...299).contains(http.statusCode) {
            finish(.failure(PinImage.Problem.interrupted))
            return .cancel
        }
        return .allow
    }

    func webView(_ view: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        sampling?.cancel()
        available.removeAll()
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard reply != nil else { return }
        sampling?.cancel()
        sampling = Task { [weak self] in
            // The first grid may be replaced by an equally large personalized
            // grid after navigation. Sample twice before accepting a full page.
            for delay in [0, 500, 1200, 2400, 4000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, reply != nil, !Task.isCancelled else { return }
                do {
                    let photos = try await PinFeed.candidates(web, background: true)
                    guard !Task.isCancelled, reply != nil else { return }
                    for photo in photos {
                        // Pinterest may attach the card link after the image has loaded.
                        if let old = available[photo.url] {
                            if old.pinID == nil && photo.pinID != nil { available[photo.url] = photo }
                        } else if available.count < 128 {
                            available[photo.url] = photo
                        }
                    }
                    if delay > 0 && available.count >= 6 {
                        finish(.success(Array(available.values)))
                        return
                    }
                } catch {
                    if !Task.isCancelled { finish(.failure(PinImage.Problem.source)) }
                    return
                }
            }
            guard let self else { return }
            finish(.success(Array(available.values)))
        }
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(PinImage.Problem.interrupted))
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(PinImage.Problem.interrupted))
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        finish(.failure(PinImage.Problem.interrupted))
    }

    func webView(_ view: WKWebView, respondTo challenge: URLAuthenticationChallenge) async ->
        (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
    }

    func webView(_ view: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }
}
