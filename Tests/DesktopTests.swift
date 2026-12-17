import AppKit
import AVFoundation

// Run from the project directory in a logged-in macOS session. Only creates a
// temporary, click-through desktop window. Never touches system wallpaper settings.
@main
struct DesktopTests {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    @MainActor static func wait(_ message: String, for condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message)
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await testPhotoFit()
                if !CommandLine.arguments.contains("--photo-fit-only") {
                    try await test()
                }
                exit(0)
            } catch {
                print("Desktop tests failed.", error.localizedDescription)
                exit(1)
            }
        }
        // WindowServer occlusion events require AppKit’s event loop.
        NSApp.run()
    }

    // Keep this path offscreen so it can also run without replacing a user's desktop.
    @MainActor static func testPhotoFit() async throws {
        let sharp = try await PhotoFraming.preview(URL(fileURLWithPath: "Resources/aurora.jpg"))
        let backdrop = try await PhotoFraming.blurredBackdrop(sharp)
        let canvas = DesktopCanvas(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        canvas.wantsLayer = true
        let crop = PhotoFraming(rotation: 25, zoom: 2, offsetX: 0.1)
        for size in [CGSize(width: 900, height: 600), CGSize(width: 400, height: 800)] {
            canvas.setFrameSize(size)
            canvas.showFrame(sharp, framing: crop)
            guard let before = canvas.layer?.sublayers?.first else { throw Failure("Missing cropped image") }
            canvas.showFrame(sharp, backdrop: backdrop)
            guard let fill = canvas.layer?.sublayers?.first, let fit = fill.sublayers?.first,
                  before.superlayer == nil, fill.contents as AnyObject? === backdrop,
                  fill.contentsGravity == .resizeAspectFill, fill.frame == canvas.bounds,
                  fit.contents as AnyObject? === sharp, fit.contentsGravity == .resizeAspect,
                  fit.frame == fill.bounds, fit.animationKeys()?.isEmpty != false else {
                throw Failure("The original photo must fit inside the blurred backdrop.")
            }
            canvas.showFrame(sharp, framing: crop)
            guard let restored = canvas.layer?.sublayers?.first, fill.superlayer == nil,
                  restored.contentsGravity == .resizeAspectFill,
                  restored.bounds == before.bounds, restored.affineTransform() == before.affineTransform() else {
                throw Failure("Switching back lost the crop.")
            }
        }
        print("Photo fit, blurred margins and manual crop restoration passed offscreen.")
    }

    @MainActor static func test() async throws {
        let resources = URL(fileURLWithPath: "Resources", isDirectory: true)
        for id in ["aurora", "dusk", "tide", "orbit"] {
            let video = AVURLAsset(url: resources.appendingPathComponent(id + ".mp4"))
            let (duration, playable) = try await video.load(.duration, .isPlayable)
            let tracks = try await video.loadTracks(withMediaType: .video)
            let audio = try await video.loadTracks(withMediaType: .audio)
            guard playable, duration.seconds == 10, tracks.count == 1, audio.isEmpty else {
                throw Failure("Invalid media in " + id)
            }
            let (size, fps, formats) = try await tracks[0].load(.naturalSize, .nominalFrameRate, .formatDescriptions)
            guard size == CGSize(width: 1920, height: 1080), fps == 24,
                  formats.first?.mediaSubType == .hevc else { throw Failure("Wrong video encoding in " + id) }
        }
        print("Four silent 10 s HEVC loops, 1920 × 1080 at 24 fps")
        var simulatedSpace: Bool?
        let engine = DesktopEngine(isCurrent: { simulatedSpace ?? $0.isOnActiveSpace })
        defer { engine.stop() }
        guard let screen = NSScreen.main,
              let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value else {
            throw Failure("An active display is required.")
        }
        let visibleFrame = screen.visibleFrame
        var lastError: String?
        var shown: Bool?
        engine.onError = { lastError = $0 }
        engine.onHomeSpaceChange = { shown = $0 }
        engine.setPaused(true)
        let url = resources.appendingPathComponent("aurora.mp4")
        let level = Int(CGWindowLevelForKey(.desktopWindow)) + 1
        let previousWallpaper = NSWorkspace.shared.desktopImageURL(for: screen)
        try await engine.apply(url: url, kind: .video, displays: [id])
        guard let window = NSApp.windows.first(where: { $0.level.rawValue == level }),
              let layer = window.contentView?.subviews.first?.layer?.sublayers?.compactMap({ $0 as? AVPlayerLayer }).first,
              let player = layer.player else { throw Failure("Missing desktop playback layer") }
        let frame = NSRect(x: visibleFrame.minX, y: visibleFrame.minY, width: 48, height: 27)
        window.setFrame(frame, display: true)
        guard window.ignoresMouseEvents, window.collectionBehavior.contains(.canJoinAllSpaces),
              player.isMuted, !player.preventsDisplaySleepDuringVideoPlayback else {
            throw Failure("Desktop or power-saving settings were not honored.")
        }
        try await wait("First frame did not load while paused") { layer.isReadyForDisplay }
        guard player.rate == 0 else { throw Failure("Paused player started unexpectedly.") }
        print("First frame displayed, initial rate", player.rate)
        try await wait("Wallpaper was not on its starting Space") { shown == true }
        engine.setPaused(false)
        try await wait("Playback did not advance") { player.rate > 0 && player.currentTime().seconds > 0.1 }
        let cover = NSWindow(contentRect: frame.insetBy(dx: -1, dy: -1), styleMask: .borderless, backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.backgroundColor = .black
        cover.isOpaque = true
        cover.hasShadow = false
        cover.ignoresMouseEvents = true
        cover.level = NSWindow.Level(rawValue: level + 1)
        cover.orderFrontRegardless()
        defer { cover.close() }
        try await wait("Test cover did not fully obscure the window") { !window.occlusionState.contains(.visible) }
        let covered = player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(220))
        guard player.rate > 0, player.currentTime().seconds > covered + 0.1, shown == true else {
            throw Failure("Same-desktop window incorrectly paused playback.")
        }
        cover.orderOut(nil)
        print("Video continued under a fully opaque window on the same Space.")
        let center = NSWorkspace.shared.notificationCenter
        simulatedSpace = false
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await wait("Other Space did not pause playback") { shown == false && player.rate == 0 }
        let pausedTime = player.currentTime().seconds
        do {
            try await engine.apply(url: url, kind: .video, displays: [id], automatic: true)
            throw Failure("Playlist rebound to another Space")
        } catch is CancellationError {}
        guard layer.player === player, player.rate == 0 else { throw Failure("Playlist replaced paused wallpaper") }
        try await Task.sleep(for: .milliseconds(150))
        guard abs(player.currentTime().seconds - pausedTime) < 0.01 else { throw Failure("Clock advanced away from home Space") }
        simulatedSpace = true
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await wait("Return to first Space did not resume") { shown == true && player.rate > 0 }
        guard abs(player.currentTime().seconds - pausedTime) < 0.1 else { throw Failure("Resume position changed") }
        engine.setPaused(true)
        simulatedSpace = false
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        simulatedSpace = true
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(450))
        guard player.rate == 0 else { throw Failure("Returning overrode manual pause") }
        print("Simulated Space switch paused and resumed, manual pause preserved.")
        let time = player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(120))
        guard player.rate == 0, abs(player.currentTime().seconds - time) < 0.01 else {
            throw Failure("Playback kept advancing while paused.")
        }
        print("Played and paused at", time)
        engine.setEffects(WallpaperEffects(speed: 0.75, ambience: .snow, intensity: 0.65, vignette: 0.1))
        guard player.rate == 0, player.defaultRate == 0.75,
              let emitter = window.contentView?.layer?.sublayers?.first(where: { $0.name == "Weather.snow" }),
              emitter.speed == 0 else { throw Failure("Editing effects overrode pause") }
        do {
            try await engine.apply(url: url, kind: .video, displays: [id], automatic: true)
            throw Failure("Automatic switch during manual pause")
        } catch is CancellationError {}
        engine.setPaused(false)
        try await wait("Effects did not resume") { player.rate == 0.75 && emitter.speed == 1 }
        engine.setPaused(true)
        engine.setEffects(.init())
        guard emitter.superlayer == nil, player.rate == 0, player.defaultRate == 1 else {
            throw Failure("Effects not cleared correctly")
        }
        print("Playlist blocked while paused or away. Particle and playback rates resume and reset together.")
        var rejected = false
        do {
            try await engine.apply(url: resources.appendingPathComponent("aurora.jpg"), kind: .video)
        } catch { rejected = true }
        guard rejected else { throw Failure("Non-video accepted as video") }
        guard window.isVisible, layer.player === player, layer.isReadyForDisplay, lastError == nil else {
            throw Failure(lastError ?? "Invalid replacement discarded existing wallpaper")
        }
        try await engine.apply(url: resources.appendingPathComponent("aurora.jpg"), kind: .image, displays: [id])
        window.displayIfNeeded()
        guard let still = window.contentView?.subviews.first?.layer?.sublayers?.first,
              still.contents != nil, still.contentsGravity == .resizeAspectFill else {
            throw Failure("Could not display a static image after video.")
        }
        engine.setPhotoFit(true)
        try await wait("Could not fit the active photo") {
            window.contentView?.subviews.first?.layer?.sublayers?.first?.sublayers?.first?.contentsGravity == .resizeAspect
        }
        engine.setPhotoFit(false)
        guard let restored = window.contentView?.subviews.first?.layer?.sublayers?.first,
              restored.sublayers?.isEmpty != false, restored.bounds == still.bounds,
              restored.affineTransform() == still.affineTransform() else {
            throw Failure("Photo fit switch did not restore the previous crop.")
        }
        engine.stop()
        guard shown == false, !window.isVisible, player.rate == 0,
              NSWorkspace.shared.desktopImageURL(for: screen) == previousWallpaper else {
            throw Failure("Stopping did not restore the desktop.")
        }
        print("Invalid replacement retained the active wallpaper. Stop closed the window. Desktop tests passed.")
    }
}
