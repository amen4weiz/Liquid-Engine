import SwiftUI

extension AdvancedGraphics {
    static let smooth = Self(videoFPS: 0, animationFPS: 60, pointerHz: 60)
    var profileName: String {
        switch self {
        case Self(): L("По умолчанию")
        case .economical: L("Экономия")
        case .balanced: L("Баланс")
        case .smooth: L("Плавность")
        default: L("Вручную")
        }
    }
}

/// Edit a draft. Moving a slider must never restart the video or rebuild
/// the scene for every intermediate value.
struct AdvancedGraphicsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AdvancedGraphics
    let baseRate: Int
    let save: (AdvancedGraphics) -> Void

    init(settings: AdvancedGraphics, baseRate: Int, save: @escaping (AdvancedGraphics) -> Void) {
        _draft = State(initialValue: settings)
        self.baseRate = baseRate
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L("Дополнительные настройки графики")).font(.title3.bold())
                Spacer()
            }
            VStack(spacing: 0) {
                row(L("Профиль"), L("Профиль задаёт начальные значения. Любой параметр можно изменить отдельно.")) {
                    selector(L("Профиль"), current: draft, values: [.economical, .balanced, .smooth, .init()],
                             title: { $0.profileName }) { draft = $0 }
                }
                Divider()
                row(L("Видео"), L("Исходная частота сохраняет прямое воспроизведение. Ограничение ниже частоты ролика требует обработки кадров и не всегда экономит заряд.")) {
                    ratePicker(L("Видео"), value: $draft.videoFPS, zero: L("Исходная"))
                }
                row(L("Анимация и эффекты"), L("Целевая частота для поддерживаемых сцен и эффектов. Часы следуют системному времени. Веб-страницы управляют анимацией самостоятельно.")) {
                    ratePicker(L("Анимация и эффекты"), value: $draft.animationFPS, zero: L("Авто"))
                }
                row(L("Лимит от батареи"), L("Дополнительный предел для видео, эффектов и реакции на курсор. Действует, когда воспроизведение от батареи разрешено. Автопауза имеет приоритет.")) {
                    ratePicker(L("Лимит от батареи"), value: $draft.batteryFPS, zero: L("Без лимита"), inherit: false)
                }
                row(L("Реакция на курсор"), L("Частота обновления параллакса и других эффектов курсора на рабочем столе. При отключении приложение перестаёт отслеживать движение мыши для обоев.")) {
                    ratePicker(L("Реакция на курсор"), value: $draft.pointerHz, zero: L("Выкл."), inherit: false, unit: L("Гц"))
                }
                Divider()
                row(L("Разрешение фото"), L("Максимальная длина большей стороны при загрузке фона в память. Меньший размер экономит память, но при увеличении может снизить чёткость. Исходный файл сохраняется.")) {
                    selector(L("Разрешение фото"), current: draft.photoSize, values: AdvancedGraphics.photoSizes,
                             title: { String($0) + L(" пикс.") }) { draft.photoSize = $0 }
                }
                row(L("Количество частиц"), L("Доля от плотности, заданной в редакторе и сценах. Ноль отключает снег, дождь и другие частицы, сохраняя настройки обоев.")) {
                    HStack(spacing: 10) {
                        Slider(value: Binding(get: { Double(draft.particlePercent) },
                                              set: { draft.particlePercent = Int($0.rounded()) }),
                               in: 0...100, step: 5)
                            .accessibilityLabel(L("Количество частиц"))
                            .accessibilityValue(String(draft.particlePercent) + "%")
                        Text(String(draft.particlePercent) + "%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                row(L("Вода и искажения"), L("В экономичном режиме волны и рябь в поддерживаемых сценах используют меньше слоёв. Настройка не меняет готовые видео и веб-обои.")) {
                    selector(L("Вода и искажения"), current: draft.waterQuality, values: [0, 1, 2],
                             title: { [L("Выкл."), L("Экономичный режим"), L("Полное качество")][$0] }) { draft.waterQuality = $0 }
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 6)
            .background(.white.opacity(0.055), in: .rect(cornerRadius: 16))
            HStack(spacing: 10) {
                Button(L("Сбросить")) { draft = .init() }.disabled(draft == .init())
                    .help(L("Вернуть дополнительные параметры по умолчанию"))
                Spacer()
                Button(L("Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Применить")) { save(draft); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).tint(aqua)
            }.buttonStyle(.glass).controlSize(.large)
        }
        .padding(22).frame(width: 506)
        .preferredColorScheme(.dark)
    }

    private func row<Content: View>(_ title: String, _ details: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 5) {
            Text(title)
            InfoButton(title, details)
            Spacer(minLength: 0)
            control().frame(width: 191)
        }.frame(minHeight: 40)
    }

    private func selector<T: Hashable>(_ label: String, current: T, values: [T],
                                        title: @escaping (T) -> String, choose: @escaping (T) -> Void) -> some View {
        Menu {
            ForEach(values, id: \.self) { value in
                Button { choose(value) } label: {
                    if value == current { Label(title(value), systemImage: "checkmark") }
                    else { Text(title(value)) }
                }
            }
        } label: {
            Label(title(current), systemImage: "chevron.up.chevron.down")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .padding(.horizontal, 9)
        .background(.white.opacity(0.085), in: .rect(cornerRadius: 7))
        .contentShape(.rect)
        .accessibilityLabel(label).accessibilityValue(title(current))
    }

    private func ratePicker(_ title: String, value: Binding<Int>, zero: String,
                            inherit: Bool = true, unit: String = "FPS") -> some View {
        let n = value.wrappedValue
        var rates = GraphicsSettings.rates
        if n > 0 && !rates.contains(n) { rates.append(n); rates.sort() }
        if inherit { rates.insert(-1, at: 0) }
        let base = baseRate == 0 ? L("Авто") : String(baseRate) + " FPS"
        return HStack(spacing: 6) {
            selector(title, current: n, values: rates, title: { rate in
                if rate < 0 { return L("Общая · ") + base }
                return rate == 0 ? zero : String(rate) + " " + unit
            }) { value.wrappedValue = $0 }
            Stepper(title, value: Binding(get: { max(5, value.wrappedValue) }, set: { value.wrappedValue = $0 }), in: 5...120)
                .labelsHidden().disabled(n <= 0)
                .help(L("Выберите частоту в меню, затем настройте её с шагом в единицу"))
        }
    }
}
