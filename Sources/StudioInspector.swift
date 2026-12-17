import SwiftUI

struct StudioInspector: View {
    @Binding var layer: StudioLayer
    @State private var section = 0

    var body: some View {
        VStack(spacing: 12) {
            if layer.canMove {
                Picker(L("Свойства слоя"), selection: $section) {
                    Text(L("Стиль")).tag(0)
                    Text(L("Положение")).tag(1)
                    Text(L("Движение")).tag(2)
                }.pickerStyle(.segmented).labelsHidden()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if layer.locked {
                        Label(L("Слой заблокирован"), systemImage: "lock.fill").foregroundStyle(.secondary)
                    } else if !layer.visible {
                        Label(L("Слой скрыт"), systemImage: "eye.slash").foregroundStyle(.secondary)
                    }
                    Group {
                        if section == 1 { transformControls }
                        else if section == 2 { motionControls }
                        else { contentControls }
                        Divider()
                        TextField(L("Название слоя"), text: $layer.name, prompt: Text(layer.title))
                            .textFieldStyle(.roundedBorder)
                    }.disabled(layer.locked)
                }.padding(.horizontal, 4).padding(.bottom, 16)
            }.scrollBounceBehavior(.basedOnSize).id(section)
        }
    }

    @ViewBuilder private var contentControls: some View {
        switch layer.content {
        case .text(let old):
            StudioTextControls(value: Binding(get: {
                if case .text(let text) = layer.content { return text }
                return old
            }, set: { layer.content = .text($0) }))
        case .art(let old):
            StudioArtControls(value: Binding(get: {
                if case .art(let art) = layer.content { return art }
                return old
            }, set: { layer.content = .art($0) }))
        case .particles(let old):
            StudioParticleControls(value: Binding(get: {
                if case .particles(let field) = layer.content { return field }
                return old
            }, set: { layer.content = .particles($0) }))
        }
    }

    @ViewBuilder private var transformControls: some View {
        slider(L("Непрозрачность"), value: $layer.opacity, bounds: 0...1)
        slider(L("Масштаб"), value: $layer.zoom, bounds: 0.1...4)
        slider(L("Поворот"), value: $layer.angle, bounds: -180...180, step: 0.5, units: .degrees)
        Divider()
        HStack(spacing: 12) {
            VStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { col in
                            let x = 0.2 + 0.3 * Double(col), y = 0.2 + 0.3 * Double(row)
                            Button {
                                var copy = layer
                                copy.x = x
                                copy.y = y
                                layer = copy
                            } label: {
                                let active = abs(layer.x - x) < 0.01 && abs(layer.y - y) < 0.01
                                Circle().fill(active ? aqua : Color.white.opacity(0.52))
                                    .frame(width: 6, height: 6).frame(width: 17, height: 17)
                                    .contentShape(.rect)
                            }.buttonStyle(.plain).accessibilityLabel(L("Позиция {0}", row * 3 + col + 1))
                        }
                    }
                }
            }.padding(6).background(.white.opacity(0.055), in: .rect(cornerRadius: 12))
            HStack(spacing: 5) {
                Text(L("Привязка")).fontWeight(.medium)
                InfoButton(L("Положение слоя"), L("Нажмите на точку или перетащите слой на холсте. Чтобы отключить привязку к центру при перетаскивании, удерживайте ⌥."))
            }
        }
        slider(L("По горизонтали"), value: $layer.x, bounds: 0...1)
        slider(L("По вертикали"), value: $layer.y, bounds: 0...1)
        Button(L("Сбросить положение")) {
            var copy = layer
            copy.x = 0.5
            copy.y = 0.5
            copy.angle = 0
            copy.zoom = 1
            layer = copy
        }.buttonStyle(.glass)
    }

    @ViewBuilder private var motionControls: some View {
        Picker(L("Анимация"), selection: $layer.motion) {
            ForEach(StudioLayer.Motion.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if layer.motion != .still {
            slider(L("Период"), value: $layer.duration, bounds: 0.5...60, step: 0.1, units: .seconds)
            if layer.motion != .spin { slider(L("Амплитуда"), value: $layer.amount, bounds: 0...1) }
        }
        Divider()
        slider(L("Параллакс слоя"), value: $layer.depth, bounds: -1...1,
               info: L("При отрицательных значениях слой движется за курсором, при положительных — в обратную сторону. При нуле слой не реагирует на курсор."))
        Button(L("Остановить движение")) {
            var copy = layer
            copy.depth = 0
            copy.motion = .still
            layer = copy
        }.buttonStyle(.glass)
    }
}

struct StudioParticleControls: View {
    @Binding var value: StudioParticles
    var body: some View {
        Group {
            Picker(L("Частицы"), selection: $value.mode) {
                ForEach(Ambience.allCases.filter { $0 != .none }, id: \.self) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            if value.mode == .snow {
                Picker(L("Характер снега"), selection: $value.settings.detail.style) {
                    Text(L("Пороша")).tag(SnowStyle.calm)
                    Text(L("Хлопья")).tag(SnowStyle.flakes)
                    Text(L("Метель")).tag(SnowStyle.blizzard)
                }.pickerStyle(.segmented).labelsHidden()
            }
            StudioTintRow(title: L("Цвет частиц"), tint: $value.settings.tint,
                          fallback: value.mode == .fireflies ? StudioColor(0xffc838) : .white)
            slider(L("Плотность"), value: $value.intensity, bounds: 0...1)
            slider(L("Размер"), value: $value.settings.size, bounds: 0.5...2)
            slider(L("Темп"), value: $value.settings.tempo, bounds: 0.25...2, units: .rate)
            if value.mode == .snow || value.mode == .rain {
                slider(L("Ветер"), value: $value.settings.wind, bounds: -1...1)
            }
        }
        Group {
            slider(L("Непрозрачность"), value: $value.settings.detail.opacity, bounds: 0...1)
            slider(L("Разброс по глубине"), value: $value.settings.detail.depth, bounds: 0...1.5)
            switch value.mode {
            case .snow: slider(L("Завихрения"), value: $value.settings.detail.swirl, bounds: 0...2)
            case .rain: slider(L("Длина капель"), value: $value.settings.detail.dropLength, bounds: 0.25...2.5)
            case .fireflies, .stars:
                slider(L("Мерцание"), value: $value.settings.detail.flicker, bounds: 0...1)
                if value.mode == .fireflies { slider(L("Радиус полёта"), value: $value.settings.detail.flight, bounds: 0...2) }
            case .none: EmptyView()
            }
            HStack {
                Button(L("Перемешать")) { value.settings.seed = .random(in: 1...UInt32.max) }
                    .help(L("Создать новые траектории частиц"))
                Button(L("Сбросить")) { value = StudioParticles(mode: value.mode) }
            }.buttonStyle(.glass)
        }
    }
}

struct StudioTintRow: View {
    var title: String
    @Binding var tint: StudioColor?
    var fallback: StudioColor
    var body: some View {
        HStack(spacing: 5) {
            StudioColorWell(title, color: Binding(get: { tint ?? fallback }, set: { tint = $0 }))
            if tint != nil {
                Button { tint = nil } label: { Image(systemName: "arrow.uturn.backward.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(L("Вернуть исходный цвет"))
            }
        }
    }
}

struct StudioTextControls: View {
    @Binding var value: StudioText
    @State private var moreType = false
    @State private var moreCaption = false
    private var clock: Bool { value.kind == .digital || value.kind == .analog }
    private var dial: Bool { value.kind == .analog }
    private var secondary: Bool { !value.caption.isEmpty || (clock && value.showDate) }
    private static let families = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

    var body: some View {
        Group {
            if value.kind == .text {
                TextField(L("Свой текст"), text: $value.text, axis: .vertical)
                    .lineLimit(2...8).textFieldStyle(.roundedBorder)
            } else {
                Picker(L("Тип"), selection: $value.kind) {
                    ForEach(StudioText.Kind.allCases.filter { $0 != .text }, id: \.self) { kind in
                        Label(kind.title, systemImage: kind.symbol).tag(kind)
                    }
                }
            }
            presets
            StudioColorWell(dial ? L("Циферблат") : L("Цвет текста"), color: $value.color)
            slider(dial ? L("Размер часов") : L("Кегль"), value: $value.fontSize, bounds: 12...320, step: 1, units: .points)
            if !dial { fontControls }
            timeControls
        }
        Group {
            Divider()
            TextField(L("Подпись"), text: $value.caption, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4)
            if secondary || dial { StudioColorWell(dial ? L("Акцент") : L("Цвет подписи"), color: $value.captionColor) }
            if secondary {
                DisclosureGroup(L("Шрифт подписи"), isExpanded: $moreCaption) {
                    VStack(spacing: 12) {
                        fontMenu($value.captionFontName)
                        slider(L("Размер подписи"), value: $value.captionSize, bounds: 8...120, step: 1, units: .points)
                    }.padding(.top, 8)
                }
            }
            Divider()
            StudioColorWell(L("Подложка"), color: $value.background)
            slider(L("Плотность фона"), value: $value.backgroundOpacity, bounds: 0...1)
            if value.backgroundOpacity > 0 {
                slider(L("Скругление"), value: $value.radius, bounds: 0...120, step: 1, units: .points)
            }
            slider(L("Тень"), value: $value.shadow, bounds: 0...1)
        }
    }

    private func fontMenu(_ font: Binding<String>) -> some View {
        Picker(L("Гарнитура"), selection: font) {
            Text(L("По стилю")).tag("")
            ForEach(Self.families, id: \.self) { family in Text(family).tag(family) }
        }.lineLimit(1)
    }
    @ViewBuilder private var fontControls: some View {
        fontMenu($value.fontName)
        HStack(spacing: 6) {
            Toggle(isOn: $value.bold) { Image(systemName: "bold") }.help(L("Полужирный"))
            Toggle(isOn: $value.italic) { Image(systemName: "italic") }.help(L("Курсив"))
            Spacer()
            Picker(L("Выравнивание"), selection: $value.alignment) {
                Image(systemName:"text.alignleft").tag(StudioText.Alignment.left)
                Image(systemName:"text.aligncenter").tag(StudioText.Alignment.center)
                Image(systemName:"text.alignright").tag(StudioText.Alignment.right)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 121)
        }.toggleStyle(.button).tint(aqua)
        DisclosureGroup(L("Интервалы"), isExpanded: $moreType) {
            VStack(spacing: 14) {
                slider(L("Между буквами"), value: $value.tracking, bounds: -8...32, step: 1, units: .points)
                slider(L("Между строками"), value: $value.lineSpacing, bounds: 0...60, step: 1, units: .points)
            }.padding(.top, 9)
        }
    }

    @ViewBuilder private var timeControls: some View {
        if clock || value.kind == .countdown {
            HStack {
                Toggle(L("Секунды"), isOn: $value.seconds)
                if clock {
                    Spacer()
                    Toggle(L("Дата"), isOn: $value.showDate)
                }
            }.toggleStyle(.switch).controlSize(.small).tint(aqua)
        }
        if value.kind == .digital {
            Picker(L("Формат"), selection: $value.twelveHour) {
                Text(L("24 часа")).tag(false)
                Text(L("12 часов")).tag(true)
            }.pickerStyle(.segmented)
        }
        if value.kind == .date || value.kind == .weekday || (clock && value.showDate) {
            Picker(L("Запись"), selection: $value.longDate) {
                Text(L("Полная")).tag(true)
                Text(L("Краткая")).tag(false)
            }.pickerStyle(.segmented)
        }
        if value.kind == .countdown {
            DatePicker(L("Событие"), selection: $value.deadline).datePickerStyle(.field).labelsHidden()
            TextField(L("После события"), text: $value.finishedText).textFieldStyle(.roundedBorder)
        }
    }

    private var presets: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 7) {
            ForEach(StudioText.Style.allCases, id: \.self) { style in
                Button {
                    var copy = value
                    copy.apply(style)
                    value = copy
                } label: {
                    StudioSample(style: style, selected: value.style == style, clock: clock)
                }.buttonStyle(.plain).help(style.title).accessibilityLabel(style.title)
            }
        }
    }
}

private struct StudioSample: View {
    let style: StudioText.Style
    let selected: Bool
    let clock: Bool
    var body: some View {
        var sample = StudioText()
        sample.apply(style)
        let font: Font = switch style {
        case .clean: .system(size: 20, weight: .light)
        case .editorial: .custom("Didot", size: 20)
        case .rounded: .system(size: 18, weight: .bold, design: .rounded)
        case .mono: .system(size: 17, weight: .regular, design: .monospaced)
        case .poster: .system(size: 19, weight: .black)
        case .glass: .system(size: 18, weight: .semibold)
        }
        return VStack(spacing: 4) {
            Text(clock ? "12:48" : L("Аа")).font(font).lineLimit(1)
                .foregroundStyle(Color(cgColor: sample.color.cgColor))
                .frame(maxWidth: .infinity).frame(height: 37)
                .background(Color(cgColor: sample.background.cgColor), in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? aqua : .white.opacity(0.11), lineWidth: selected ? 1.5 : 1) }
            Text(style.title).font(.system(size: 10)).lineLimit(1)
                .foregroundStyle(selected ? aqua : .white.opacity(0.72))
        }
    }
}
