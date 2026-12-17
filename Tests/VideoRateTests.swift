import AVFoundation

@main
struct VideoRateTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let url = URL(fileURLWithPath: "Resources/aurora.mp4")
        let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        let source = try await asset.loadTracks(withMediaType: .video)[0]
        let (native, range, size) = try await source.load(.nominalFrameRate, .timeRange, .naturalSize)
        precondition(native == 24 && range.duration.seconds == 10)
        for fps in [0, 24, 30, 60, 120] {
            let config = await VideoFrameRate.composition(for: asset, fps: fps)
            precondition(config == nil && VideoFrameRate.item(for: asset, composition: config).videoComposition == nil)
        }
        let limit = CMTime(value: 1, timescale: 15)
        guard let config = await VideoFrameRate.composition(for: asset, fps: 15) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        precondition(config.frameDuration == limit && config.sourceTrackIDForFrameTiming == kCMPersistentTrackID_Invalid)
        precondition(config.renderSize == size)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [source], videoSettings: nil)
        output.videoComposition = config
        let frames = reader.outputProvider(for: output)
        try reader.start()
        var count = 0
        while let frame = try await frames.next() {
            precondition(abs(frame.presentationTimeStamp.seconds - Double(count) / 15) < 0.001)
            count += 1
        }
        precondition(reader.status == .completed && count == 150)
        print("VideoFrameRate: 24 fps HEVC -> 150 frames in 10 s at 15 fps. Native and higher limits bypass composition.")

        // Model the desktop's audio-free timeline, with a portrait orientation.
        let timeline = AVMutableComposition()
        let video = timeline.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try video.insertTimeRange(range, of: source, at: .zero)
        video.preferredTransform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
        let portrait = await VideoFrameRate.composition(for: timeline, fps: 15, source: source)
        precondition(portrait?.renderSize == CGSize(width: size.height, height: size.width))
        let portraitReader = try AVAssetReader(asset: timeline)
        let rotated = AVAssetReaderVideoCompositionOutput(videoTracks: [video], videoSettings: nil)
        rotated.videoComposition = portrait
        let rotatedFrames = portraitReader.outputProvider(for: rotated)
        try portraitReader.start()
        let first = try await rotatedFrames.next()
        let pixels = first?.formatDescription?.dimensions
        precondition(pixels?.width == 1080 && pixels?.height == 1920)
        portraitReader.cancelReading()
        let duration = try await timeline.load(.duration)
        precondition(duration == range.duration)
        print("VideoFrameRate: stripped timeline keeps duration and rotation")

        let template = VideoFrameRate.item(for: asset, composition: config)
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        let loop = AVPlayerLooper(player: player, templateItem: template)
        defer { player.pause(); loop.disableLooping(); player.removeAllItems() }
        player.play()
        for _ in 0..<150 {
            if player.currentTime().seconds > 0.15 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(player.currentTime().seconds > 0.15 && player.rate == 1)
        precondition(loop.status == .ready && player.currentItem?.videoComposition?.frameDuration == limit)
        print("VideoFrameRate: AVPlayerLooper retains composition at normal playback speed")
    }
}
