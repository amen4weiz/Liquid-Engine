import SwiftUI

@MainActor @Observable
final class Playlist {
    private let prefs: UserDefaults
    var ids: [String] { didSet { prefs.set(ids, forKey: "playlist") } }
    var minutes: Int { didSet { prefs.set(minutes, forKey: "playlistInterval") } }
    var shuffle: Bool { didSet { prefs.set(shuffle, forKey: "shuffle") } }
    var enabled: Bool { didSet { prefs.set(enabled, forKey: "rotate") } }
    @ObservationIgnored private var next: Task<Void, Never>?

    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        ids = prefs.stringArray(forKey: "playlist") ?? []
        let saved = prefs.integer(forKey: "playlistInterval")
        minutes = [1,5,15,30,60,180].contains(saved) ? saved : 15
        shuffle = prefs.bool(forKey: "shuffle")
        enabled = prefs.bool(forKey: "rotate")
    }

    func ordered(_ library: [Wallpaper]) -> [Wallpaper] {
        let map = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first,_ in first })
        return ids.compactMap { map[$0] }.filter { $0.issue == nil }
    }

    func upcoming(_ library: [Wallpaper], after: String?, reverse: Bool = false) -> Wallpaper? {
        let list = ordered(library)
        guard !list.isEmpty else { return nil }
        if shuffle, list.count > 1 { return list.filter { $0.id != after }.randomElement() }
        guard let i = list.firstIndex(where: { $0.id == after }) else { return list.first }
        return list[(i + list.count + (reverse ? -1 : 1)) % list.count]
    }

    func schedule(allowed: Bool, operation: @escaping @MainActor () -> Void) {
        next?.cancel()
        next = nil
        guard enabled, allowed else { return }
        next = Task { [minutes] in
            do { try await Task.sleep(for: .seconds(60 * minutes), tolerance: .seconds(1)) }
            catch { return }
            if !Task.isCancelled { operation() }
        }
    }
}

extension LibraryModel {
    func scheduleNext() {
        pinRotation.sync(self)
        let eligible = current != nil && onHomeSpace && !manualPause && power.reason == nil &&
            playlist.enabled && playlist.ordered(items).count > 1 && !updating
        playlist.schedule(allowed: eligible) { [weak self] in
            guard let self, self.onHomeSpace, !self.manualPause, self.power.reason == nil, !self.updating else { return }
            self.nextWallpaper(automatic: true)
        }
    }
    func nextWallpaper(reverse: Bool = false, automatic: Bool = false) {
        guard let item = playlist.upcoming(items, after: current?.id, reverse: reverse) else { return }
        if !automatic { selectedID = item.id }
        apply(item, fromPlaylist: true, automatic: automatic)
    }
    func togglePlaylistItem(_ item: Wallpaper) {
        if playlist.ids.contains(item.id) { playlist.ids.removeAll { $0 == item.id } }
        else { playlist.ids.append(item.id) }
        if playlist.ordered(items).count < 2 { playlist.enabled = false }
        scheduleNext()
    }
    func toggleRotation() {
        pinRotation.stop()
        playlist.enabled.toggle()
        if playlist.enabled && !playlist.ids.contains(current?.id ?? "") { nextWallpaper() }
        else { scheduleNext() }
    }
}

struct PlaylistView: View {
    let model: LibraryModel
    var body: some View {
        @Bindable var list = model.playlist
        let queued = list.ordered(model.items)
        let available = model.items.filter { $0.issue == nil && !list.ids.contains($0.id) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Picker(L("Интервал"), selection: $list.minutes) {
                        ForEach([1,5,15,30,60,180], id: \.self) { Text(L("{0} мин", $0)).tag($0) }
                    }.frame(maxWidth: 170).onChange(of: list.minutes) { _,_ in model.scheduleNext() }
                    Toggle(isOn: $list.shuffle) { Label(L("Случайный порядок"), systemImage: "shuffle").labelStyle(.iconOnly) }
                        .toggleStyle(.button).help(L("Случайный порядок"))
                    Spacer()
                    Button { model.nextWallpaper(reverse: true) } label: { Image(systemName: "backward.fill") }
                        .disabled(queued.count < 2).help(L("Предыдущие обои"))
                    Button { model.nextWallpaper() } label: { Image(systemName: "forward.fill") }
                        .disabled(queued.isEmpty).help(L("Следующие обои"))
                    Button(list.enabled ? L("Остановить смену") : L("Начать смену")) { model.toggleRotation() }
                        .buttonStyle(.glassProminent).tint(aqua).disabled(!list.enabled && queued.count < 2)
                    InfoButton(L("Автоматическая смена"), L("Добавьте хотя бы два варианта обоев, выберите интервал и нажмите «Начать смену»."))
                }.controlSize(.large).buttonStyle(.glass)
                if list.enabled, let reason = model.power.reason ?? model.pauseReason {
                    Label(L("Смена приостановлена · ") + reason, systemImage: "pause.circle").foregroundStyle(.secondary)
                }
                if !queued.isEmpty {
                    Text(L("В очереди")).font(.title3.bold())
                    ForEach(queued) { row($0, included: true) }
                }
                if !available.isEmpty {
                    HStack {
                        Text(L("Из библиотеки")).font(.title3.bold())
                        Spacer()
                        Button(L("Добавить все")) {
                            list.ids.append(contentsOf: available.map(\.id))
                            model.scheduleNext()
                        }.buttonStyle(.glass)
                    }
                    ForEach(available) { row($0, included: false) }
                }
            }.padding(.horizontal, 28).padding(.bottom, 30)
        }.scrollIndicators(.hidden)
    }

    private func row(_ item: Wallpaper, included: Bool) -> some View {
        HStack(spacing: 16) {
            Poster(item, style: model.presets[item.id]).frame(width: 104, height: 59).clipShape(.rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).fontWeight(.semibold).lineLimit(1)
                Text(item.kind.name + "  ·  " + item.source).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.current?.id == item.id {
                Text(L("Установлено")).foregroundStyle(aqua).font(.callout)
            } else if included {
                Button { model.apply(item, fromPlaylist: true) } label: { Image(systemName: "play.fill") }.help(L("Установить"))
            }
            Button { model.togglePlaylistItem(item) } label: { Image(systemName: included ? "minus" : "plus") }
                .help(included ? L("Убрать из плейлиста") : L("В плейлист"))
        }.buttonStyle(.glass).buttonBorderShape(.circle).padding(.trailing, 5)
    }
}
