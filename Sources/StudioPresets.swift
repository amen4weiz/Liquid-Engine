import SwiftUI
import AppKit

struct StudioPresets: View {
    let document: StudioDocument
    @State private var presented = false

    var body: some View {
        Button {
            presented.toggle()
        } label: {
            Label(L("Наборы"), systemImage: "square.stack.3d.up").labelStyle(.titleAndIcon)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            PresetLibrary(document: document) { presented = false }
        }
    }
}

private struct PresetLibrary: View {
    let document: StudioDocument
    let close: () -> Void
    @State private var personal = false
    @State private var saved = [StudioPreset]()
    @State private var name = ""
    @State private var pending: StudioPreset?
    @State private var confirmRemoval = false

    private var cleanName: String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker(L("Наборы"), selection: $personal) {
                Text(L("Готовые")).tag(false)
                Text(L("Мои")).tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if personal { myPresets } else { gallery }
            Divider()
            Label(L("Набор заменит слои и эффекты. Кадр сохранится. Отмена — ⌘Z."),
                  systemImage: "arrow.uturn.backward")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 402, height: 436)
        .onAppear { saved = StudioPreset.load() }
        .confirmationDialog(L("Удалить набор «{0}»?", pending?.name ?? ""), isPresented: $confirmRemoval,
                            titleVisibility: .visible, presenting: pending) { item in
            Button(L("Удалить"), role: .destructive) {
                saved = StudioPreset.load().filter { $0.id != item.id }
                StudioPreset.save(saved)
                pending = nil
            }
            Button(L("Отмена"), role: .cancel) { pending = nil }
        } message: { _ in
            Text(L("Оформление текущих обоев сохранится."))
        }
    }

    private var gallery: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            ForEach(PresetSample.allCases, id: \.self) { sample in
                Button {
                    apply(sample.style)
                } label: {
                    PresetCard(sample: sample)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Применить набор «{0}»", L(sample.rawValue)))
                .accessibilityHint(sample.detail)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private var myPresets: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 5) {
                Text(L("Сохранить текущее оформление")).font(.headline)
                InfoButton(L("Мои наборы"), L("Сохраните слои и эффекты, чтобы применить их к другим обоям. Настройки кадра в набор не входят."))
            }
            HStack(spacing: 8) {
                TextField(L("Название набора"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { save() }
                    .onChange(of: name) { _, value in
                        if value.count > 80 { name = String(value.prefix(80)) }
                    }
                Button(L("Сохранить"), action: save)
                    .buttonStyle(.glassProminent)
                    .disabled(cleanName.isEmpty)
            }
            if saved.isEmpty {
                ContentUnavailableView(L("Здесь будут ваши наборы"), systemImage: "square.stack.3d.up")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(saved) { item in
                            HStack(spacing: 8) {
                                Button {
                                    apply(item.style)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.style.stack.first?.symbol ?? "slider.horizontal.3")
                                            .font(.title3)
                                            .foregroundStyle(aqua)
                                            .frame(width: 32, height: 32)
                                            .background(aqua.opacity(0.10), in: .rect(cornerRadius: 9))
                                        Text(item.name).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(L("Применить набор «{0}»", item.name))
                                Button {
                                    pending = item
                                    confirmRemoval = true
                                } label: {
                                    Image(systemName: "trash").frame(width: 24, height: 24)
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(L("Удалить набор «{0}»", item.name))
                            }
                            .padding(7)
                            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func apply(_ value: WallpaperEffects) {
        document.apply(value)
        close()
    }

    private func save() {
        guard !cleanName.isEmpty else { return }
        var style = document.draft.normalized
        style.framing = nil
        let item = StudioPreset(name: cleanName, style: style)
        saved = [item] + StudioPreset.load()
        StudioPreset.save(saved)
        name = ""
    }
}

private enum PresetSample: String, CaseIterable {
    case morning = "Тихое утро"
    case calendar = "Календарь"
    case midnight = "Полночь"
    case lanterns = "Светлячки"

    var detail: String {
        switch self {
        case .morning: L("Время, дата и линия")
        case .calendar: L("День недели и дата")
        case .midnight: L("Циферблат и звёзды")
        case .lanterns: L("Огоньки и свет курсора")
        }
    }

    var style: WallpaperEffects {
        switch self {
        case .morning:
            let clock = StudioText(kind: .digital, showDate: true, fontSize: 148, captionSize: 34, shadow: 0.45)
            let line = StudioArt(kind: .line, width: 212, height: 3, radius: 1.5, color: .white, alpha: 0.78)
            return WallpaperEffects(brightness: -0.035, saturation: 0.89, vignette: 0.23, layers: [
                StudioLayer(y: 0.30, content: .text(clock)),
                StudioLayer(y: 0.465, content: .art(line))
            ])
        case .calendar:
            var day = StudioText(kind: .weekday, fontSize: 136)
            day.apply(.editorial)
            day.italic = true
            day.backgroundOpacity = 0
            day.shadow = 0.44
            let date = StudioText(kind: .date, fontSize: 43, tracking: 3, color: StudioColor(0xffe6c1), shadow: 0.5)
            let tone = StudioArt(kind: .gradient, color: StudioColor(0x291635), second: StudioColor(0x8c4c33),
                                 alpha: 0.52, secondAlpha: 0.12, gradient: true, angle: 90)
            return WallpaperEffects(saturation: 0.84, vignette: 0.32, layers: [
                StudioLayer(y: 0.36, content: .text(day)),
                StudioLayer(y: 0.505, content: .text(date)),
                StudioLayer(content: .art(tone))
            ], temperature: 0.12)
        case .midnight:
            let clock = StudioText(kind: .analog, fontSize: 100, captionColor: StudioColor(0xa6eaff), seconds: true)
            let stars = StudioParticles(mode: .stars, intensity: 0.66,
                                        settings: WeatherSettings(tempo: 0.62, size: 1.35, tint: StudioColor(0xc9e6ff)))
            let blue = StudioArt(kind: .gradient, color: StudioColor(0x071130), second: StudioColor(0x302a5c),
                                 alpha: 0.76, secondAlpha: 0.34, gradient: true, angle: 90)
            return WallpaperEffects(brightness: -0.06, contrast: 1.07, vignette: 0.50, layers: [
                StudioLayer(y: 0.35, content: .text(clock)),
                StudioLayer(content: .particles(stars)),
                StudioLayer(content: .art(blue))
            ])
        case .lanterns:
            let amber = StudioColor(0xffcd6b)
            let glow = WallpaperOverlay(cursor: .glow, strength: 0.72, cursorSize: 1.25, cursorTint: amber)
            let field = StudioParticles(mode: .fireflies, intensity: 0.58,
                                        settings: WeatherSettings(tempo: 0.75, size: 1.45,
                                                                  custom: WeatherDetail(flicker: 0.7, flight: 1.3), tint: amber))
            let dusk = StudioArt(kind: .gradient, color: StudioColor(0x321f42), second: StudioColor(0x091b26),
                                 alpha: 0.26, secondAlpha: 0.64, gradient: true, angle: 90)
            return WallpaperEffects(contrast: 1.04, vignette: 0.4, overlay: glow, layers: [
                StudioLayer(content: .particles(field)),
                StudioLayer(content: .art(dusk))
            ], temperature: 0.14)
        }
    }
}

private struct PresetCard: View {
    let sample: PresetSample
    @State private var picture: CGImage?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Color.black.opacity(0.16)
                if let picture {
                    Image(decorative: picture, scale: 2)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(height: 94)
            .clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(L(sample.rawValue)).font(.headline)
                Text(sample.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(.quaternary.opacity(0.55))
        .clipShape(.rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(hovering ? aqua : Color.primary.opacity(0.11),
                                                           lineWidth: hovering ? 1.5 : 1)
        }
        .contentShape(.rect(cornerRadius: 13))
        .onHover { hovering = $0 }
        .onAppear { if picture == nil { picture = makePreview() } }
    }

    // Render a still thumbnail once. The sample landscape is illustrative
    // and never enters the saved style or replaces the user's wallpaper.
    private func makePreview() -> CGImage? {
        let size = CGSize(width: 360, height: 194)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: 360, height: 194, bitsPerComponent: 8,
                                  bytesPerRow: 1440, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sky: (Int, Int) = switch sample {
        case .morning: (0x407991, 0xf6c29d)
        case .calendar: (0x6d547a, 0xf8a15c)
        case .midnight: (0x10183a, 0x7d89bf)
        case .lanterns: (0x35565e, 0xa18459)
        }
        func gradient(_ start: CGColor, _ end: CGColor) -> CGGradient {
            CGGradient(colorsSpace: space, colors: [start, end] as CFArray, locations: [0, 1])!
        }
        ctx.drawLinearGradient(gradient(StudioColor(sky.0).cgColor, StudioColor(sky.1).cgColor),
                               start: CGPoint(x: 0, y: 194), end: CGPoint(x: 0, y: 21), options: .drawsAfterEndLocation)
        for i in 0..<3 {
            let y = CGFloat(74 - i * 19)
            ctx.move(to: .zero)
            ctx.addLine(to: CGPoint(x: 0, y: y))
            ctx.addCurve(to: CGPoint(x: 360, y: y - 10),
                         control1: CGPoint(x: 122, y: y + (i == 1 ? 80 : -75)),
                         control2: CGPoint(x: 232, y: y + (i == 1 ? -100 : 67)))
            ctx.addLine(to: CGPoint(x: 360, y: 0))
            ctx.closePath()
            ctx.setFillColor(StudioColor(0x081d2b).cgColor.copy(alpha: 0.30 + CGFloat(i) * 0.17)!)
            ctx.fillPath()
        }
        let style = sample.style
        for layer in style.stack.reversed() {
            let center = CGPoint(x: layer.x * size.width, y: (1 - layer.y) * size.height)
            switch layer.content {
            case .art(let art) where art.kind == .gradient:
                let from = art.color.cgColor.copy(alpha: art.alpha)!
                let to = art.second.cgColor.copy(alpha: art.secondAlpha)!
                ctx.drawLinearGradient(gradient(from, to), start: CGPoint(x: 0, y: 194), end: .zero, options: [])
            case .art(let art):
                let w = art.size(in: size).width
                ctx.setFillColor(art.color.cgColor.copy(alpha: art.alpha)!)
                ctx.fill(CGRect(x: center.x - w / 2, y: center.y, width: w, height: 1.5))
            case .text(let text):
                let renderer = StudioTextRenderer()
                renderer.setRunning(false)
                renderer.update(text, viewport: size, scale: 1)
                ctx.saveGState()
                ctx.translateBy(x: center.x - renderer.root.bounds.midX, y: center.y - renderer.root.bounds.midY)
                renderer.root.render(in: ctx)
                ctx.restoreGState()
                renderer.stop()
            case .particles(let particles):
                let stars = particles.mode == .stars
                let color = (particles.settings.tint ?? .white).cgColor
                let halo = gradient(color.copy(alpha: 0.54)!, color.copy(alpha: 0)!)
                for i in 0..<(stars ? 72 : 30) {
                    let x = CGFloat((i * 181 + i * i * 7 + 27) % 359)
                    let y = CGFloat((i * 71 + i * i * 13 + 36) % 193)
                    let point = CGPoint(x: x, y: y)
                    let radius = (stars ? 0.56 : 1.35) + CGFloat(i % 5) * 0.22
                    if !stars || i.isMultiple(of: 6) {
                        ctx.drawRadialGradient(halo, startCenter: point, startRadius: 0,
                                               endCenter: point, endRadius: radius * (stars ? 3 : 6), options: [])
                    }
                    ctx.setFillColor(color.copy(alpha: 0.6 + CGFloat(i % 4) * 0.12)!)
                    ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
                }
            }
        }
        if let glow = style.overlay?.cursorTint {
            let p = CGPoint(x: 201, y: 94)
            ctx.drawRadialGradient(gradient(glow.cgColor.copy(alpha: 0.64)!, glow.cgColor.copy(alpha: 0)!),
                                   startCenter: p, startRadius: 0, endCenter: p, endRadius: 68, options: [])
        }
        return ctx.makeImage()
    }
}
