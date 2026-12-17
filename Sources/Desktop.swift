import AppKit
import AVFoundation
import UniformTypeIdentifiers
import WebKit

private struct DesktopError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// Keep all AppKit and playback state on the main actor. No display link, timer,
// repeated window enumeration or per-frame CPU image conversion.
@MainActor
final class DesktopEngine: NSObject {
    var onHomeSpaceChange: ((Bool) -> Void)?
    var onError: ((String) -> Void)?

    private var target: Set<CGDirectDisplayID> = []
    private var surfaces = [CGDirectDisplayID: DesktopSurface]()
    private var content: DesktopContent?
    private var paused = false
    private var atHome: Bool?
    private var settle: Task<Void, Never>?
    private var photoFitTask: Task<Void, Never>?
    private let isCurrent: @MainActor (NSWindow) -> Bool
    private var revision = 0
    private var effects = WallpaperEffects()
    private var notchShading = false
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var pointerUpdate = 0.0
    private var pointerInterval = 1.0 / 30

    init(isCurrent: @escaping @MainActor (NSWindow) -> Bool = { $0.isOnActiveSpace }) {
        self.isCurrent = isCurrent
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reconcile),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func apply(url: URL, kind: WallpaperKind, displays: Set<CGDirectDisplayID> = [],
               scene: LiveScene? = nil, options: WallpaperEffects = .init(),
               automatic: Bool = false, preserveSpace: Bool = false, fitPhoto: Bool = false,
               canCommit: () -> Bool = { true }) async throws {
        revision &+= 1
        let request = revision
        let next: DesktopContent
        if let scene { next = .scene(scene) }
        else { next = try await DesktopContent.prepare(url: url, kind: kind, fitPhoto: fitPhoto) }
        try Task.checkCancellation()
        guard request == revision, canCommit() else { throw CancellationError() }
        // A scheduled switch may finish preparing after a swipe or a manual pause.
        if automatic && (paused || !surfaces.values.contains(where: { isCurrent($0.homeSpace) })) {
            throw CancellationError()
        }
        // Only a new selection binds playback to the currently active Space.
        // Screen reconfiguration and focus changes must never rebind it.
        photoFitTask?.cancel()
        photoFitTask = nil
        target = displays
        content = next
        effects = options.normalized.desktopStyle
        for (id, surface) in surfaces where target.isEmpty || target.contains(id) {
            if !automatic && !preserveSpace && !isCurrent(surface.homeSpace) { surface.bindToCurrentSpace() }
            surface.install(next, options: effects)
        }
        reconcile()
    }

    func setPhotoFit(_ enabled: Bool) {
        if enabled, photoFitTask != nil { return }
        photoFitTask?.cancel()
        photoFitTask = nil
        guard case .image(let source, let background) = content, enabled != (background != nil) else { return }
        guard enabled else {
            replaceBackdrop(nil, for: source)
            return
        }
        photoFitTask = Task { [weak self] in
            let background = try? await PhotoFraming.blurredBackdrop(source)
            guard !Task.isCancelled else { return }
            self?.photoFitTask = nil
            guard let background else { return }
            self?.replaceBackdrop(background, for: source)
        }
    }

    private func replaceBackdrop(_ backdrop: CGImage?, for source: CGImage) {
        guard case .image(let current, _) = content, current === source else { return }
        content = .image(source, backdrop: backdrop)
        for surface in surfaces.values { surface.setBackdrop(backdrop) }
        syncPointer()
    }

    func setNotchShading(_ enabled: Bool) {
        guard enabled != notchShading else { return }
        notchShading = enabled
        reconcile()
    }

    func setEffects(_ options: WallpaperEffects) {
        effects = options.normalized.desktopStyle
        for surface in surfaces.values { surface.update(effects) }
        syncPointer()
    }

    private func syncPointer() {
        let rate = GraphicsSettings.pointerHz
        pointerInterval = 1 / Double(max(1, rate))
        let needed = rate > 0 && surfaces.values.contains(where: { $0.followsPointer })
        if needed && localMonitor == nil {
            let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                self?.move()
                return event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in self?.move() }
            move()
        } else if !needed {
            if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        }
    }

    private func move() {
        let time = CACurrentMediaTime()
        guard time - pointerUpdate >= pointerInterval else { return }
        pointerUpdate = time
        let point = NSEvent.mouseLocation
        for surface in surfaces.values where surface.followsPointer { surface.setPointer(point) }
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        updatePlayback()
    }

    func stop(preservingPreparation: Bool = false) {
        if !preservingPreparation { revision &+= 1 }
        settle?.cancel()
        photoFitTask?.cancel()
        photoFitTask = nil
        content = nil
        surfaces.values.forEach { $0.close() }
        surfaces.removeAll()
        updatePlayback()
    }

    @objc private func reconcile() {
        guard let content else { return }
        var keep = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  target.isEmpty || target.contains(id) else { continue }
            keep.insert(id)
            if let surface = surfaces[id] {
                surface.configure(screen: screen, shading: notchShading)
            } else {
                let surface = DesktopSurface(frame: screen.frame)
                surface.configure(screen: screen, shading: notchShading)
                surface.onError = { [weak self] in self?.onError?($0) }
                surfaces[id] = surface
                surface.install(content, options: effects)
                surface.window.orderFrontRegardless()
            }
        }
        for id in surfaces.keys where !keep.contains(id) {
            surfaces.removeValue(forKey: id)?.close()
        }
        updatePlayback()
    }

    @objc private func spaceChanged() {
        guard !surfaces.isEmpty else { return }
        updatePlayback()
        // Mission Control may send its notification before WindowServer finishes
        // updating the active Space on every display. One recheck, no polling.
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.updatePlayback()
        }
    }

    private func updatePlayback() {
        var any = false
        for surface in surfaces.values {
            let home = isCurrent(surface.homeSpace)
            surface.run(home && !paused)
            any = any || home
        }
        syncPointer()
        if any != atHome {
            atHome = any
            onHomeSpaceChange?(any)
        }
    }
}

private enum DesktopContent {
    case video(AVAsset, AVVideoComposition?)
    case image(CGImage, backdrop: CGImage?)
    case scene(LiveScene)
    case web(URL, WKContentRuleList)

    @MainActor static func prepare(url: URL, kind: WallpaperKind, fitPhoto: Bool) async throws -> DesktopContent {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              FileManager.default.isReadableFile(atPath: url.path) else {
            throw DesktopError(L("Файл обоев недоступен. Проверьте путь и подключение диска."))
        }
        switch kind {
        case .video:
            let source = AVURLAsset(url: url, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
            ])
            do {
                let (playable, duration) = try await source.load(.isPlayable, .duration)
                guard playable, duration.isNumeric, duration.seconds > 0,
                      let track = try await source.loadTracks(withMediaType: .video).first,
                      try await track.load(.isPlayable) else { throw URLError(.cannotDecodeContentData) }
                let fps = GraphicsSettings.videoFPS
                if try await source.loadTracks(withMediaType: .audio).isEmpty {
                    return .video(source, await VideoFrameRate.composition(for: source, fps: fps, source: track))
                }

                // Strip audio from the playback timeline without re-encoding.
                let composition = AVMutableComposition()
                guard let video = composition.addMutableTrack(withMediaType: .video,
                    preferredTrackID: kCMPersistentTrackID_Invalid) else { throw URLError(.cannotDecodeContentData) }
                let (range, transform) = try await track.load(.timeRange, .preferredTransform)
                guard range.duration.isNumeric, range.duration.seconds > 0 else { throw URLError(.cannotDecodeContentData) }
                try video.insertTimeRange(range, of: track, at: .zero)
                video.preferredTransform = transform
                return .video(composition, await VideoFrameRate.composition(for: composition, fps: fps, source: track))
            } catch {
                throw DesktopError(L("Видео не удалось открыть. Попробуйте MP4 или MOV с кодеком H.264 или HEVC."))
            }
        case .image:
            // Decode once for all displays. The editor can crop into a large
            // original, so retain more detail than a screen-sized thumbnail.
            let photo = try await PhotoFraming.preview(url, maxPixelSize: GraphicsSettings.advanced.photoSize)
            let backdrop = fitPhoto ? try await PhotoFraming.blurredBackdrop(photo) : nil
            return .image(photo, backdrop: backdrop)
        case .web:
            return .web(url, try await LocalPage.rules(for: url))
        default:
            throw DesktopError(L("Этот тип обоев не поддерживается."))
        }
    }
}

@MainActor
final class DesktopCanvas: NSView {
    // AppKit owns the backing layer's contents. Use a child layer for images
    // and paused WebKit frames so a redraw or screen resize cannot erase them.
    private var frameLayer: CALayer?

    func showFrame(_ image: CGImage?, framing: PhotoFraming? = nil, backdrop: CGImage? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frameLayer?.removeFromSuperlayer()
        frameLayer = nil
        guard let image else { return }
        let still = CALayer()
        if let framing {
            let layout = framing.layout(image: CGSize(width: image.width, height: image.height),
                                        viewport: bounds.size)
            still.anchorPoint = .zero
            still.bounds = CGRect(origin: .zero, size: layout.size)
            still.setAffineTransform(layout.transform(in: bounds.size))
        } else {
            still.frame = bounds
            still.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        }
        GraphicsSettings.smooth(still)
        still.contentsGravity = backdrop == nil ? .resizeAspectFill : .resizeAspect
        still.contents = image
        let root: CALayer
        if let backdrop {
            let ambient = CALayer()
            ambient.frame = bounds
            ambient.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            ambient.contentsGravity = .resizeAspectFill
            ambient.contents = backdrop
            ambient.masksToBounds = true
            ambient.addSublayer(still)
            root = ambient
        } else {
            root = still
        }
        layer?.insertSublayer(root, at: 0)
        frameLayer = root
    }
}

@MainActor
private final class DesktopSurface {
    let window: NSWindow
    private(set) var homeSpace: NSWindow
    var onError: ((String) -> Void)?
    private let host = NSView()
    private let canvas = DesktopCanvas()
    private var effects: EffectRenderer?
    private var options = WallpaperEffects()
    private var live: LiveRenderer?
    private var photo: CGImage?
    private var backdrop: CGImage?
    private var photoTask: Task<Void, Never>?
    private var displayScale: CGFloat = 1
    private var notch: CAGradientLayer?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var observation: NSKeyValueObservation?
    private var page: LocalPage?
    private var running: Bool?

    init(frame: NSRect) {
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        homeSpace = Self.anchor(for: frame)
        window.isReleasedWhenClosed = false
        window.canHide = false
        window.hidesOnDeactivate = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.hasShadow = false
        window.animationBehavior = .none
        window.backgroundColor = .black
        window.isOpaque = true
        window.contentView = host
        host.wantsLayer = true
        host.layer?.masksToBounds = true
        canvas.autoresizingMask = [.width,.height]
        canvas.frame = host.bounds
        canvas.wantsLayer = true
        host.addSubview(canvas)
        canvas.layer?.masksToBounds = true
    }

    // A window joining every Space always reports isOnActiveSpace. Keep a
    // separate transparent, click-through point behind it on the Space where
    // playback began. Other desktops retain the current still frame.
    private static func anchor(for frame: NSRect) -> NSWindow {
        let marker = NSWindow(contentRect: NSRect(x: frame.midX, y: frame.midY, width: 1, height: 1),
                              styleMask: .borderless, backing: .buffered, defer: false)
        marker.isReleasedWhenClosed = false
        marker.animationBehavior = .none
        marker.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        marker.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenNone]
        marker.isExcludedFromWindowsMenu = true
        marker.ignoresMouseEvents = true
        marker.hasShadow = false
        marker.canHide = false
        marker.hidesOnDeactivate = false
        marker.isOpaque = false
        marker.backgroundColor = .clear
        marker.orderFrontRegardless()
        return marker
    }

    func bindToCurrentSpace() {
        homeSpace.close()
        homeSpace = Self.anchor(for: window.frame)
    }

    func configure(screen: NSScreen, shading: Bool) {
        let frame = screen.frame
        if window.frame != frame || displayScale != screen.backingScaleFactor {
            displayScale = screen.backingScaleFactor
            window.setFrame(frame, display: true)
            homeSpace.setFrameOrigin(NSPoint(x: frame.midX, y: frame.midY))
            host.layoutSubtreeIfNeeded()
            effects?.update(renderOptions)
            refreshPhoto()
        }
        let fraction = shading ? NotchShading.heightFraction(for: screen) : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard fraction > 0 else {
            notch?.removeFromSuperlayer()
            notch = nil
            return
        }
        if notch == nil {
            let gradient = CAGradientLayer()
            gradient.name = "NotchShading"
            gradient.zPosition = 3
            gradient.startPoint = CGPoint(x: 0.5, y: 1)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.colors = NotchShading.stops.map { CGColor(gray: 0, alpha: $0.opacity) }
            gradient.locations = NotchShading.stops.map { NSNumber(value: Double($0.location)) }
            host.layer?.addSublayer(gradient)
            notch = gradient
        }
        let height = host.bounds.height * fraction
        notch?.frame = CGRect(x: 0, y: host.bounds.height - height, width: host.bounds.width, height: height)
    }

    func setBackdrop(_ value: CGImage?) {
        guard photo != nil else { return }
        backdrop = value
        refreshPhoto()
        effects?.update(renderOptions)
    }

    private func refreshPhoto() {
        guard let photo else { return }
        photoTask?.cancel()
        photoTask = nil
        if let backdrop {
            canvas.showFrame(photo, backdrop: backdrop)
            return
        }
        let framing = options.framing ?? .init()
        // The same layout appears immediately even on a slow GPU. Replace it
        // only when the optional one-shot Retina render has completed.
        canvas.showFrame(photo, framing: framing)
        guard framing.upscale || framing.neural == true else { return }
        let pixels = CGSize(width: (canvas.bounds.width * displayScale).rounded(),
                            height: (canvas.bounds.height * displayScale).rounded())
        photoTask = Task { [weak self] in
            if framing.neural == true {
                do {
                    if let frame = try await framing.neuralEnhanced(photo, viewport: pixels), !Task.isCancelled {
                        self?.canvas.showFrame(frame)
                    }
                    return
                } catch is CancellationError {
                    return
                } catch {
                    // Keep the crop and use the standard Retina path if Core ML fails.
                }
            }
            var classic = framing
            classic.upscale = true
            guard let frame = try? await classic.enhanced(photo, viewport: pixels),
                  !Task.isCancelled else { return }
            self?.canvas.showFrame(frame)
        }
    }

    // Parallax zooms the entire canvas. Keep the saved crop and motion
    // options intact so that switching back restores the original layout.
    private var renderOptions: WallpaperEffects {
        guard backdrop != nil, options.parallax > 0 else { return options }
        var result = options
        result.parallax = 0
        return result
    }

    var followsPointer: Bool {
        running == true && (live?.needsPointer == true || (backdrop == nil && options.parallax > 0)
            || options.overlay?.needsPointer == true || options.hasPointerLayers)
    }

    func setPointer(_ point: NSPoint) {
        let rect = window.frame
        let x = min(1, max(-1, (point.x - rect.midX) * 2 / max(1, rect.width)))
        let y = min(1, max(-1, (point.y - rect.midY) * 2 / max(1, rect.height)))
        live?.setPointer(x: x, y: y)
        effects?.setPointer(x: x, y: y, cursorVisible: rect.contains(point))
    }

    func update(_ options: WallpaperEffects) {
        let speedChanged = self.options.speed != options.speed
        let photoChanged = self.options.framing != options.framing
        self.options = options
        if photoChanged, backdrop == nil { refreshPhoto() }
        effects?.update(renderOptions)
        live?.setSpeed(options.speed)
        if let player, speedChanged {
            player.defaultRate = Float(options.speed)
            if running == true { player.rate = Float(options.speed) }
        }
    }

    func install(_ content: DesktopContent, options: WallpaperEffects) {
        reset()
        guard let parent = host.layer, let layer = canvas.layer else { return }
        switch content {
        case .scene(let scene):
            live = LiveRenderer(scene: scene, host: layer, pointerEnabled: GraphicsSettings.pointerHz > 0)
        case .image(let image, let backdrop):
            photo = image
            self.backdrop = backdrop
            self.options.framing = options.framing
            refreshPhoto()
        case .video(let asset, let composition):
            let queue = AVQueuePlayer()
            queue.isMuted = true
            queue.defaultRate = Float(options.speed)
            queue.allowsExternalPlayback = false
            queue.preventsDisplaySleepDuringVideoPlayback = false
            let video = AVPlayerLayer(player: queue)
            video.videoGravity = .resizeAspectFill
            video.frame = canvas.bounds
            video.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            canvas.layer?.addSublayer(video)
            let template = VideoFrameRate.item(for: asset, composition: composition)
            let loop = AVPlayerLooper(player: queue, templateItem: template)
            player = queue
            looper = loop
            observation = loop.observe(\.status, options: [.initial, .new]) { [weak self] loop, _ in
                guard loop.status == .failed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.looper === loop else { return }
                    self.onError?(L("Не удалось продолжить воспроизведение. Проверьте доступность видео."))
                }
            }
        case .web(let file, let rules):
            page = LocalPage(file: file, rules: rules, canvas: canvas, onError: onError)
        }
        effects = EffectRenderer(host: parent, content: layer)
        update(options)
    }

    func run(_ value: Bool) {
        guard running != value else { return }
        running = value
        if value { player?.rate = Float(options.speed) } else { player?.pause() }
        effects?.setRunning(value)
        live?.setRunning(value)
        page?.run(value)
    }

    func close() {
        homeSpace.close()
        reset()
        window.close()
    }

    private func reset() {
        photoTask?.cancel()
        photoTask = nil
        photo = nil
        backdrop = nil
        observation = nil
        effects?.stop()
        effects = nil
        live?.stop()
        live = nil
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player = nil
        page?.stop()
        page = nil
        canvas.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        canvas.showFrame(nil)
        running = nil
    }
}

// Serve relative assets from a private origin. WebKit never receives permission
// to read file:// URLs. No persistent cookies, native bridge or remote scripts.
@MainActor
private final class LocalPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static var filters: WKContentRuleList?
    private let view: WKWebView
    private let canvas: DesktopCanvas
    private let entry: URL
    private let source: URL
    private let onError: ((String) -> Void)?
    private var running = false
    private var loaded = false
    private var detached = false

    static func rules(for file: URL) async throws -> WKContentRuleList {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard (1...16_777_216).contains(size), ["html", "htm"].contains(file.pathExtension.lowercased()),
              !((try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true) else {
            throw DesktopError(L("Выберите локальный HTML-файл размером до 16 МБ."))
        }
        if let filters { return filters }
        let policy = """
        [
          {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^liquidengine-local:"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}
        ]
        """
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "LiquidEngineOffline1", encodedContentRuleList: policy) else {
            throw DesktopError(L("Не удалось включить локальный режим WebKit."))
        }
        filters = list
        return list
    }

    init(file: URL, rules: WKContentRuleList, canvas: DesktopCanvas, onError: ((String) -> Void)?) {
        self.canvas = canvas
        self.onError = onError
        self.source = file
        self.entry = URL(string: "liquidengine-local://wallpaper/")!.appendingPathComponent(file.lastPathComponent)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.inactiveSchedulingPolicy = .suspend
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .audio
        configuration.userContentController.add(rules)
        configuration.userContentController.addUserScript(WKUserScript(source: """
            for (const key of ["RTCPeerConnection", "webkitRTCPeerConnection", "WebTransport", "open"]) {
                Object.defineProperty(globalThis, key, { value: undefined, configurable: false });
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.setURLSchemeHandler(LocalResources(root: file.deletingLastPathComponent()), forURLScheme: "liquidengine-local")
        view = WKWebView(frame: canvas.bounds, configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.autoresizingMask = [.width, .height]
        canvas.addSubview(view)
        view.load(URLRequest(url: entry))
    }

    func run(_ value: Bool) {
        running = value
        if value, detached {
            detached = false
            view.frame = canvas.bounds
            canvas.addSubview(view)
            view.setAllMediaPlaybackSuspended(false, completionHandler: nil)
            canvas.showFrame(nil)
        } else if !value, loaded, !detached {
            // Detaching combines with inactiveSchedulingPolicy to suspend page
            // layout and JavaScript. Retain the still frame while paused.
            view.takeSnapshot(with: nil) { [weak self] image, _ in
                guard let self, !self.running, !self.detached else { return }
                self.canvas.showFrame(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                self.view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
                self.view.removeFromSuperview()
                self.detached = true
            }
        }
    }

    func stop() {
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        view.removeFromSuperview()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url == entry && action.targetFrame?.isMainFrame == true && !action.shouldPerformDownload && !loaded
            ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        Task { [weak self, source] in
            let script = await Task.detached(priority: .userInitiated) { WebProperties.script(for: source) }.value
            guard let self else { return }
            if let script { _ = try? await webView.evaluateJavaScript(script) }
            self.run(self.running)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { onError?(L("Не удалось прочитать страницу обоев.")) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onError?(L("WebKit остановил веб-обои. Попробуйте выбрать их снова."))
    }
}

@MainActor
private final class LocalResources: NSObject, WKURLSchemeHandler {
    let root: URL
    var requests = [ObjectIdentifier: Task<Void, Never>]()
    init(root: URL) { self.root = root.resolvingSymlinksInPath() }

    nonisolated static func read(root: URL, url: URL) throws -> (URLResponse, Data) {
        let path = url.pathComponents.dropFirst()
        guard url.scheme == "liquidengine-local", url.host == "wallpaper", !path.isEmpty,
              path.allSatisfy({ !$0.hasPrefix(".") && !$0.contains("/") && !$0.contains("\0") }) else {
            throw URLError(.noPermissionsToReadFile)
        }
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw URLError(.cannotOpenFile) }
        defer { close(directory) }
        let fd = openat(directory, path.joined(separator: "/"), O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw URLError(.fileDoesNotExist) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let maxBytes = 64 * 1024 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maxBytes else {
            throw URLError(.cannotOpenFile)
        }
        let data = try handle.read(upToCount: maxBytes) ?? Data()
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let csp = "default-src 'none'; script-src liquidengine-local: 'unsafe-inline'; style-src liquidengine-local: 'unsafe-inline'; img-src liquidengine-local: data: blob:; media-src liquidengine-local: blob:; font-src liquidengine-local: data:; connect-src liquidengine-local:; base-uri 'none'; form-action 'none'; frame-src 'none'; worker-src 'none'"
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mime, "Content-Length": String(data.count),
            "Content-Security-Policy": csp, "Access-Control-Allow-Origin": "*", "X-DNS-Prefetch-Control": "off"
        ]) else { throw URLError(.cannotParseResponse) }
        return (response, data)
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let id = ObjectIdentifier(task)
        requests[id] = Task { [weak self, root] in
            defer { self?.requests[id] = nil }
            let result = await Task.detached { try LocalResources.read(root: root, url: url) }.result
            guard !Task.isCancelled, self != nil else { return }
            switch result {
            case .success(let (response, data)):
                task.didReceive(response)
                if !Task.isCancelled { task.didReceive(data) }
                if !Task.isCancelled { task.didFinish() }
            case .failure(let error):
                task.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        requests.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}
