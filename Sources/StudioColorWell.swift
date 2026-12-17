import AppKit
import SwiftUI

struct StudioColorWell: View {
    private let title: String
    @Binding private var color: StudioColor
    @State private var presented = false
    @State private var original: StudioColor
    @State private var sampler: NSColorSampler?

    init(_ title: String, color: Binding<StudioColor>) {
        self.title = title
        _color = color
        _original = State(initialValue: color.wrappedValue)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Button {
                    original = color
                    presented = true
                } label: {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(cgColor: color.cgColor))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.25)) }
                        .frame(width: 32, height: 21)
                }
                .buttonStyle(.plain)
                .help(L("Выбрать цвет"))
                .accessibilityLabel(L("Выбрать цвет. ") + title)
                .accessibilityValue(color.hex)
                .popover(isPresented: $presented, arrowEdge: .leading) {
                    Palette(title: title, color: $color, original: original, sample: sample)
                        .preferredColorScheme(.dark)
                }
                HexEditor(color: $color)
            }
            .padding(4).padding(.trailing, 2)
            .background(.white.opacity(0.06), in: .rect(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.11)) }
        }
        .environment(\.colorScheme, .dark)
    }

    private func sample() {
        guard sampler == nil else { return }
        presented = false
        let picker = NSColorSampler()
        sampler = picker
        picker.show { selection in
            sampler = nil
            guard let selection, let value = StudioColor(selected: selection) else { return }
            color = value
        }
    }

    private struct HexEditor: View {
        @Binding var color: StudioColor
        @State private var entry = ""
        @State private var initial = StudioColor.white
        @FocusState private var focused: Bool
        private var invalid: Bool { focused && StudioColor(hex: entry) == nil }

        var body: some View {
            TextField("#RRGGBB", text: $entry)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .frame(width: 64)
                .focused($focused)
                .foregroundStyle(invalid ? Color.orange : Color.primary)
                .help(invalid ? L("Нужно шесть цифр от 0 до 9 или букв от A до F") : L("Введите код цвета, например #35B8FF"))
                .accessibilityLabel(L("Цвет в формате HEX"))
                .onChange(of: color, initial: true) { _, value in
                    if !focused || StudioColor(hex: entry)?.hex != value.hex { entry = value.hex }
                }
                .onChange(of: focused) { _, active in
                    if active { initial = color } else { entry = color.hex }
                }
                .onChange(of: entry) { _, text in
                    guard focused, let value = StudioColor(hex: text), value.hex != color.hex else { return }
                    color = value
                }
                .onKeyPress(keys: [.return], phases: .down) { key in
                    guard key.modifiers.isEmpty else { return .ignored }
                    commit()
                    return .handled
                }
                .onSubmit(commit)
                .submitScope()
                .onExitCommand {
                    guard focused else { return }
                    if color != initial { color = initial }
                    entry = initial.hex
                    focused = false
                }
        }

        private func commit() {
            guard let value = StudioColor(hex: entry) else { return }
            if value.hex != color.hex { color = value }
            entry = value.hex
            focused = false
        }
    }

    private struct Palette: View {
        let title: String
        @Binding var color: StudioColor
        let original: StudioColor
        let sample: () -> Void
        @State private var hue = 0.0
        @State private var saturation = 0.0
        @State private var brightness = 0.0
        private static let swatches = [
            0xffffff, 0xff9f9e, 0xffc28a, 0xffe68d, 0xbbed91,
            0x7cead2, 0x80e0ff, 0x91aeff, 0xc3a3ff, 0xffa3dc,
            0x000000, 0xff454b, 0xff862e, 0xffc32b, 0x52d961,
            0x00bca5, 0x00ace9, 0x3972fa, 0x8e56ea, 0xf13e9c
        ].map(StudioColor.init)
        private static let spectrum = (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) }

        var body: some View {
            VStack(spacing: 13) {
                HStack(spacing: 6) {
                    Text(title).font(.headline).lineLimit(1)
                    Spacer(minLength: 2)
                    Button { color = original } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Color(cgColor: original.cgColor))
                                .overlay { Circle().strokeBorder(.white.opacity(0.3)) }
                                .frame(width: 12, height: 12)
                            Text(L("Вернуть"))
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(original == color)
                    .help(L("Вернуть исходный цвет ") + original.hex)
                }
                board
                hueBar
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 10), spacing: 6) {
                    ForEach(Self.swatches, id: \.self) { value in swatch(value) }
                }
                Divider()
                VStack(spacing: 5) {
                    channel(L("Красный"), "R", \.red, .red)
                    channel(L("Зелёный"), "G", \.green, .green)
                    channel(L("Синий"), "B", \.blue, .blue)
                }
                HStack(spacing: 9) {
                    HexEditor(color: $color)
                        .padding(.horizontal, 6).frame(height: 25)
                        .background(.white.opacity(0.08), in: .rect(cornerRadius: 6))
                    Spacer(minLength: 0)
                    Button(action: sample) {
                        Image(systemName: "eyedropper").frame(width: 17, height: 16)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel(L("Пипетка")).help(L("Взять цвет с экрана"))
                    ColorPicker(L("Палитра"), selection: nativeColor, supportsOpacity: false)
                        .font(.callout)
                        .help(L("Открыть палитру macOS"))
                        .accessibilityLabel(L("Палитра macOS"))
                }
            }
            .frame(width: 234)
            .padding(15)
            .onChange(of: color, initial: true) { _, value in
                let value = value.normalized
                let rgb = NSColor(srgbRed: value.red, green: value.green, blue: value.blue, alpha: 1)
                brightness = rgb.brightnessComponent
                if brightness > 0 { saturation = rgb.saturationComponent }
                // Greys and black have no hue. Keep the last meaningful one,
                // including the right-hand red endpoint of the spectrum.
                if brightness > 0, saturation > 0, abs(hue - rgb.hueComponent) < 0.99999 {
                    hue = rgb.hueComponent
                }
            }
        }

        private var nativeColor: Binding<Color> {
            Binding(get: { Color(cgColor: color.cgColor) }, set: { chosen in
                if let value = StudioColor(selected: NSColor(chosen)) { color = value }
            })
        }

        private var board: some View {
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    LinearGradient(colors: [.white, Color(hue: hue, saturation: 1, brightness: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                }
                .clipShape(.rect(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.13)) }
                .overlay(alignment: .topLeading) {
                    marker(Color(cgColor: color.cgColor))
                        .position(x: saturation * size.width, y: (1 - brightness) * size.height)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    saturation = min(1, max(0, event.location.x / max(1, size.width)))
                    brightness = 1 - min(1, max(0, event.location.y / max(1, size.height)))
                    updateHSV()
                })
            }
            .frame(height: 116)
            .accessibilityHidden(true)
        }

        private var hueBar: some View {
            GeometryReader { geo in
                let width = geo.size.width
                Capsule().fill(LinearGradient(colors: Self.spectrum, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 10)
                    .overlay(alignment: .leading) {
                        marker(Color(hue: hue, saturation: 1, brightness: 1))
                            .position(x: hue * width, y: 5)
                    }
                    .frame(height: 18)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                        hue = min(1, max(0, event.location.x / max(1, width)))
                        updateHSV()
                    })
            }
            .frame(height: 18)
            .accessibilityHidden(true)
        }

        private func updateHSV() {
            nativeColor.wrappedValue = Color(hue: hue, saturation: saturation, brightness: brightness)
        }

        private func marker(_ fill: Color) -> some View {
            Circle().fill(fill).overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                .frame(width: 15, height: 15)
                .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                .allowsHitTesting(false)
        }

        private func swatch(_ value: StudioColor) -> some View {
            let selected = value.hex == color.hex
            return Button { color = value } label: {
                Circle().fill(Color(cgColor: value.cgColor))
                    .overlay { Circle().strokeBorder(.white.opacity(0.21)) }
                    .overlay {
                        if selected {
                            Circle().inset(by: -2).stroke(.white, lineWidth: 1.5)
                                .shadow(color: .black.opacity(0.6), radius: 1)
                        }
                    }
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Цвет ") + value.hex)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }

        private func channel(_ title: String, _ letter: String, _ key: WritableKeyPath<StudioColor, Double>,
                             _ accent: Color) -> some View {
            let binding = Binding(get: { color.normalized[keyPath: key] * 255 }, set: { component in
                color[keyPath: key] = component / 255
            })
            return HStack(spacing: 7) {
                Text(letter).fontWeight(.semibold).foregroundStyle(accent).frame(width: 12)
                Slider(value: binding, in: 0...255, step: 1) { Text(title) }
                    .labelsHidden().tint(accent).controlSize(.small)
                Text(String(Int(binding.wrappedValue.rounded())))
                    .font(.system(size: 11, design: .monospaced)).frame(width: 25, alignment: .trailing)
            }
        }
    }
}

private extension StudioColor {
    init?(selected: NSColor) {
        guard let rgb = selected.usingColorSpace(.sRGB) else { return nil }
        self = StudioColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent).normalized
    }
}
