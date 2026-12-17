import SwiftUI

/// A short explanation anchored to the control it describes. Remains usable
/// by keyboard and VoiceOver, unlike a hover-only tooltip.
struct InfoButton: View {
    private let title: String
    private let details: String
    @State private var open = false

    init(_ title: String, _ details: String) {
        self.title = title
        self.details = details
    }

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(open ? Color.primary : Color.secondary)
                .frame(width: 21, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(L("Подробнее. ") + title)
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { open = false } label: { Image(systemName: "xmark.circle.fill").font(.body) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel(L("Закрыть подсказку"))
                }
                Text(details).font(.callout).lineSpacing(3)
                    .foregroundStyle(.primary.opacity(0.82))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(.primary).multilineTextAlignment(.leading).lineLimit(nil)
                .padding(16).frame(width: 294)
        }
    }
}
