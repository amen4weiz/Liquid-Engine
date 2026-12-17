import SwiftUI

struct StudioArtControls: View {
    @Binding var value: StudioArt
    @State private var pixels: CGSize?
    @State private var problem: String?

    private var art: StudioArt { value.normalized }
    private var photo: Bool { value.kind == .image }
    private var screen: Bool { value.kind == .gradient }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if photo {
                imageControls
                Divider()
            }
            if !screen {
                dimensions
                Divider()
            }
            if !photo {
                fill
                if !screen { Divider() }
            }
            if !screen {
                slider(L("Обводка"), \.strokeWidth, 0...art.maxStroke, step: 0.5)
                if art.strokeWidth > 0 {
                    StudioColorWell(L("Цвет обводки"), color: $value.stroke)
                    slider(L("Непрозрачность обводки"), \.strokeAlpha, 0...1, step: 0.01, percent: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var imageControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "photo").foregroundStyle(.secondary)
                Text(art.imagePath.map { ($0 as NSString).lastPathComponent } ?? L("Нет фото"))
                    .lineLimit(1).truncationMode(.middle).help(art.imagePath ?? "")
                Spacer(minLength: 0)
                Button(L("Заменить…")) {
                    guard let next = StudioArt.chooseImage() else { return }
                    var copy = value
                    copy.imagePath = next.imagePath
                    copy.imageID = next.imageID
                    value = copy
                }.controlSize(.small).buttonStyle(.glass)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
            } else if let pixels {
                Text("\(Int(pixels.width)) × \(Int(pixels.height))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Picker(L("Размещение"), selection: $value.fit) {
                Text(L("Вписать")).tag(StudioArt.Fit.fit)
                Text(L("Заполнить")).tag(StudioArt.Fit.fill)
            }.labelsHidden().pickerStyle(.segmented)
            if let pixels {
                Button { value = art.matchingAspect(pixels) } label: {
                    Label(L("Пропорции оригинала"), systemImage: "aspectratio")
                }.font(.callout).buttonStyle(.plain).foregroundStyle(aqua)
            }
        }
        .task(id: art.imageID?.uuidString ?? art.imagePath) {
            pixels = nil
            problem = nil
            do {
                let size = try await art.imageInfo()
                if !Task.isCancelled { pixels = size }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var dimensions: some View {
        let line = value.kind == .line
        if value.kind == .circle {
            slider(L("Диаметр"), \.width, 1...2880)
        } else {
            slider(line ? L("Длина") : L("Ширина"), \.width, 1...2880)
            slider(line ? L("Толщина") : L("Высота"), \.height, 1...(line ? 240 : 1800))
            slider(L("Скругление"), \.radius, 0...art.maxRadius, step: 0.5)
        }
    }

    @ViewBuilder private var fill: some View {
        if !screen {
            Picker(L("Заливка"), selection: $value.gradient) {
                Text(L("Цвет")).tag(false)
                Text(L("Градиент")).tag(true)
            }.labelsHidden().pickerStyle(.segmented)
        }
        StudioColorWell(art.gradient ? L("Начало") : L("Заливка"), color: $value.color)
        slider(L("Непрозрачность"), \.alpha, 0...1, step: 0.01, percent: true)
        if art.gradient {
            StudioColorWell(L("Конец"), color: $value.second)
            slider(L("Непрозрачность"), \.secondAlpha, 0...1, step: 0.01, percent: true)
            slider(L("Направление, °"), \.angle, 0...360)
            HStack(spacing: 4) {
                ForEach(0..<8, id: \.self) { i in
                    let degrees = Double(i * 45)
                    Button { value.angle = degrees } label: {
                        Image(systemName: "arrow.right")
                            .rotationEffect(.degrees(degrees))
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 25)
                            .foregroundStyle(art.angle == degrees ? aqua : Color.primary)
                            .background(.white.opacity(0.06), in: .rect(cornerRadius: 6))
                    }.buttonStyle(.plain).help("\(i * 45)°").accessibilityLabel(L("Направление {0}°", i * 45))
                }
            }
            Button {
                var copy = value
                (copy.color, copy.second) = (value.second, value.color)
                (copy.alpha, copy.secondAlpha) = (value.secondAlpha, value.alpha)
                value = copy
            } label: {
                Label(L("Поменять цвета местами"), systemImage: "arrow.left.arrow.right")
            }.font(.callout).buttonStyle(.plain).foregroundStyle(aqua)
        }
    }

    private func slider(_ label: String, _ path: WritableKeyPath<StudioArt, Double>, _ bounds: ClosedRange<Double>,
                        step: Double = 1, percent: Bool = false) -> some View {
        let factor = percent ? 100.0 : 1.0
        let amount = Binding<Double>(get: { art[keyPath: path] * factor }, set: { number in
            guard number.isFinite else { return }
            var copy = value
            copy[keyPath: path] = min(bounds.upperBound, max(bounds.lowerBound, number / factor))
            value = copy.normalized
        })
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(label).font(.callout).lineLimit(1).minimumScaleFactor(0.86)
                Spacer(minLength: 0)
                TextField(label, value: amount, format: .number.grouping(.never).precision(.fractionLength(0...1)))
                    .labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
                    .controlSize(.small).frame(width: 54)
                if percent { Text("%").font(.caption).foregroundStyle(.secondary) }
            }
            Slider(value: amount, in: (bounds.lowerBound * factor)...(bounds.upperBound * factor), step: step * factor)
                .controlSize(.small).tint(aqua).accessibilityLabel(label)
        }
    }
}
