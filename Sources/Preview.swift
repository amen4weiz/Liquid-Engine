import SwiftUI
import AVFoundation
import ImageIO

enum ThumbnailCache {
    private static let memory: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 36 * 1024 * 1024
        cache.countLimit = 80
        return cache
    }()
    private static let network: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 4
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForResource = 25
        config.urlCache = URLCache(memoryCapacity: 5_000_000, diskCapacity: 0)
        return URLSession(configuration: config)
    }()

    static func purge() {
        memory.removeAllObjects()
        network.configuration.urlCache?.removeAllCachedResponses()
    }

    private static func still(_ source: CGImageSource?, size: Int) -> CGImage? {
        guard let source else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary)
    }

    static func load(_ url: URL, size: Int, video: Bool) async -> CGImage? {
        let key = "\(size)|\(url.absoluteString)" as NSString
        if let prior = memory.object(forKey: key) { return prior }
        guard !Task.isCancelled else { return nil }
        var result: CGImage?
        if url.isFileURL {
            if video {
                let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: size, height: size)
                result = try? await generator.image(at: .zero).image
            } else {
                result = still(CGImageSourceCreateWithURL(url as CFURL, nil), size: size)
            }
        } else if url.scheme == "https" {
            for attempt in 0...1 {
                guard !Task.isCancelled else { return nil }
                if attempt == 1 { try? await Task.sleep(for: .milliseconds(500)) }
                guard let (data, response) = try? await network.data(from: url),
                      response.url?.host == url.host, !Task.isCancelled else { continue }
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8 * 1024 * 1024 else { break }
                result = still(CGImageSourceCreateWithData(data as CFData, nil), size: size)
                break
            }
        }
        if let result, !Task.isCancelled {
            memory.setObject(result, forKey: key, cost: result.bytesPerRow * result.height)
        }
        return result
    }
}

struct Poster: View {
    let source: URL?
    let video: Bool
    let size: Int
    let style: WallpaperEffects?
    @State private var bitmap: CGImage?

    init(_ wallpaper: Wallpaper, hero: Bool = false, style: WallpaperEffects? = nil) {
        self.style = wallpaper.kind == .image ? style : nil
        video = wallpaper.preview == nil && wallpaper.kind == .video
        source = wallpaper.preview ?? (video ? wallpaper.url : nil)
        size = hero ? 1920 : 512
    }
    init(web: URL?) { style = nil; source = web; video = false; size = 512 }

    var body: some View {
        GeometryReader { frame in
            ZStack {
                LinearGradient(colors: [Color(red: 0.13, green: 0.18, blue: 0.26), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let bitmap {
                    if let style {
                        let crop = (style.framing ?? .init()).layout(
                            image: CGSize(width: bitmap.width, height: bitmap.height), viewport: frame.size)
                        Image(decorative: bitmap, scale: 1)
                            .resizable().frame(width: crop.size.width, height: crop.size.height)
                            .rotationEffect(.degrees(crop.rotation)).position(crop.center)
                            .contrast(style.contrast).saturation(style.saturation).brightness(style.brightness)
                    } else {
                        Image(decorative: bitmap, scale: 1)
                            .resizable().scaledToFill().frame(width: frame.size.width, height: frame.size.height)
                    }
                } else {
                    Image(systemName: "photo.on.rectangle.angled").font(.title).foregroundStyle(.white.opacity(0.35))
                }
            }.frame(width: frame.size.width, height: frame.size.height).clipped()
        }
        .task(id: source) {
            bitmap = nil
            guard let source else { return }
            let image = await ThumbnailCache.load(source, size: size, video: video)
            if !Task.isCancelled { bitmap = image }
        }
        .onDisappear { bitmap = nil }
        .accessibilityHidden(true)
    }
}
