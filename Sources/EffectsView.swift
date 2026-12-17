import SwiftUI
import AVFoundation

private enum EditorTool: String {
    case crop = "Кадр"
    case color = "Цвет"
    case motion = "Эффекты"

}

private struct RenderKey: Equatable {
    let source: CGSize
    let viewport: CGSize
    let framing: PhotoFraming
}

struct EffectsView: View {
    @Bindable var model: LibraryModel
    let item: Wallpaper
    @State private var document: StudioDocument
    @State private var discard = false
    @State private var handles = true
    @State private var dragging = false
    @State private var tool: EditorTool
    @State private var media = EditorMedia()
    @State private var geometry = DesktopGeometry()
    @State private var previewScreen: UInt32
    @State private var enhanced: CGImage?
    @State private var enhancedKey: RenderKey?
    @State private var pointer = CGPoint.zero
    @State private var cursorVisible = false
    @State private var processing = false
    @State private var qualityMessage: String?
    @State private var requestID = UUID()
    @State private var playing = true
    @State private var visible = true
    @State private var guides = true
    @State private var grid = false
    @State private var original = false

    init(model: LibraryModel, item: Wallpaper) {
        self.model = model
        self.item = item
        _document = State(initialValue: StudioDocument(model.presets[item.id] ?? .init()))
        _previewScreen = State(initialValue: model.display)
        _tool = State(initialValue: item.kind == .image ? .crop : .motion)
    }

    private var draft: WallpaperEffects { document.draft }
    private var photo: Bool { item.kind == .image }
    private var frame: PhotoFraming { draft.framing ?? .init() }
    private var overlay: WallpaperOverlay { draft.overlay ?? .init() }
    private var renderKey: RenderKey { RenderKey(source: media.size, viewport: geometry.pixels, framing: frame) }
    private var animated: Bool { item.kind == .video || media.scene != nil || media.video != nil || draft.hasMotion }
    private var screen: NSScreen? {
        model.screens.first { screenID($0) == previewScreen } ?? NSScreen.main ?? model.screens.first
    }
    private func screenID(_ display: NSScreen) -> UInt32 {
        (display.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            HStack(spacing: 18) {
                stage
                inspector.frame(width: 296)
            }.padding(.leading, 25).padding(.trailing, 15).padding(.bottom, 15)
        }
        .background(Color(red: 0.065, green: 0.071, blue: 0.086))
        .onChange(of: document.draft) { _,_ in original = false }
        .onChange(of: document.selected) { _,_ in handles = true; original = false }
        .confirmationDialog(L("Закрыть без сохранения?"), isPresented: $discard, titleVisibility: .visible) {
            Button(L("Не сохранять"), role: .destructive) { model.editing = nil }
            Button(L("Продолжить редактирование"), role: .cancel) {}
        }
        .alert(L("Редактор"), isPresented: Binding(get: { document.notice != nil }, set: { if !$0 { document.notice = nil } })) {
            Button(L("Закрыть")) { document.notice = nil }
        } message: { Text(document.notice ?? "") }
        .onAppear {
            model.activeDocument = document
            geometry = .read(screen)
        }
        .onChange(of: previewScreen) { _,_ in geometry = .read(screen) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            geometry = .read(screen)
        }
        .task { await media.load(item) }
        .task(id: renderKey) { await updateQuality() }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            if let video = media.video, let end = event.object as? AVPlayerItem, end === video.currentItem, playing && visible {
                video.seek(to: .zero)
                video.rate = Float(draft.speed)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { event in
            guard let win = event.object as? NSWindow, win.styleMask.contains(.titled),
                  win.title == "Liquid Engine" else { return }
            visible = win.occlusionState.contains(.visible)
        }
        .onDisappear {
            if model.activeDocument === document { model.activeDocument = nil }
            media.stop()
            enhanced = nil
        }
    }

    private func updateQuality() async {
        let request = UUID()
        requestID = request
        enhanced = nil
        enhancedKey = nil
        qualityMessage = nil
        processing = false
        let key = renderKey
        let neural = key.framing.neural == true
        guard (key.framing.upscale || neural), let source = media.still else { return }
        do {
            try await Task.sleep(for: .milliseconds(neural ? 480 : 260))
            try Task.checkCancellation()
            processing = true
            defer { if requestID == request { processing = false } }
            let image: CGImage?
            if neural {
                image = try await key.framing.neuralEnhanced(source, viewport: key.viewport)
            } else {
                image = try await key.framing.enhanced(source, viewport: key.viewport)
            }
            try Task.checkCancellation()
            guard requestID == request else { return }
            enhanced = image
            enhancedKey = key
            if image == nil { qualityMessage = L("Исходного разрешения достаточно") }
        } catch {
            if !Task.isCancelled && requestID == request {
                qualityMessage = error.localizedDescription
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button { if document.dirty { discard = true } else { model.editing = nil } } label: { Image(systemName: "chevron.left").frame(width: 18, height: 23) }
                .buttonBorderShape(.circle).help(L("Назад без сохранения")).keyboardShortcut(.cancelAction)
            Text(item.title).font(.system(size: 16, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            if document.dirty { Circle().fill(aqua).frame(width: 6, height: 6).help(L("Есть несохранённые изменения")) }
            Spacer(minLength: 4)
            if !model.download.isEmpty { DownloadStatus(model: model).frame(width: 130) }
            StudioAI(document: document, media: media, display: geometry.pixels)
            StudioPresets(document: document)
            HStack(spacing: 6) {
                Button {
                    document.undo()
                } label: { Image(systemName: "arrow.uturn.backward") }
                    .help(L("Отменить последнее изменение")).disabled(!document.undoable).keyboardShortcut("z")
                Button {
                    document.redo()
                } label: { Image(systemName: "arrow.uturn.forward") }
                    .help(L("Повторить")).disabled(!document.redoable).keyboardShortcut("z", modifiers: [.command, .shift])
            }.buttonBorderShape(.circle).controlSize(.large)
            if model.current?.id != item.id {
                Button(L("Сохранить")) { finish(install: false) }.help(L("Сохранить в библиотеке")).controlSize(.large)
            }
            Button { finish(install: true) } label: {
                Label(model.current?.id == item.id ? L("Применить") : L("Установить"), systemImage: "checkmark")
                    .fontWeight(.semibold).foregroundStyle(.black.opacity(0.9)).padding(.horizontal, 4)
            }.buttonStyle(.glassProminent).tint(aqua).controlSize(.large).keyboardShortcut(.return, modifiers: .command)
                .disabled(media.loading || (photo && media.still == nil))
        }.buttonStyle(.glass).foregroundStyle(.white).padding(.leading, 107).padding(.trailing, 21).frame(height: 74)
    }

    private func finish(install: Bool) {
        model.save(draft, for: item)
        if install && model.current?.id != item.id { model.apply(item) }
        model.editing = nil
    }

    private var stage: some View {
        VStack(spacing: 10) {
            StudioTools(document: document) {
                document.selected = nil
                tool = .motion
            } selectArt: { art in
                let index = art.kind == .gradient ? document.layers.count : 0
                document.insert(StudioLayer(content: .art(art)), at: index)
            }
            HStack(spacing: 7) {
                Image(systemName: "display")
                if model.screens.count > 1 && model.display == 0 {
                    Menu(screen?.localizedName ?? L("Монитор")) {
                        ForEach(model.screens, id: \.self) { display in
                            Button(display.localizedName) { previewScreen = screenID(display) }
                        }
                    }.fixedSize()
                    InfoButton(L("Экран предпросмотра"), L("Выберите экран, чтобы проверить композицию. Обои установятся на всех экранах."))
                } else {
                    Text(screen?.localizedName ?? L("Монитор")).lineLimit(1)
                }
                Text(verbatim: "\(Int(geometry.pixels.width)) × \(Int(geometry.pixels.height))").monospacedDigit()
                Spacer()
                if original { Text(L("Оригинал")).foregroundStyle(aqua) }
                else if media.cover && media.still != nil { Text(L("Обложка")) }
                else if !media.loading && media.still == nil && media.video == nil && media.scene == nil {
                    Text(photo ? L("Не удалось открыть фото") : L("Фон недоступен")).foregroundStyle(.orange)
                }
            }.foregroundStyle(.secondary).font(.callout).padding(.top, 2)
            GeometryReader { proxy in
                let ratio = geometry.size.width / geometry.size.height
                let width = max(1, min(proxy.size.width, proxy.size.height * ratio))
                let stageSize = CGSize(width: width, height: width / ratio)
                preview(size: stageSize)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            HStack(spacing: 9) {
                if animated {
                    Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                        .keyboardShortcut(.space, modifiers: []).help(L("Пауза предпросмотра"))
                }
                toggle("square.grid.3x3", active: $grid, hint: L("Сетка"))
                if !document.layers.isEmpty {
                    toggle("square.dashed", active: $handles, hint: L("Рамка выделения"))
                    InfoButton(L("Рамка выделения"), L("Включите рамку и перетащите слой по холсту. Потяните за угол рамки, чтобы изменить размер, или за кружок над ней, чтобы повернуть слой."))
                }
                toggle("rectangle.3.group", active: $guides, hint: L("Рабочий стол и виджеты"))
                toggle("circle.lefthalf.filled", active: $original, hint: L("Сравнить с оригиналом"))
                Spacer(minLength: 6)
                Text(previewStatus).foregroundStyle(.secondary).font(.callout).lineLimit(1)
            }.frame(height: 42).padding(.bottom, 7)
        }
    }

    private var previewStatus: String {
        if original { return L("Исходный вариант") }
        if let layer = document.selection, layer.canMove, layer.visible, layer.locked, handles {
            return L("Слой заблокирован")
        }
        if guides && !geometry.widgets.isEmpty { return L("Рабочий стол и виджеты") }
        return guides ? L("Рабочий стол") : L("Только обои")
    }

    private func toggle(_ symbol: String, active: Binding<Bool>, hint: String) -> some View {
        Button { active.wrappedValue.toggle() } label: {
            Image(systemName: symbol).frame(width: 21, height: 23)
                .foregroundStyle(active.wrappedValue ? aqua : Color.white.opacity(0.82))
        }.buttonStyle(.glass).buttonBorderShape(.circle).help(hint).accessibilityLabel(hint)
            .accessibilityValue(active.wrappedValue ? L("Включено") : L("Выключено"))
    }

    private func preview(size: CGSize) -> some View {
        ZStack {
            if media.loading {
                Color.black.opacity(0.5)
                ProgressView().controlSize(.small)
            } else {
                EditorSurface(media: media, enhanced: original || enhancedKey != renderKey ? nil : enhanced,
                              options: original ? .init() : draft, playing: playing && visible, position: pointer, cursorVisible: cursorVisible)
            }
            if !media.loading {
                DesktopGuides(geometry: geometry, visible: guides, shade: model.shadeNotch,
                              grid: grid || (dragging && document.selected == nil && photo))
            }
        }
        .frame(width: size.width, height: size.height)
        .modifier(StudioCanvas(size: size, image: media.size, crop: photo && media.still != nil && tool == .crop, enabled: !original && !media.loading,
                               handles: handles, document: document, pointer: $pointer, dragging: $dragging))
        .clipShape(.rect(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.15)) }
        .shadow(color: .black.opacity(0.4), radius: 11, y: 6)
        .contentShape(.rect)
        .onContinuousHover { phase in
            guard playing, !dragging, draft.parallax > 0 || media.scene != nil || overlay.needsPointer || draft.hasPointerLayers else { return }
            if case .active(let point) = phase {
                cursorVisible = true
                pointer = CGPoint(x: point.x * 2 / size.width - 1, y: 1 - point.y * 2 / size.height)
            } else { cursorVisible = false; pointer = .zero }
        }
    }

    private func reframe(_ value: PhotoFraming) {
        let crop = value.clamped(image: media.size, viewport: geometry.size)
        document.draft.framing = crop == .init() ? nil : crop
        original = false
    }

    private func change(_ update: () -> Void) {
        document.begin()
        update()
        document.end()
    }

    private var inspector: some View {
        VStack(spacing: 12) {
            StudioLayerList(document: document, photo: photo)
            Divider()
            if let selected = document.selection {
                StudioInspector(layer: document.binding(selected)).id(selected.id)
            } else {
                Picker(L("Инструмент"), selection: $tool) {
                    if photo { Text(L(EditorTool.crop.rawValue)).tag(EditorTool.crop) }
                    Text(L(EditorTool.color.rawValue)).tag(EditorTool.color)
                    Text(L(EditorTool.motion.rawValue)).tag(EditorTool.motion)
                }.pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        switch tool {
                        case .crop: cropControls.disabled(media.still == nil)
                        case .color: colorControls
                        case .motion: motionControls
                        }
                    }.padding(.horizontal, 4).padding(.bottom, 16)
                }.scrollBounceBehavior(.basedOnSize).id(tool)
            }
            Divider()
            HStack {
                Button { document.reset() } label: { Label(L("Сбросить всё"), systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.plain).disabled(draft == .init())
                Spacer()
                if photo && frame != .init(), tool == .crop, document.selected == nil {
                    Button(L("Сбросить кадр")) { document.draft.framing = nil }.buttonStyle(.plain).foregroundStyle(aqua)
                } else if let selected = document.selection {
                    Button(L("К фону")) { document.selected = nil }.buttonStyle(.plain).foregroundStyle(aqua)
                        .accessibilityLabel(L("Настроить фон вместо слоя ") + selected.title)
                }
            }.font(.callout)
        }
        .padding(15)
        .background(.white.opacity(0.052), in: .rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.065)) }
    }

    private func rotate(_ degrees: Double) {
        change {
            var crop = frame
            crop.rotation += degrees
            if crop.rotation > 180 { crop.rotation -= 360 }
            if crop.rotation < -180 { crop.rotation += 360 }
            reframe(crop)
        }
    }

    @ViewBuilder private var cropControls: some View {
        slider(L("Масштаб"), value: Binding(get: { frame.zoom }, set: { zoom in
            var crop = frame
            crop.offsetX *= zoom / crop.zoom
            crop.offsetY *= zoom / crop.zoom
            crop.zoom = zoom
            reframe(crop)
        }), bounds: 1...8, info: L("Перетащите фото на холсте. Сведите или разведите два пальца на трекпаде, чтобы изменить масштаб."))
        slider(L("Поворот"), value: Binding(get: { frame.rotation }, set: { angle in
            var crop = frame
            crop.rotation = angle
            reframe(crop)
        }), bounds: -180...180, step: 0.5, units: .degrees)
        HStack(spacing: 8) {
            Button { rotate(-90) } label: { Image(systemName: "rotate.left").frame(width: 24) }.help(L("На 90° влево"))
            Button { rotate(90) } label: { Image(systemName: "rotate.right").frame(width: 24) }.help(L("На 90° вправо"))
            Spacer()
            Button(L("По центру")) {
                change {
                    var crop = frame
                    crop.offsetX = 0
                    crop.offsetY = 0
                    reframe(crop)
                }
            }
        }.buttonStyle(.glass).controlSize(.large)
        Divider()
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text(L("Апскейл")).fontWeight(.medium)
                InfoButton(L("Апскейл"), L("Увеличивает небольшие фото. Обычный режим использует фильтр Lanczos и повышает резкость. Нейросеть FSRCNN увеличивает изображение вдвое. Обработка выполняется на Mac."))
            }
            Picker(L("Апскейл"), selection: Binding(get: { frame.neural == true ? 2 : frame.upscale ? 1 : 0 }, set: { mode in
                change {
                    var crop = frame
                    crop.upscale = mode != 0
                    crop.neural = mode == 2 ? true : nil
                    reframe(crop)
                }
            })) {
                Text(L("Выкл")).tag(0)
                Text(L("Обычный")).tag(1)
                Text(L("Нейросеть")).tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            if processing || qualityMessage != nil {
                HStack(spacing: 6) {
                    if processing { ProgressView().controlSize(.mini) }
                    Text(processing ? L("Улучшаем изображение…") : qualityMessage ?? "")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if geometry.shade > 0 {
            Divider()
            HStack(spacing: 5) {
                Toggle(L("Скрывать вырез экрана"), isOn: $model.shadeNotch).toggleStyle(.switch).controlSize(.small).tint(aqua)
                InfoButton(L("Скрывать вырез экрана"), L("Общая настройка для всех обоев. На дисплеях с вырезом верхняя часть фона затемняется."))
            }
        }
    }

    @ViewBuilder private var colorControls: some View {
        @Bindable var document = document
        slider(L("Яркость"), value: $document.draft.brightness, bounds: -0.5...0.5)
        slider(L("Контраст"), value: $document.draft.contrast, bounds: 0.5...1.5)
        slider(L("Насыщенность"), value: $document.draft.saturation, bounds: 0...2)
        slider(L("Температура"), value: Binding(get: { draft.temperature ?? 0 }, set: {
            document.draft.temperature = $0 == 0 ? nil : $0
        }), bounds: -1...1)
        slider(L("Цветовой тон"), value: Binding(get: { draft.hue ?? 0 }, set: {
            document.draft.hue = $0 == 0 ? nil : $0
        }), bounds: -180...180, step: 1, units: .degrees)
        slider(L("Виньетка"), value: $document.draft.vignette, bounds: 0...1)
        if draft.vignette > 0 {
            StudioTintRow(title: L("Цвет краёв"), tint: $document.draft.vignetteTint, fallback: .black)
        }
        Divider()
        Button(L("Вернуть исходные цвета")) {
            var next = draft
            next.brightness = 0
            next.contrast = 1
            next.saturation = 1
            next.vignette = 0
            next.vignetteTint = nil
            next.temperature = nil
            next.hue = nil
            document.draft = next
        }.buttonStyle(.glass)
    }

    private func setting<T>(_ key: WritableKeyPath<WallpaperOverlay, T>) -> Binding<T> {
        Binding(get: { overlay[keyPath: key] }, set: { newValue in
            var value = overlay
            value[keyPath: key] = newValue
            document.draft.overlay = value == .init() ? nil : value.normalized
        })
    }

    @ViewBuilder private var motionControls: some View {
        @Bindable var document = document
        if item.kind == .video || item.kind == .scene {
            slider(L("Скорость"), value: $document.draft.speed, bounds: 0.25...2, units: .rate)
        }
        slider(L("Параллакс"), value: $document.draft.parallax, bounds: 0...1,
               info: L("Проведите курсором над обоями, чтобы увидеть смещение фона. Чем выше значение, тем сильнее смещение."))
        HStack(spacing: 5) {
            Picker(L("За курсором"), selection: setting(\.cursor)) {
                Text(L("Нет")).tag(CursorStyle.none)
                Label(L("Свечение"), systemImage: "light.max").tag(CursorStyle.glow)
                Label(L("Круги на воде"), systemImage: "water.waves").tag(CursorStyle.ripples)
                Label(L("Шлейф"), systemImage: "sparkles").tag(CursorStyle.trail)
            }
            InfoButton(L("Эффект курсора"), L("Выберите эффект и проведите курсором по холсту, чтобы увидеть его в движении."))
        }
        if overlay.cursor != .none {
            StudioTintRow(title: L("Цвет эффекта"), tint: setting(\.cursorTint), fallback: StudioColor(0xa6e1ff))
            slider(L("Сила эффекта"), value: setting(\.strength), bounds: 0...1)
            slider(L("Размер"), value: setting(\.cursorSize), bounds: 0.5...2)
            slider(L("Длительность"), value: setting(\.cursorDuration), bounds: 0.5...2, units: .rate)
            Button(L("Сбросить курсор")) {
                document.draft.overlay = WallpaperOverlay(cursor: overlay.cursor)
            }.buttonStyle(.plain).foregroundStyle(aqua)
        }
        Divider()
        Text(L("Добавить слой частиц")).fontWeight(.medium)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(Ambience.allCases.filter { $0 != .none }, id: \.self) { mode in
                Button { document.addWeather(mode) } label: {
                    Label(mode.title, systemImage: mode.symbol).frame(maxWidth: .infinity)
                }.buttonStyle(.glass)
            }
        }
        if let missing = media.scene?.unsupportedEffects, !missing.isEmpty {
            Divider()
            DisclosureGroup(L("Ограничения сцены")) {
                Text(missing.map { String($0.prefix(85)) }.joined(separator: "\n")).font(.caption)
                    .foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
