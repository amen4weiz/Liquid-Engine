import SwiftUI
import AppKit

extension StudioLayer {
    var title: String {
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        switch content {
        case .text(let value):
            if value.kind == .text, let first = value.text.split(separator: "\n").first { return String(first.prefix(60)) }
            return value.kind.title
        case .art(let art):
            if art.kind == .image, let path = art.imagePath { return URL(fileURLWithPath: path).lastPathComponent }
            return art.title
        case .particles(let field): return field.mode.title
        }
    }

    var symbol: String {
        switch content {
        case .text(let value): value.kind.symbol
        case .particles(let field): field.mode.symbol
        case .art(let value):
            switch value.kind {
            case .rectangle: "rectangle"
            case .circle: "circle"
            case .line: "line.diagonal"
            case .gradient: "rectangle.lefthalf.filled"
            case .image: "photo"
            }
        }
    }
    var color: StudioColor? {
        switch content {
        case .text(let text): text.color
        case .art(let art): art.kind == .image ? nil : art.color
        case .particles(let field): field.settings.tint
        }
    }
}

extension StudioText.Kind {
    var symbol: String {
        switch self {
        case .text: "textformat"
        case .digital: "deskclock"
        case .analog: "clock"
        case .date: "calendar"
        case .weekday: "calendar.day.timeline.left"
        case .countdown: "hourglass"
        }
    }

    func makeLayer() -> StudioLayer {
        var value = StudioText(kind: self)
        switch self {
        case .digital: value.showDate = true; value.fontSize = 116
        case .analog: value.fontSize = 72; value.seconds = true; value.captionColor = StudioColor(0xff7959)
        case .weekday: value.apply(.editorial); value.fontSize = 54
        case .date: value.fontSize = 44
        case .countdown: value.apply(.mono); value.fontSize = 62; value.seconds = true
        case .text: break
        }
        let y = switch self {
        case .digital, .analog: 0.26
        case .text: 0.5
        case .date, .weekday: 0.68
        case .countdown: 0.44
        }
        return StudioLayer(y: y, content: .text(value))
    }
}

struct StudioPreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    var style: WallpaperEffects
    static let key = "studioPresets_v1"
    static func load() -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    static func save(_ items: [Self]) {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// One document per editor. All inspectors write to the same history, including
// native colour pickers, text fields, pointer drags, duplication and reordering.
@Observable @MainActor
final class StudioDocument {
    private struct Snapshot {
        var value: WallpaperEffects
        var selection: UUID?
    }
    private var value: WallpaperEffects
    private let baseline: WallpaperEffects
    var selected: UUID?
    private var previous = [Snapshot]()
    private var following = [Snapshot]()
    @ObservationIgnored private var gesture: Snapshot?
    @ObservationIgnored private var lastEdit = 0.0
    @ObservationIgnored private var coalesce: String?
    var notice: String?
    var dirty: Bool { value != baseline }
    var undoable: Bool { !previous.isEmpty }
    var redoable: Bool { !following.isEmpty }
    var layers: [StudioLayer] { value.stack }
    var selection: StudioLayer? { layers.first { $0.id == selected } }
    var draft: WallpaperEffects {
        get { value }
        set { replace(newValue, selecting: selected, group: inferredGroup()) }
    }
    private var snapshot: Snapshot { Snapshot(value: value, selection: selected) }
    init(_ initial: WallpaperEffects) {
        let start = initial.forEditing()
        value = start
        baseline = start
        selected = start.stack.first?.id
    }
    private func inferredGroup() -> String? {
        switch NSApp.currentEvent?.type {
        case .leftMouseDragged: return "drag"
        case .keyDown:
            if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
                return "typing-\(ObjectIdentifier(text))"
            }
            return nil
        default: return nil
        }
    }
    private func replace(_ next: WallpaperEffects, selecting id: UUID?, group: String? = nil) {
        guard value != next else { return }
        let before = snapshot
        value = next
        selected = id.flatMap { key in next.stack.contains(where: { $0.id == key }) ? key : nil }
        if gesture == nil { remember(before, group: group) }
    }
    private func remember(_ item: Snapshot, group: String? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        let merge = group != nil && group == coalesce && now - lastEdit < 0.65
        if !merge {
            previous.append(item)
            if previous.count > 80 { previous.removeFirst() }
        }
        coalesce = group
        lastEdit = now
        following.removeAll()
    }
    func begin() {
        if gesture == nil { gesture = snapshot }
    }
    func end() {
        if let gesture, value != gesture.value { remember(gesture) }
        gesture = nil
    }
    func undo() {
        end()
        guard let entry = previous.popLast() else { return }
        following.append(snapshot)
        value = entry.value
        selected = entry.selection
        coalesce = nil
    }
    func redo() {
        end()
        guard let entry = following.popLast() else { return }
        previous.append(snapshot)
        value = entry.value
        selected = entry.selection
        coalesce = nil
    }
    func apply(_ style: WallpaperEffects) {
        var next = style.forEditing()
        next.framing = value.framing
        replace(next, selecting: next.stack.first?.id)
    }
    func reset() { replace(.init(), selecting: nil) }

    func insert(_ layer: StudioLayer, at index: Int = 0) {
        var copy = value
        let fields = layers.lazy.filter { !$0.canMove }.count
        if layers.count >= 48 || (!layer.canMove && fields >= 6) {
            notice = L("В одной композиции доступно до 48 слоёв, в том числе до 6 слоёв частиц.")
            return
        }
        copy.stack.insert(layer, at: min(max(index, 0), layers.count))
        replace(copy, selecting: layer.id)
    }
    func addWeather(_ mode: Ambience) {
        var configuration = WeatherSettings()
        if layers.contains(where: { !$0.canMove }) { configuration.seed = .random(in: 1...UInt32.max) }
        let particles = StudioParticles(mode: mode, settings: configuration)
        insert(StudioLayer(content: .particles(particles)))
    }
    func remove(_ layer: StudioLayer) {
        guard let index = layers.firstIndex(where: { $0.id == layer.id }), !layers[index].locked else { return }
        var copy = value
        copy.stack.remove(at: index)
        replace(copy, selecting: selected == layer.id ? copy.stack.dropFirst(index).first?.id ?? copy.stack.last?.id : selected)
    }
    func duplicate(_ layer: StudioLayer) {
        guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
        insert(layer.duplicated(), at: index)
    }
    func move(_ layer: StudioLayer, to index: Int) {
        guard layers.indices.contains(index),
              let previous = layers.firstIndex(where: { $0.id == layer.id }), !layers[previous].locked else { return }
        var copy = value
        let existing = copy.stack.remove(at: previous)
        copy.stack.insert(existing, at: index)
        replace(copy, selecting: layer.id)
    }
    func edit(_ id: UUID, _ action: (inout StudioLayer) -> Void) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        var copy = value
        action(&copy.stack[index])
        replace(copy, selecting: selected, group: inferredGroup())
    }
    func binding(_ layer: StudioLayer) -> Binding<StudioLayer> {
        Binding(get: { self.layers.first(where: { $0.id == layer.id }) ?? layer }, set: { update in
            self.edit(layer.id) { item in
                guard !item.locked, self.selected == layer.id else { return }
                item = update
            }
        })
    }
}

extension Ambience {
    var title: String {
        switch self {
        case .none: L("Без частиц")
        case .snow: L("Снег")
        case .rain: L("Дождь")
        case .fireflies: L("Светлячки")
        case .stars: L("Звёзды")
        }
    }
    var symbol: String {
        switch self {
        case .none: "circle.slash"
        case .snow: "snowflake"
        case .rain: "cloud.rain.fill"
        case .fireflies: "aqi.medium"
        case .stars: "sparkles"
        }
    }
}
