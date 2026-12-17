import AVFoundation

enum VideoFrameRate {
    // Keep AVPlayer's direct path for automatic playback, slower sources and
    // unusual timelines. The editor and the desktop use the same timing rule.
    static func composition(for asset: AVAsset, fps: Int, source: AVAssetTrack? = nil) async -> AVVideoComposition? {
        guard fps > 0, fps <= 120, !Task.isCancelled,
              let tracks = try? await asset.loadTracks(withMediaType: .video), tracks.count == 1,
              let native = try? await (source ?? tracks[0]).load(.nominalFrameRate),
              native.isFinite, native > Float(fps),
              var config = try? await AVVideoComposition.Configuration(for: asset),
              !config.instructions.isEmpty, config.renderSize.width > 0, config.renderSize.height > 0,
              let (size, transform) = try? await tracks[0].load(.naturalSize, .preferredTransform),
              !Task.isCancelled else { return nil }
        // A video-only AVComposition can keep the unrotated render size even
        // though its layer instruction already carries the camera rotation.
        if config.renderSize == size && abs(transform.b) == 1 && abs(transform.c) == 1 &&
            transform.a == 0 && transform.d == 0 {
            config.renderSize = CGSize(width: size.height, height: size.width)
        }
        // Preserve the asset's spatial instructions, transforms, color and
        // timeline. A source track ID would override the requested cadence.
        config.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        config.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        return AVVideoComposition(configuration: config)
    }

    static func item(for asset: AVAsset, composition: AVVideoComposition?) -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        if let composition { item.videoComposition = composition }
        return item
    }
}
