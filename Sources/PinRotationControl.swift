import SwiftUI

struct PinRotationControl: View {
    let model: LibraryModel
    @State private var open = false
    @State private var choice: URL?
    private var mode: PinRotation { model.pinRotation }

    var body: some View {
        Button { choice = nil; open.toggle() } label: {
            HStack(spacing: 6) {
                if mode.busy { ProgressView().controlSize(.small) }
                else if mode.notice != nil { Image(systemName: "exclamationmark.circle") }
                else { Image(systemName: mode.enabled && !model.canRotatePins ? "pause.fill" : "shuffle") }
                Text(mode.enabled ? L("Смена · {0} мин", mode.minutes) : L("Автосмена"))
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(mode.enabled ? aqua : Color.primary)
        }
        .fixedSize()
        .help(mode.notice ?? L("Случайные обои из ленты Pinterest"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 6) {
                    Text(L("Обои из ленты")).font(.headline)
                    InfoButton(L("Случайные обои"), L("Фото из главной ленты показываются в случайном порядке. Автосмена работает и на других рабочих столах, даже если окно Liquid Engine закрыто. При выборе других обоев вручную автосмена отключится. Хранятся пять последних фото. Чтобы оставить фото, выберите его и нажмите «В библиотеку»."))
                    Spacer()
                    Toggle(L("Автосмена"), isOn: Binding(get: { mode.enabled }, set: { enabled in
                        if enabled { mode.start(model) } else { mode.stop() }
                    })).labelsHidden().toggleStyle(.switch).accessibilityLabel(L("Автосмена обоев из Pinterest"))
                }
                HStack {
                    Text(L("Интервал"))
                    Spacer()
                    Picker(L("Интервал"), selection: Binding(get: { mode.minutes }, set: { mode.setMinutes($0, model: model) })) {
                        ForEach(PinRotation.intervals, id: \.self) { Text(L("{0} мин", $0)).tag($0) }
                    }.labelsHidden().frame(width: 108)
                }
                if let reason = (mode.enabled ? model.pauseReason : nil) ?? mode.notice {
                    Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if mode.enabled {
                    Button { mode.advance(model) } label: {
                        HStack(spacing: 6) {
                            if mode.busy { ProgressView().controlSize(.small) }
                            else { Image(systemName: "forward.fill") }
                            Text(mode.busy ? L("Загрузка…") : L("Следующее фото"))
                        }.frame(maxWidth: .infinity)
                    }.buttonStyle(.glass).disabled(mode.busy || !model.canRotatePins)
                }
                if let latest = mode.history.recent.first {
                    let chosen = choice.flatMap { mode.history.recent.contains($0) ? $0 : nil } ?? latest
                    let saved = model.items.contains {
                        $0.url.deletingLastPathComponent().path == LibraryModel.pinFolder.path &&
                        $0.url.lastPathComponent == chosen.lastPathComponent
                    }
                    Divider()
                    Text(L("Последние фото")).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    HStack(spacing: 7) {
                        ForEach(mode.history.recent, id: \.self) { file in
                            Button { choice = file } label: {
                                Poster(PinRotation.wallpaper(file)).frame(width: 54, height: 54)
                                    .clipShape(.rect(cornerRadius: 9))
                                    .overlay {
                                        if file == chosen {
                                            RoundedRectangle(cornerRadius: 9).strokeBorder(aqua, lineWidth: 2)
                                        }
                                    }
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("Фото {0}", (mode.history.recent.firstIndex(of: file) ?? 0) + 1))
                            .accessibilityAddTraits(file == chosen ? .isSelected : [])
                        }
                    }.frame(height: 54)
                    HStack {
                        Button(chosen == model.current?.url ? L("Установлено") : L("Установить")) {
                            guard mode.history.contains(chosen) else { return }
                            model.apply(PinRotation.wallpaper(chosen))
                            open = false
                        }.disabled(chosen == model.current?.url)
                        Spacer()
                        Button(saved ? L("В библиотеке") : L("В библиотеку")) {
                            model.keepPin(chosen)
                        }.disabled(saved)
                    }.buttonStyle(.glass)
                }
            }
            .labelStyle(.titleAndIcon).controlSize(.regular).buttonStyle(.automatic)
            .padding(18).frame(width: 334)
        }
    }
}
