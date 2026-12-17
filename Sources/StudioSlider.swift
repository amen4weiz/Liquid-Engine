import SwiftUI

enum StudioUnits {
    case percent, degrees, rate, points, seconds
    var multiplier: Double { self == .percent ? 100 : 1 }
    var suffix: String {
        switch self { case .percent: "%"; case .degrees: "°"; case .rate: "×"; case .points: ""; case .seconds: L(" с") }
    }
    func formatted(_ n: Double) -> String {
        let places = self == .percent || self == .points ? 0 : (self == .rate ? 2 : 1)
        return (n * multiplier).formatted(.number.precision(.fractionLength(places)).grouping(.never))
    }
}

private struct NumberControl: View {
    var label: String
    @Binding var value: Double
    var bounds: ClosedRange<Double>
    var step: Double
    var units: StudioUnits
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool
    private var parsed: Double? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
        guard let number = Double(input), number.isFinite else { return nil }
        let n = number / units.multiplier
        return bounds.contains(n) ? n : nil
    }
    private func save() {
        if let parsed { value = parsed; editing = false }
    }
    var body: some View {
        Button {
            text = units.formatted(value)
            editing = true
        } label: {
            Text(units.formatted(value) + units.suffix)
                .monospacedDigit().foregroundStyle(aqua).font(.callout)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.white.opacity(0.055), in: .rect(cornerRadius: 6))
        }.buttonStyle(.plain).accessibilityLabel(L("Точное значение. ") + label)
            .accessibilityValue(units.formatted(value) + units.suffix)
            .help(L("Ввести точное значение"))
            .popover(isPresented: $editing, arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(label).fontWeight(.semibold)
                    HStack(spacing: 6) {
                        TextField(label, text: $text).labelsHidden().monospacedDigit()
                            .textFieldStyle(.roundedBorder).focused($focused)
                            .onSubmit { save() }
                        Text(units.suffix).foregroundStyle(.secondary)
                        Stepper(label, value: Binding(get: { parsed ?? value }, set: {
                            text = units.formatted($0)
                        }), in: bounds, step: step).labelsHidden()
                    }
                    Text(units.formatted(bounds.lowerBound) + " … " + units.formatted(bounds.upperBound) + units.suffix)
                        .font(.caption).foregroundStyle(parsed == nil ? Color.orange : Color.secondary)
                    HStack {
                        Button(L("Отмена")) { editing = false }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button(L("Готово")) { save() }.disabled(parsed == nil).keyboardShortcut(.defaultAction)
                    }
                }.padding(14).frame(width: 212)
                    .onAppear { focused = true }
            }
    }
}
@MainActor func slider(_ label: String, value: Binding<Double>, bounds: ClosedRange<Double>, step: Double = 0.01,
                    units: StudioUnits = .percent, info: String? = nil) -> some View {
    let bounded = Binding<Double>(get: { value.wrappedValue }, set: { v in
        value.wrappedValue = min(bounds.upperBound, max(bounds.lowerBound, (v / step).rounded() * step))

    })
    return VStack(spacing: 7) {
        HStack {
            Text(label).fontWeight(.medium)
            if let info { InfoButton(label, info) }
            Spacer()
            NumberControl(label: label, value: bounded, bounds: bounds, step: step, units: units)
        }
        Slider(value: bounded, in: bounds) { Text(label) }.labelsHidden().controlSize(.regular).tint(aqua)
    }
}
