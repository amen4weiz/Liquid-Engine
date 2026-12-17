import AppKit
import AVFoundation

// This measures this process only. GPU, display, WindowServer and the video
// decoder service are separate. Run on a Mac with a visible desktop.
@main
struct Energy {
    static func cpuSeconds() -> Double {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) +
            Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) * 1e-6
    }
    @MainActor static func run() async throws {
        let engine = DesktopEngine()
        defer { engine.stop() }
        guard let screen = NSScreen.main,
            let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value else { exit(2) }
        let url = URL(fileURLWithPath: "Resources/aurora.mp4")
        engine.setPaused(true)
        try await engine.apply(url: url, kind: .video, displays: [id])
        let level = Int(CGWindowLevelForKey(.desktopWindow)) + 1
        guard let window = NSApp.windows.first(where: { $0.level.rawValue == level }),
              let layer = window.contentView?.subviews.first?.layer?.sublayers?.compactMap({ $0 as? AVPlayerLayer }).first,
              let player = layer.player else { exit(3) }
        print("Desktop points", window.frame.size)
        try await Task.sleep(for: .seconds(1))
        guard window.occlusionState.contains(.visible), layer.isReadyForDisplay else {
            print("No visible desktop. Skipped.")
            return
        }
        for paused in [false, true] {
            engine.setPaused(paused)
            try await Task.sleep(for: .milliseconds(700))
            let start = ProcessInfo.processInfo.systemUptime
            let time = player.currentTime().seconds
            let before = cpuSeconds()
            try await Task.sleep(for: .seconds(6))
            let after = cpuSeconds()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let advance = player.currentTime().seconds - time
            print(paused ? "Paused" : "Playing", String(format: "%.3fs, %.3f%% of a CPU core, player clock moved %.3fs", elapsed, 100*(after-before)/elapsed, advance))
            guard paused ? abs(advance) < 0.02 : advance > 5.8 else { exit(4) }
        }
        print("Energy smoke test OK")
    }
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print(error.localizedDescription); exit(1) }
        }
        NSApp.run()
    }
}
