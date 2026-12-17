import Foundation
import Metal
import QuartzCore
import os

// Count requests without attaching a drawable or opening a desktop window.
private final class FrameProbe: CAMetalLayer {
    let frames = OSAllocatedUnfairLock(initialState: 0)
    var count: Int { frames.withLock { $0 } }
    override func nextDrawable() -> CAMetalDrawable? {
        frames.withLock { $0 += 1 }
        return nil
    }
}

@main
struct SceneMotionTests {
    static func main() async throws {
        setbuf(stdout, nil)
        let settings = SceneMotion.Settings(parameters: ["brightness": ["value": 0.4]], defaults: [
            "rate": ["value": 75], "master": ["value": false], "clock": ["value": true]
        ])
        precondition(settings.clock && !settings.animates && settings.shore.w == 0.4 && settings.rate == 0.75)
        let quiet = SceneMotion.Settings(parameters: ["dial": -1], defaults: ["master": ["value": false]])
        precondition(!quiet.clock && !quiet.animates)
        let utc = TimeZone(secondsFromGMT: 0)!
        let date = SceneMotion.dial(Date(timeIntervalSince1970: 3600 * 20 + 60 * 45), zone: utc)
        precondition(date == SIMD4(20, 45, 4, 101))
        let end = SceneMotion.keys(phase: 0.99999, curve: Array(repeating: 255, count: 257))
        precondition(end.a == 153 && end.b == 0 && end.ratio <= 1)
        let curve = (0...256).map { Double($0) * 77 / 256 }
        for i in 0...2000 {
            let item = SceneMotion.keys(phase: Double(i) / 2000, curve: curve)
            precondition((0...153).contains(item.a) && item.b == (item.a + 1) % 154 && (0...1).contains(item.ratio))
        }
        for sheet in SceneMotion.Sheet.allCases { precondition(!sheet.valid(Data(count: 75))) }
        precondition(CustomSceneEffects.resolve(["file": "effects/example/effect.json"], parameters: [:], defaults: [:],
                                                region: { _ in preconditionFailure() }) == nil)
        print("SceneMotion: settings, local dial, motion key bounds and rejection passed")
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        _ = try CoastPipeline.compile(device)
        print("SceneMotion: Metal pipeline compiled")
        guard let index = CommandLine.arguments.firstIndex(of: "--scene"), index + 1 < CommandLine.arguments.count else { return }
        let url = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        guard let scene = try SceneDecoder.layers(url), let effect = scene.layers.first?.effects.first(where: { $0.custom != nil }),
              let spec = effect.custom, let pipeline = try CoastPipeline(spec, device: device) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1920, height: 1296, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        let image = device.makeTexture(descriptor: desc)!
        func pixels(_ time: Double, _ clock: SIMD4<Float>, using renderer: CoastPipeline) -> [UInt32] {
            let command = renderer.draw(image, elapsed: time, dial: clock)!
            command.waitUntilCompleted()
            precondition(command.status == .completed)
            var colors = Array(repeating: UInt32(0), count: 1920 * 1296)
            colors.withUnsafeMutableBytes {
                image.getBytes($0.baseAddress!, bytesPerRow: 1920 * 4, from: MTLRegionMake2D(0,0,1920,1296), mipmapLevel: 0)
            }
            return colors
        }
        let a = pixels(0, date, using: pipeline)
        let b = pixels(0, SIMD4(21, 58, 5, 202), using: pipeline)
        let c = pixels(1.2, date, using: pipeline)
        var clock = 0, weather = 0, wind = 0, lamps = 0
        for i in a.indices {
            let x = i % 1920, y = i / 1920
            if a[i] != b[i] {
                precondition(x > 1240 && (580...934).contains(y))
                clock += 1
            }
            if a[i] != c[i] {
                if x < 970 { wind += 1 }
                else if y < 285 { lamps += 1 }
                else { weather += 1 }
            }
        }
        print("SceneMotion: changed pixels in dial, wind, waves, lights:", clock, wind, weather, lamps)
        precondition(clock > 1000 && wind > 10_000 && weather > 3_000 && lamps > 10)
        try autoreleasepool {
            let idle = SceneMotion(package: spec.package, offsets: spec.offsets, settings: quiet)
            let still = try CoastPipeline(idle, device: device)!
            let first = pixels(0, date, using: still)
            precondition(first == pixels(2, SIMD4(21, 58, 5, 202), using: still))
        }
        try autoreleasepool {
            let dry = SceneMotion(package: spec.package, offsets: spec.offsets,
                                  settings: .init(parameters: [:], defaults: ["sea": false, "foam": false, "lights": false]))
            let breeze = try CoastPipeline(dry, device: device)!
            let first = pixels(0, date, using: breeze)
            let next = pixels(2, date, using: breeze)
            precondition(first != next)
            for i in first.indices where i % 1920 > 984 { precondition(first[i] == next[i]) }
        }
        print("SceneMotion: disabled clock, still frame and independent garment controls passed")
        var gpu = 0.0
        let start = CACurrentMediaTime()
        for i in 0..<48 {
            let frame = pipeline.draw(image, elapsed: Double(i) / 24, dial: date)!
            await frame.completed()
            precondition(frame.status == .completed)
            gpu += frame.gpuEndTime - frame.gpuStartTime
        }
        let total = CACurrentMediaTime() - start
        print(String(format: "SceneMotion: %.2f ms per offscreen frame, %.2f ms GPU", total * 1000 / 48, gpu * 1000 / 48))

        let signs = FrameProbe(), motion = FrameProbe()
        motion.device = device
        let worker = CoastWorker(spec, signs: signs, motion: motion)
        defer { worker.stop() }
        worker.start()
        worker.set(running: true)
        for _ in 0..<200 {
            if motion.count >= 4 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(signs.count == 1 && motion.count >= 4)
        worker.set(running: false)
        try await Task.sleep(for: .milliseconds(70))
        let paused = motion.count
        try await Task.sleep(for: .milliseconds(150))
        precondition(motion.count == paused)
        worker.set(speed: 1.5)
        worker.set(running: true)
        for _ in 0..<100 {
            if motion.count > paused { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(motion.count > paused && signs.count == 1)
        print("SceneMotion: signs drawn once, pause cancels new frames, playback resumes")
    }
}
