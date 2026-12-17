import SwiftUI
import AppKit
import WebKit

// The site manages authentication. The native reader only asks for visible
// links and image attributes, never page source, cookies, or form values.
@MainActor
final class PinterestBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKDownloadDelegate {
    private static let home = URL(string: "https://www.pinterest.com/")!
    private static let profile = UUID(uuidString: "D3EB7F25-554F-4FA0-8AD8-C47B98405020")!
    let quick = PinActions()
    private let folder: URL
    private var dataStore: WKWebsiteDataStore?
    private var callback: ((URL) -> Void)?
    private var active = false
    var onSignOut: (() -> Void)?

    func rotationFeed(useOpenPage: Bool) async throws -> [PinCandidate] {
        guard !clearing else { throw PinImage.Problem.source }
        if useOpenPage {
            guard active, let web, !web.isLoading, PinFeed.isHome(web.url) else { return [] }
            return try await PinFeed.candidates(web)
        }
        try Task.checkCancellation()
        guard !clearing else { throw PinImage.Problem.source }
        let store = dataStore ?? WKWebsiteDataStore(forIdentifier: Self.profile)
        dataStore = store
        return try await PinFeedLoader.candidates(store: store)
    }

    func react(to pin: PinCandidate) async throws -> Bool {
        guard !clearing, pin.page != nil else { return false }
        let store = dataStore ?? WKWebsiteDataStore(forIdentifier: Self.profile)
        dataStore = store
        return try await PinReaction.send(to: pin, store: store)
    }

    func openPin(_ pin: PinCandidate, onImport: @escaping (URL) -> Void) {
        guard !clearing, let page = pin.page else { return }
        show(loadHome: false, onImport: onImport)
        message = nil
        web?.load(URLRequest(url: page))
    }

    private var backObserver: NSKeyValueObservation?
    private var download: WKDownload?
    private var destination: URL?
    private var pending: ((URL?) -> Void)?
    private var watchdog: Task<Void, Never>?
    private var validation: Task<Void, Never>?
    @Published private(set) var web: WKWebView?
    @Published private(set) var canGoBack = false
    @Published private(set) var loading = false
    @Published private(set) var clearing = false
    @Published private(set) var working = false
    @Published var confirmDownload = false
    @Published var message: String?

    init(store: WKWebsiteDataStore? = nil, folder: URL = PinImage.folder) {
        dataStore = store
        self.folder = folder
        super.init()
    }

    func show(loadHome: Bool = true, onImport: @escaping (URL) -> Void) {
        active = true
        callback = onImport
        guard !clearing else { return }
        if let web {
            web.setAllMediaPlaybackSuspended(false, completionHandler: nil)
            return
        }
        // Keep this web view in the model across tab changes, including its
        // current feed position. The persistent profile is private to this tab.
        let config = WKWebViewConfiguration()
        let store = dataStore ?? WKWebsiteDataStore(forIdentifier: Self.profile)
        dataStore = store
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        quick.configure(config)
        let browser = WKWebView(frame: .zero, configuration: config)
        quick.attach(browser)
        browser.navigationDelegate = self
        browser.allowsBackForwardNavigationGestures = true
        browser.allowsLinkPreview = false
        backObserver = browser.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
            Task { @MainActor in
                guard let self, self.web === view else { return }
                self.canGoBack = view.canGoBack
            }
        }
        web = browser
        if loadHome { home() }
    }

    func home() {
        message = nil
        web?.load(URLRequest(url: Self.home))
    }

    func back() { message = nil; web?.goBack() }

    func refresh() {
        message = nil
        if web?.url == nil { home() } else { web?.reload() }
    }

    func hide() {
        quick.leave()
        active = false
        web?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        if confirmDownload { cancelDownload() }
    }

    func suspend() {
        active = false
        callback = nil
        releasePage()
    }

    private func releasePage() {
        quick.detach()
        cancelDownload()
        backObserver = nil
        web?.navigationDelegate = nil
        web?.stopLoading()
        web = nil
        loading = false
        canGoBack = false
        message = nil
    }

    func clearProfile() {
        guard !clearing, let dataStore else { return }
        onSignOut?()
        clearing = true
        releasePage()
        dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            guard let self else { return }
            self.clearing = false
            if self.active, let callback = self.callback { self.show(onImport: callback) }
        }
    }

    private func trustedFrame(_ frame: WKFrameInfo, in view: WKWebView) -> Bool {
        let origin = frame.securityOrigin
        return web === view && active && frame.isMainFrame && PinImage.site(view.url) &&
            origin.protocol == "https" && [0,443].contains(origin.port) && origin.host == view.url?.host
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = action.request.url
        if action.shouldPerformDownload || url?.scheme == "blob" {
            guard trustedFrame(action.sourceFrame, in: webView), PinImage.allowed(url, page: webView.url)
            else { return .cancel }
            return .download
        }
        // Pinterest can embed login and CAPTCHA frames. They cannot start
        // imports or redirect the main view away from Pinterest.
        if action.targetFrame?.isMainFrame == false {
            return PinImage.https(url) || url?.absoluteString == "about:blank" ? .allow : .cancel
        }
        if PinImage.site(url) {
            if action.targetFrame == nil {
                if active { webView.load(action.request) }
                return .cancel
            }
            return .allow
        }
        if trustedFrame(action.sourceFrame, in: webView), PinImage.allowed(url, page: webView.url) {
            return .download
        }
        if active && action.navigationType == .linkActivated {
            message = L("В этой вкладке открываются только страницы Pinterest.")
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let value = response.response
        if !response.isForMainFrame {
            return response.canShowMIMEType && (PinImage.https(value.url) || value.url?.absoluteString == "about:blank") ? .allow : .cancel
        }
        let disposition = (value as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        if disposition?.lowercased().contains("attachment") == true || !response.canShowMIMEType {
            guard active, PinImage.allowed(value.url, page: webView.url), PinImage.accepts(value) else { return .cancel }
            return .download
        }
        return PinImage.site(value.url) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        quick.leave()
        loading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading = false
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
        message = L("Не удалось открыть Pinterest. Проверьте соединение и обновите страницу.")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        message = L("Страница закрылась. Обновите Pinterest.")
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        begin(download, in: webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        begin(download, in: webView)
    }

    private func begin(_ item: WKDownload, in view: WKWebView) {
        loading = false
        guard !working, trustedFrame(item.originatingFrame, in: view),
              PinImage.allowed(item.originalRequest?.url, page: view.url) else {
            item.cancel(nil)
            if !working { message = PinImage.Problem.source.errorDescription }
            return
        }
        working = true
        message = nil
        download = item
        item.delegate = self
        watchdog = Task { [weak self, weak item] in
            let deadline = ContinuousClock.now + .seconds(90)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, let item, self.download === item else { return }
                if max(item.progress.completedUnitCount, item.progress.totalUnitCount) > Int64(PinImage.maxBytes) {
                    self.cancelDownload(.size)
                    return
                }
                if ContinuousClock.now >= deadline {
                    self.cancelDownload(.interrupted)
                    return
                }
            }
        }
    }

    func download(_ download: WKDownload, decidedPolicyForHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> WKDownload.RedirectPolicy {
        guard self.download === download, PinImage.https(request.url),
              PinImage.allowed(request.url, page: web?.url) else { return .cancel }
        return .allow
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard self.download === download else { completionHandler(nil); return }
        guard let web, trustedFrame(download.originatingFrame, in: web),
              PinImage.allowed(response.url ?? download.originalRequest?.url, page: web.url),
              PinImage.accepts(response) else {
            completionHandler(nil)
            cancelDownload(.format)
            return
        }
        guard response.expectedContentLength <= Int64(PinImage.maxBytes) else {
            completionHandler(nil)
            cancelDownload(.size)
            return
        }
        // Never trust a filename from the page. A late programmatic blob click
        // may have lost WebKit's user-gesture flag, so confirm those explicitly.
        pending = completionHandler
        if download.isUserInitiated { approve() }
        else { confirmDownload = true }
    }

    func approve() {
        guard let handler = pending else { return }
        pending = nil
        confirmDownload = false
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("Pinterest-" + UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let target = stage.appendingPathComponent("pin")
            destination = target
            handler(target)
        } catch {
            handler(nil)
            cancelDownload(.save)
        }
    }

    func cancelDownload(_ problem: PinImage.Problem? = nil) {
        let reply = pending
        pending = nil
        confirmDownload = false
        watchdog?.cancel()
        watchdog = nil
        validation?.cancel()
        validation = nil
        download?.delegate = nil
        if let reply { reply(nil) } else { download?.cancel(nil) }
        download = nil
        if let file = destination { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        destination = nil
        working = false
        if let problem { message = problem.errorDescription }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard self.download === download else { return }
        cancelDownload(.interrupted)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard self.download === download, let file = destination else { return }
        download.delegate = nil
        self.download = nil
        watchdog?.cancel()
        watchdog = nil
        let worker = Task.detached(priority: .userInitiated) { [folder] in
            try PinImage.save(file, in: folder)
        }
        validation = Task { [weak self] in
            let result = await withTaskCancellationHandler(operation: { await worker.result },
                                                            onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled, self.destination == file else { return }
            // The import callback uses the current task's cancellation state
            // while scanning the file. Do not cancel our own completion task.
            self.validation = nil
            self.cancelDownload()
            switch result {
            case .success(let url): self.callback?(url)
            case .failure(let error): self.message = ((error as? PinImage.Problem) ?? .save).errorDescription
            }
        }
    }
}

private struct PinPage: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct PinterestView: View {
    let model: LibraryModel
    @ObservedObject private var browser: PinterestBrowser
    @ObservedObject private var quick: PinActions
    @State private var showHelp = false
    @State private var clear = false

    init(model: LibraryModel) {
        self.model = model
        browser = model.pinterest
        quick = model.pinterest.quick
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Pinterest").font(.system(size: 27, weight: .bold)).kerning(-0.65)
                Spacer()
                PinRotationControl(model: model)
                if quick.busy {
                    ProgressView().controlSize(.small)
                    Button(L("Отменить")) { quick.cancel() }
                } else if browser.working {
                    ProgressView().controlSize(.small)
                    Button(L("Отменить")) { browser.cancelDownload() }
                } else if browser.loading {
                    ProgressView().controlSize(.small)
                }
                Button { browser.back() } label: { Label(L("Назад"), systemImage: "chevron.left") }
                    .disabled(!browser.canGoBack).help(L("Назад"))
                Button { browser.home() } label: { Label(L("В ленту"), systemImage: "house") }.help(L("Главная лента"))
                Button { browser.refresh() } label: { Label(L("Обновить"), systemImage: "arrow.clockwise") }.help(L("Обновить"))
                Button { showHelp = true } label: { Label(L("Справка"), systemImage: "info.circle") }
                    .help(L("Как добавить обои"))
                    .popover(isPresented: $showHelp) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("Как добавить обои")).font(.headline)
                            Text(L("Наведите указатель на фото в ленте. Нажмите на монитор, чтобы установить обои, или на значок кадрирования, чтобы открыть редактор."))
                            Text(L("Для лучшего качества откройте сам пин. Можно также выбрать «… → Скачать изображение», если эта команда доступна."))
                                .foregroundStyle(.secondary)
                            Button(L("Выбрать фото из Finder…")) { showHelp = false; model.chooseFiles() }
                                .buttonStyle(.glassProminent).tint(aqua)
                        }.fixedSize(horizontal: false, vertical: true).frame(width: 285).padding(18)
                    }
                Menu {
                    Button(L("Выбрать фото из Finder…"), systemImage: "folder") { model.chooseFiles() }
                    Divider()
                    Button(L("Выйти из Pinterest на этом Mac…"), systemImage: "rectangle.portrait.and.arrow.right",
                           role: .destructive) { clear = true }
                } label: { Label(L("Действия"), systemImage: "ellipsis") }
                    .menuIndicator(.hidden).fixedSize().help(L("Действия Pinterest"))
            }
            .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
            .disabled(browser.clearing)
            .frame(height: 40).padding(.horizontal, 28).padding(.bottom, 16)

            if let message = quick.note ?? browser.message {
                HStack {
                    Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { browser.message = nil; quick.note = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel(L("Закрыть"))
                }.padding(.horizontal, 28).padding(.bottom, 12)
            }
            Group {
                if let web = browser.web {
                    PinPage(web: web).id(ObjectIdentifier(web))
                        .overlay {
                            if !browser.working {
                                PinQuickButtons(actions: quick) { [weak model] url, install in
                                    model?.importPin(url, install: install)
                                }
                            }
                        }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(.rect(cornerRadius: 18))
            .padding(.horizontal, 15).padding(.bottom, 12)
        }
        .onAppear { browser.show { [weak model] url in model?.importPin(url) } }
        .onDisappear { browser.hide() }
        .alert(L("Выйти из Pinterest?"), isPresented: $clear) {
            Button(L("Отмена"), role: .cancel) {}
            Button(L("Выйти"), role: .destructive) { browser.clearProfile() }
        } message: {
            Text(L("Данные сайта удалятся только из Liquid Engine. Скачанные фото останутся в библиотеке."))
        }
        .alert(L("Добавить фото из Pinterest?"), isPresented: $browser.confirmDownload) {
            Button(L("Отмена"), role: .cancel) { browser.cancelDownload() }
            Button(L("Скачать")) { browser.approve() }
        } message: {
            Text(L("Фото сохранится в библиотеке и откроется в редакторе."))
        }
    }
}
