import AppKit
import QuartzCore

@main
struct OverlayTests {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let legacy = Data(#"{"brightness":0,"saturation":1,"contrast":1,"speed":1,"parallax":0,"ambience":"none","intensity":0.5,"vignette":0}"#.utf8)
        let decoded = try JSONDecoder().decode(WallpaperEffects.self, from: legacy)
        precondition(decoded.overlay == nil)
        let oldCursor = Data(#"{"clock":"classic","seconds":true,"date":false,"x":0.2,"y":0.25,"size":1.5,"cursor":"trail","strength":0.4}"#.utf8)
        let previous = try JSONDecoder().decode(WallpaperOverlay.self, from: oldCursor)
        precondition(previous == WallpaperOverlay(clock: .classic, seconds: true, date: false, x: 0.2,
                                                   size: 1.5, cursor: .trail, strength: 0.4))
        let accent = StudioColor(0xe63c1a)
        let custom = WallpaperOverlay(cursor: .ripples, cursorSize: 1.3, cursorDuration: 0.8, cursorTint: accent)
        let roundTrip = try JSONDecoder().decode(WallpaperOverlay.self, from: JSONEncoder().encode(custom))
        precondition(roundTrip == custom)
        let limits = WallpaperOverlay(cursorSize: 4, cursorDuration: -1).normalized
        precondition(limits.cursorSize == 2 && limits.cursorDuration == 0.5)
        let bad = WallpaperOverlay(cursorSize: .nan, cursorDuration: .infinity,
                                   cursorTint: StudioColor(red: .nan, green: 5, blue: -1)).normalized
        precondition(bad.cursorSize == 1 && bad.cursorDuration == 1 && bad.cursorTint == StudioColor(0x00ff00))
        let invalid = WallpaperOverlay(x: -.infinity, y: 1.8, size: -4, cursor: .glow, strength: -4)
        let normalized = WallpaperEffects(overlay: invalid).normalized.overlay!
        precondition(normalized.x == 0.5 && normalized.y == 1 && normalized.size == 0.5)
        precondition(normalized.strength == 0 && !normalized.needsPointer)

        // A detached layer drops explicit animations. Attach a hidden test
        // hierarchy to AppKit without ordering a window onto the desktop.
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = window.contentView!
        container.wantsLayer = true
        let host = CALayer()
        host.frame = frame
        host.contentsScale = 2
        container.layer!.addSublayer(host)
        window.displayIfNeeded()
        CATransaction.flush()
        let content = CALayer()
        content.frame = host.bounds
        host.addSublayer(content)
        let renderer = EffectRenderer(host: host, content: content)
        var style = WallpaperOverlay(clock: .digital, seconds: true, x: 0.42, y: 0.34, cursor: .glow)
        let saved = try JSONEncoder().encode(WallpaperEffects(overlay: style))
        let restored = try JSONDecoder().decode(WallpaperEffects.self, from: saved)
        precondition(restored.overlay == style)
        renderer.update(restored)
        func clock() -> CALayer { host.sublayers!.first { $0.name == "OverlayClock" }! }
        func cursors() -> [CALayer] { host.sublayers!.filter { $0.name == "Cursor" } }
        func text() -> CATextLayer { clock().sublayers!.first { $0.name == "Time" } as! CATextLayer }
        func displayed() -> String { text().string as! String }
        precondition(abs(clock().position.x - 1440 * style.x) < 0.001)
        precondition(abs(clock().position.y - 900 * (1 - style.y)) < 0.001)
        precondition(displayed().count == 8 && text().contentsScale == 2)
        precondition(clock().sublayers?.count == 2 && cursors().isEmpty)

        // Crossing a wall-clock boundary advances a running clock only.
        let initial = displayed()
        for event in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            text().string = "stale"
            NotificationCenter.default.post(name: event, object: nil)
            precondition(displayed() != "stale")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1.05))
        precondition(initial != displayed())
        renderer.setRunning(false)
        let paused = displayed()
        RunLoop.main.run(until: Date().addingTimeInterval(1.05))
        precondition(paused == displayed())
        renderer.setPointer(x: 0.3, y: -0.5)
        precondition(cursors().isEmpty)
        renderer.setRunning(true)
        precondition(displayed() != paused)

        renderer.setPointer(x: 0.5, y: -0.5, cursorVisible: false)
        precondition(cursors().isEmpty)
        renderer.setPointer(x: 0.5, y: -0.5)
        let glow = cursors().first!
        precondition(glow is CAGradientLayer && glow.position == CGPoint(x: 1080, y: 225))
        precondition(glow.opacity == 0 && glow.animation(forKey: "fade")?.duration == 0.52)
        precondition(CATransform3DIsIdentity(content.transform))
        let initialDiameter = glow.bounds.width
        let initialClock = clock()
        let gradient = glow as! CAGradientLayer
        let original = gradient.colors as! [CGColor]
        style.cursorTint = accent
        renderer.update(WallpaperEffects(overlay: style))
        let recolored = gradient.colors as! [CGColor]
        precondition(recolored.map(\.alpha) == original.map(\.alpha))
        precondition(recolored[1].components![0] > recolored[1].components![2] && gradient.superlayer === host)
        precondition(gradient.animation(forKey: "fade") != nil)
        style.cursorTint = nil
        renderer.update(WallpaperEffects(overlay: style))
        precondition(gradient.colors as! [CGColor] == original)
        style.cursorSize = 1.5
        style.cursorDuration = 0.5
        renderer.update(WallpaperEffects(overlay: style))
        renderer.setPointer(x: 0.2, y: -0.5)
        precondition(cursors().first === glow && clock() === initialClock)
        precondition(glow.bounds.width == 1.5 * initialDiameter && glow.animation(forKey: "fade")?.duration == 0.26)
        style.cursor = .ripples
        style.clock = .classic
        style.seconds = false
        style.date = false
        style.x = 1
        style.y = 0
        style.size = 2
        renderer.update(WallpaperEffects(overlay: style))
        precondition(glow.superlayer == nil && displayed().count == 5 && clock().sublayers?.count == 1)
        precondition(host.bounds.contains(clock().frame))
        renderer.setPointer(x: -1, y: 1)
        let ring = cursors().first!
        precondition(ring.borderWidth > 0 && ring.animation(forKey: "expand")?.duration == 0.4)
        precondition(ring.animation(forKey: "fade")?.duration == 0.4)
        style.cursorTint = accent
        renderer.update(WallpaperEffects(overlay: style))
        precondition(ring.borderColor == accent.cgColor && ring.animation(forKey: "expand") != nil)
        style.cursor = .trail
        style.clock = .analog
        style.seconds = true
        renderer.update(WallpaperEffects(parallax: 0.3, overlay: style))
        precondition(ring.superlayer == nil && host.bounds.contains(clock().frame))
        let dial = clock().sublayers!.first { $0.name == "Dial" }!
        for part in ["Hour", "Minute", "Second"] {
            precondition(dial.sublayers!.contains { $0.name == part })
        }
        renderer.setPointer(x: -0.5, y: 0.5)
        precondition(cursors().count == 1 && !CATransform3DIsIdentity(content.transform))
        let trail = cursors()[0]
        precondition(trail.shadowColor == accent.cgColor)
        let base = trail.backgroundColor!
        style.cursorTint = StudioColor(0x22ffaa)
        renderer.update(WallpaperEffects(parallax: 0.3, overlay: style))
        precondition(cursors()[0] === trail && trail.backgroundColor != base && trail.shadowColor == style.cursorTint?.cgColor)
        renderer.setRunning(false)
        precondition(cursors().isEmpty)
        style.seconds = false
        host.bounds.size = CGSize(width: 440, height: 260)
        renderer.update(WallpaperEffects(overlay: style))
        precondition(host.bounds.contains(clock().frame))
        precondition(clock().sublayers![0].sublayers!.allSatisfy { $0.name != "Second" })
        renderer.stop()
        precondition(host.sublayers?.count == 1 && CATransform3DIsIdentity(content.transform))
        // Long strokes must keep their full lifetime with no extra layers,
        // even at editor refresh rates well above the desktop's 30 Hz.
        let effects = OverlayRenderer(host: host, running: true)
        host.bounds = frame
        var motion = WallpaperOverlay(cursor: .trail, cursorSize: 2, cursorDuration: 2)
        effects.update(motion)
        effects.move(.zero, visible: true, at: 1)
        let first = cursors().first!
        let thickness = first.bounds.height
        precondition(first.animation(forKey: "fade")?.duration == 0.84)
        effects.move(CGPoint(x: 0.05, y: 0), visible: true, at: 1.01)
        precondition(cursors().count == 1 && first.bounds.width > thickness)
        for i in 1...240 {
            effects.move(CGPoint(x: Double(i) / 300, y: 0.1), visible: true, at: 1 + Double(i) / 120)
        }
        precondition(cursors().count == 16)
        host.bounds.size = CGSize(width: 720, height: 450)
        effects.update(motion)
        effects.move(.zero, visible: true, at: 5)
        precondition(cursors().first!.bounds.height == thickness / 2)
        motion.cursor = .ripples
        effects.update(motion)
        for i in 0..<40 {
            effects.move(CGPoint(x: Double(i) / 40, y: 0), visible: true, at: 6 + Double(i) / 10)
        }
        precondition(cursors().count == 8 && cursors().first!.animation(forKey: "expand")?.duration == 1.6)
        effects.stop()
        precondition(cursors().isEmpty)
        print("Overlays: clocks, pause, cursor size, duration, scaling, layer limits and cleanup OK")
    }
}
