import SwiftUI
import AVFoundation

// The SwiftUI AVKit overlay can fail while instantiating its generic metadata
// before the first frame. Use the same AVFoundation layer as the desktop.
private struct MovieSurface: NSViewRepresentable {
    let player: AVPlayer

    final class Host: NSView {
        let movie = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            movie.frame = bounds
            movie.autoresizingMask = [.layerWidthSizable,.layerHeightSizable]
            movie.videoGravity = .resizeAspect
            layer?.addSublayer(movie)
        }
        required init?(coder: NSCoder) { nil }
    }
    func makeNSView(context: Context) -> Host { Host(frame: NSRect(x: 0, y: 0, width: 720, height: 405)) }
    func updateNSView(_ view: Host, context: Context) {
        if view.movie.player !== player { view.movie.player = player }
    }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.movie.player = nil }
}

@Observable @MainActor
final class MoviePlayback {
    private(set) var player: AVPlayer?
    private(set) var duration: Double = 0
    private(set) var playing = false
    private(set) var problem: String?
    var position = 0.0
    var seeking = false
    @ObservationIgnored private var periodic: Any?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var revision = 0

    func open(_ file: URL) async {
        stop()
        let current = revision
        problem = nil
        let asset = AVURLAsset(url: file, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        do {
            guard file.isFileURL else { throw URLError(.badURL) }
            let (playable, length) = try await asset.load(.isPlayable, .duration)
            guard playable, length.isNumeric, length.seconds.isFinite, length.seconds > 0,
                  let video = try await asset.loadTracks(withMediaType: .video).first,
                  try await video.load(.isPlayable) else { throw URLError(.cannotDecodeContentData) }
            guard !Task.isCancelled, revision == current else { return }
            duration = length.seconds
            let item = AVPlayerItem(asset: asset)
            let next = AVPlayer(playerItem: item)
            next.isMuted = true
            next.allowsExternalPlayback = false
            next.preventsDisplaySleepDuringVideoPlayback = false
            next.actionAtItemEnd = .pause
            player = next
            periodic = next.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, self.revision == current, !self.seeking, time.isNumeric else { return }
                    self.position = max(0, min(time.seconds, self.duration))
                }
            }
            status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in self?.fail(current) }
            }
            playing = true
            next.play()
        } catch { if !Task.isCancelled { fail(current) } }
    }

    private func fail(_ expected: Int) {
        guard revision == expected else { return }
        stop()
        problem = L("Видео не удалось воспроизвести. Проверьте файл и его формат.")
    }

    func toggle() {
        guard let player else { return }
        if playing { player.pause() }
        else {
            if position >= duration - 0.015 { position = 0; player.seek(to: .zero) }
            player.play()
        }
        playing.toggle()
    }

    func scrub(_ active: Bool) {
        seeking = active
        guard let player else { return }
        if active { player.pause(); return }
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        if playing { player.play() }
    }

    func ended(_ item: AVPlayerItem) {
        guard item === player?.currentItem else { return }
        playing = false
        position = duration
    }

    func stop() {
        revision &+= 1
        status?.invalidate()
        status = nil
        if let periodic { player?.removeTimeObserver(periodic) }
        periodic = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        position = 0
        duration = 0
        playing = false
        seeking = false
    }
}

struct VideoPreview: View {
    let item: Wallpaper
    @Environment(\.dismiss) private var dismiss
    @State private var movie = MoviePlayback()

    var body: some View {
        @Bindable var controls = movie
        VStack(spacing: 14) {
            HStack {
                Text(item.title).font(.title3.bold()).lineLimit(1)
                Spacer()
                Button(L("Готово")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.glass)
            }
            ZStack {
                Color.black
                if let player = movie.player {
                    MovieSurface(player: player)
                } else if let problem = movie.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").padding()
                } else { ProgressView() }
            }.frame(width: 720, height: 405).clipShape(.rect(cornerRadius: 12))
                .contentShape(.rect).onTapGesture { movie.toggle() }
            HStack(spacing: 13) {
                Button { movie.toggle() } label: {
                    Image(systemName: movie.playing ? "pause.fill" : "play.fill").frame(width: 18, height: 18)
                }.buttonStyle(.glass).buttonBorderShape(.circle).keyboardShortcut(.space, modifiers: [])
                    .accessibilityLabel(movie.playing ? L("Пауза предпросмотра") : L("Воспроизвести видео"))
                Text(stamp(movie.position))
                Slider(value: $controls.position, in: 0...max(0.01, movie.duration),
                       onEditingChanged: movie.scrub).tint(aqua).accessibilityLabel(L("Перемотка"))
                Text(stamp(movie.duration))
            }.disabled(movie.player == nil).monospacedDigit()
        }
        .padding(20).frame(width: 760)
        .task { await movie.open(item.url) }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            if let end = event.object as? AVPlayerItem { movie.ended(end) }
        }
        .onDisappear { movie.stop() }
    }
    private func stamp(_ value: Double) -> String {
        let n = Int(min(1e9, max(0, value.isFinite ? value : 0)))
        return String(format: "%d:%02d", n / 60, n % 60)
    }
}
