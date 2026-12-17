import SwiftUI
import AVFoundation

@MainActor @Observable
final class EditorMedia {
    var still: CGImage?
    var video: AVPlayer?
    var scene: LiveScene?
    var cover = false
    var loading = true
    var size: CGSize {
        guard let still else { return .zero }
        return CGSize(width: still.width, height: still.height)
    }

    func load(_ item: Wallpaper) async {
        defer { loading = false }
        var url = item.url
        var kind = item.kind
        if kind == .scene {
            let input = url
            let worker = Task.detached(priority: .userInitiated) { () -> (LiveScene?, URL?, WallpaperKind) in
                if let live = try? SceneDecoder.layers(input) { return (live, nil, .scene) }
                if let file = try? SceneDecoder.resolve(input) { return (nil, file.url, file.kind) }
                return (nil, nil, .unknown)
            }
            let content = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            if let live = content.0 { scene = live; return }
            if let file = content.1 { url = file }
            kind = content.2
        }
        if kind == .video {
            let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
            if (try? await asset.load(.isPlayable)) == true, !Task.isCancelled {
                let composition = await VideoFrameRate.composition(for: asset, fps: GraphicsSettings.videoFPS)
                guard !Task.isCancelled else { return }
                let player = AVPlayer(playerItem: VideoFrameRate.item(for: asset, composition: composition))
                player.isMuted = true
                player.preventsDisplaySleepDuringVideoPlayback = false
                player.allowsExternalPlayback = false
                player.actionAtItemEnd = .pause
                video = player
                return
            }
        }
        if kind == .image {
            still = try? await PhotoFraming.preview(url, maxPixelSize: 4096)
        } else if let file = item.preview {
            cover = true
            still = await ThumbnailCache.load(file, size: 1600, video: false)
        }
    }

    func stop() {
        video?.pause()
        video = nil
        still = nil
        scene = nil
    }
}

struct EditorSurface: NSViewRepresentable {
    let media: EditorMedia
    let enhanced: CGImage?
    let options: WallpaperEffects
    let playing: Bool
    let position: CGPoint
    let cursorVisible: Bool

    final class Surface: NSView {
        let photo = NSView()
        let picture = CALayer()
        let playerLayer = AVPlayerLayer()
        var renderer: EffectRenderer?
        var live: LiveRenderer?
        var settings = WallpaperEffects()
        var image: CGImage?
        var processed = false
        override var mouseDownCanMoveWindow: Bool { false }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.backgroundColor = NSColor.black.cgColor
            photo.frame = bounds
            photo.wantsLayer = true
            photo.autoresizingMask = [.width,.height]
            addSubview(photo)
            GraphicsSettings.smooth(picture)
            photo.layer?.addSublayer(picture)
            photo.layer?.addSublayer(playerLayer)
            playerLayer.frame = bounds
            playerLayer.autoresizingMask = [.layerWidthSizable,.layerHeightSizable]
            playerLayer.videoGravity = .resizeAspectFill
            if let host = layer, let content = photo.layer { renderer = EffectRenderer(host: host, content: content) }
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            renderer?.update(settings)
            framePhoto()
        }
        func framePhoto() {
            guard let image, !bounds.isEmpty else { return }
            let frame = processed ? PhotoFraming() : settings.framing ?? .init()
            let layout = frame.layout(image: CGSize(width: image.width, height: image.height), viewport: bounds.size)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.bounds = CGRect(origin: .zero, size: layout.size)
            picture.position = CGPoint(x: layout.center.x, y: bounds.height - layout.center.y)
            picture.setAffineTransform(CGAffineTransform(rotationAngle: -layout.rotation * .pi / 180))
            picture.contents = image
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> Surface { .init(frame: NSRect(x: 0, y: 0, width: 600, height: 400)) }
    func updateNSView(_ view: Surface, context: Context) {
        if view.playerLayer.player !== media.video { view.playerLayer.player = media.video }
        if let video = media.video {
            let rate = playing ? Float(options.speed) : 0
            if video.rate != rate { video.rate = rate }
        }
        if let scene = media.scene, view.live == nil, let host = view.photo.layer {
            view.live = LiveRenderer(scene: scene, host: host)
        }
        view.live?.setSpeed(options.speed)
        view.live?.setRunning(playing)
        view.live?.setPointer(x: position.x, y: position.y)
        let picture = enhanced ?? media.still
        let changed = view.image !== picture || view.settings.framing != options.framing
        view.settings = options
        if changed {
            view.image = picture
            view.processed = enhanced != nil
            view.framePhoto()
        }
        view.renderer?.update(options)
        view.renderer?.setRunning(playing)
        view.renderer?.setPointer(x: position.x, y: position.y, cursorVisible: cursorVisible)
    }
    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.playerLayer.player?.pause()
        view.playerLayer.player = nil
        view.live?.stop()
        view.renderer?.stop()
        view.picture.contents = nil
        view.image = nil
    }
}
