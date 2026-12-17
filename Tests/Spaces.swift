import AppKit
import AVFoundation

// User-visible integration test. Only this test's own window enters fullscreen.
@main @MainActor
struct Spaces {
    static func main() {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await test(); exit(0) }
            catch { print(error); exit(1) }
        }
        NSApp.run()
    }
    static func test() async throws {
        let demo = NSWindow(contentRect: NSRect(x:0,y:0,width:440,height:270),
                            styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        demo.title = "Liquid Engine"
        demo.isReleasedWhenClosed = false
        demo.collectionBehavior = [.fullScreenPrimary]
        demo.backgroundColor = NSColor(calibratedWhite:0.09, alpha:1)
        let label = NSTextField(labelWithString: "Liquid Engine   ·   Проверка автопаузы")
        label.textColor = .white
        label.font = .systemFont(ofSize: 17, weight:.medium)
        label.sizeToFit()
        label.translatesAutoresizingMaskIntoConstraints = false
        demo.contentView!.addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo:demo.contentView!.centerXAnchor),
                                     label.centerYAnchor.constraint(equalTo:demo.contentView!.centerYAnchor)])
        demo.center()
        demo.makeKeyAndOrderFront(nil)
        NSApp.activate()
        let engine = DesktopEngine()
        defer { engine.stop();demo.close() }
        var active: Bool?
        engine.onHomeSpaceChange = { active = $0; print("On original space:",$0) }
        try await engine.apply(url:URL(fileURLWithPath:"Resources/aurora.mp4"),kind:.video)
        let level = Int(CGWindowLevelForKey(.desktopWindow)) + 1
        guard let root = NSApp.windows.first(where: { $0.level.rawValue == level })?.contentView,
              let player = search(root.layer)?.player else { throw Failure.missingPlayer }
        try await Task.sleep(for:.milliseconds(500))
        let playing = active == true && player.rate > 0
        demo.toggleFullScreen(nil)
        try await Task.sleep(for:.milliseconds(1500))
        let paused = active == false && player.rate == 0 && demo.styleMask.contains(.fullScreen)
        print("Native fullscreen:",demo.styleMask.contains(.fullScreen),"paused:", paused,"rate",player.rate)
        if demo.styleMask.contains(.fullScreen) { demo.toggleFullScreen(nil) }
        try await Task.sleep(for:.milliseconds(1450))
        let resumed = active == true && player.rate > 0
        guard playing,paused,resumed else { throw Failure.switchMismatch }
        print("Native fullscreen and resume passed")
    }
    enum Failure:Error {case missingPlayer, switchMismatch}
    static func search(_ layer: CALayer?) -> AVPlayerLayer? {
        if let layer = layer as? AVPlayerLayer { return layer }
        for child in layer?.sublayers ?? [] { if let player = search(child) { return player } }
        return nil
    }
}
