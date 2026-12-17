import SwiftUI

struct WorkshopFiltersView: View {
    @Binding var kind: WallpaperKind?
    @Binding var filters: WorkshopFilters
    let catalog: [WorkshopCategory]
    let onApply: () -> Void
    @State private var editing = false

    private var categories: [WorkshopCategory] { catalog.isEmpty ? Workshop.defaultCatalog : catalog }

    private func selectType(_ choice: WallpaperKind?) {
        guard choice != kind else { return }
        // Choosing a wallpaper type explicitly leaves an asset-only search.
        if let choice {
            filters.tags.subtract(categories.assetTags)
            if choice != .web { filters.tags.remove("Preset") }
        }
        kind = choice
        onApply()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    typeButton(L("Все"), nil)
                    typeButton(L("Видео"), .video)
                    typeButton(L("Сцены"), .scene)
                    typeButton(L("Веб-обои"), .web)
                    typeButton("Windows", .application)
                }.padding(3).background(.white.opacity(0.065), in: .capsule)
                .accessibilityElement(children: .contain).accessibilityLabel(L("Формат обоев"))
                InfoButton(L("Форматы обоев"), WallpaperKind.helpText)
                Spacer(minLength: 0)
                Picker(L("Сортировка"), selection: Binding(get: { filters.sort }, set: { choice in
                    guard filters.sort != choice else { return }
                    filters.sort = choice
                    onApply()
                })) {
                    ForEach(WorkshopSort.allCases, id: \.self) { sort in
                        Text(sort.title).tag(sort)
                    }
                }.labelsHidden().pickerStyle(.menu).fixedSize()
                    .help(L("Сортировка · ") + filters.sort.title)
                Button { editing = true } label: {
                    HStack(spacing: 5) {
                        Label(L("Фильтры"), systemImage: "slider.horizontal.3").foregroundStyle(.white)
                        if !filters.tags.isEmpty {
                            Text(String(filters.tags.count)).font(.caption.bold()).monospacedDigit()
                                .foregroundStyle(canvas).frame(minWidth: 17, minHeight: 17)
                                .background(aqua, in: .capsule)
                        }
                    }
                }.buttonStyle(.glass).fixedSize()
                    .popover(isPresented: $editing, arrowEdge: .bottom) {
                        WorkshopTagPicker(catalog: categories, selected: filters.tags) { tags in
                            guard filters.tags != tags else { return }
                            if !tags.isDisjoint(with: categories.assetTags) ||
                                (tags.contains("Preset") && kind != .web) {
                                kind = nil
                            }
                            filters.tags = tags
                            onApply()
                        }
                    }
            }
            if !filters.tags.isEmpty || filters.sort == .trend {
                activeFilters
            }
        }
    }

    private func typeButton(_ title: String, _ option: WallpaperKind?) -> some View {
        let active = kind == option
        return Button { selectType(option) } label: {
            Text(title).font(.system(size: 13, weight: .medium)).fixedSize()
                .foregroundStyle(active ? aqua : Color.primary)
                .padding(.horizontal, 8).frame(height: 26)
                .background(active ? aqua.opacity(0.14) : Color.clear, in: .capsule)
                .contentShape(.rect)
        }.buttonStyle(.plain).help(option?.details ?? L("Все обои")).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var activeFilters: some View {
        let titles = Dictionary(categories.flatMap(\.tags).map { ($0.id, $0.title) },
                                uniquingKeysWith: { first, _ in first })
        return HStack(spacing: 10) {
            if filters.sort == .trend {
                Picker(L("Период"), selection: Binding(get: { filters.days }, set: { value in
                    guard filters.days != value else { return }
                    filters.days = value
                    onApply()
                })) {
                    ForEach([1, 7, 30, 90, 180, 365, 0], id: \.self) { days in
                        Text(Self.period(days)).tag(days)
                    }
                }.pickerStyle(.menu).controlSize(.small).fixedSize()
            }
            if !filters.tags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(filters.tags.sorted(), id: \.self) { tag in
                            let title = titles[tag] ?? tag
                            Button {
                                filters.tags.remove(tag)
                                onApply()
                            } label: {
                                HStack(spacing: 6) {
                                    Text(title).lineLimit(1)
                                    Image(systemName: "xmark").font(.caption2.bold())
                                }.font(.callout.weight(.medium)).foregroundStyle(aqua)
                                    .padding(.horizontal, 10).frame(height: 25)
                                    .background(aqua.opacity(0.13), in: .capsule)
                            }.buttonStyle(.plain).help(L("Убрать фильтр «") + title + L("»"))
                                .accessibilityLabel(L("Убрать фильтр «") + title + L("»"))
                        }
                    }
                }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
                Button(L("Сбросить")) {
                    filters.tags.removeAll()
                    onApply()
                }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                    .help(L("Убрать все теги")).fixedSize()
            }
        }
    }

    private static func period(_ days: Int) -> String {
        switch days {
        case 0: L("Всё время")
        case 1: L("Сутки")
        default: L("{0} дней", days)
        }
    }
}

extension Array where Element == WorkshopCategory {
    var assetTags: Set<String> {
        Set(filter(\.isAssetGroup).flatMap(\.tags).map(\.id)).union(["Asset"])
    }
}

private extension WorkshopCategory {
    var isAssetGroup: Bool { ["Asset Type", "Asset Genre", "Script Type"].contains(id) }

    var icon: String {
        switch id {
        case "Genre": "theatermasks"
        case "Resolution": "rectangle.inset.filled"
        case "Miscellaneous": "slider.horizontal.3"
        case "Age Rating": "person.2"
        case "Category": "square.grid.2x2"
        case "Asset Type": "cube"
        case "Asset Genre": "square.3.layers.3d"
        case "Script Type": "chevron.left.forwardslash.chevron.right"
        default: "tag"
        }
    }
}

// Use a local draft. Closing the popover discards all uncommitted changes,
// including Reset. Several tag changes produce exactly one Steam request.
struct WorkshopTagPicker: View {
    let catalog: [WorkshopCategory]
    let apply: (Set<String>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var category: String
    @State private var query = ""

    init(catalog: [WorkshopCategory], selected: Set<String>, apply: @escaping (Set<String>) -> Void) {
        self.catalog = catalog
        self.apply = apply
        _selected = State(initialValue: selected)
        let active = catalog.first { group in group.tags.contains { selected.contains($0.id) } }
        _category = State(initialValue: active?.id ?? catalog.first(where: { $0.id == "Genre" })?.id ?? catalog.first?.id ?? "")
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var groups: [WorkshopCategory] {
        guard !term.isEmpty else { return catalog }
        return catalog.filter { !matches($0).isEmpty }
    }

    private func matches(_ group: WorkshopCategory) -> [WorkshopTag] {
        guard !term.isEmpty, !group.title.localizedCaseInsensitiveContains(term) else { return group.tags }
        return group.tags.filter { $0.title.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term) }
    }

    private func choose(_ tag: WorkshopTag, in group: WorkshopCategory) {
        if selected.remove(tag.id) != nil { return }
        if !group.multiple { selected.subtract(group.tags.map(\.id)) }
        if group.isAssetGroup {
            selected.subtract(["Wallpaper", "Preset"])
        } else if group.id == "Category", tag.id != "Asset" {
            selected.subtract(catalog.assetTags)
        }
        selected.insert(tag.id)
    }

    var body: some View {
        let visible = groups
        let current = visible.first(where: { $0.id == category }) ?? visible.first
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Text(L("Фильтры")).font(.title2.bold())
                Spacer()
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Поиск по тегам"), text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("Очистить поиск"))
                    }
                }.padding(.horizontal, 11).frame(width: 213, height: 30)
                    .background(.white.opacity(0.07), in: .capsule)
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.glass).buttonBorderShape(.circle).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L("Закрыть без изменений"))
            }
            if let current {
                HStack(alignment: .top, spacing: 14) {
                    ScrollView {
                        VStack(spacing: 3) {
                            ForEach(visible) { group in
                                categoryButton(group, active: current.id == group.id)
                            }
                        }
                    }.frame(width: 194)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 5) {
                            Text(current.title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            InfoButton(L("Выбор тегов"), current.multiple ? L("Обои должны иметь все выбранные теги.") : L("В этой категории можно выбрать один тег."))
                        }
                        ScrollView {
                            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], alignment: .leading, spacing: 7) {
                                ForEach(matches(current)) { tag in
                                    tagButton(tag, in: current)
                                }
                            }.padding(.trailing, 5)
                        }.id(current.id + term)
                    }.frame(maxWidth: .infinity, alignment: .topLeading)
                }.frame(height: 290)
            } else {
                ContentUnavailableView(L("Теги не найдены"), systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity).frame(height: 290)
            }
            Divider()
            HStack {
                Button(L("Сбросить")) { selected.removeAll() }
                    .buttonStyle(.plain).foregroundStyle(aqua).disabled(selected.isEmpty)
                Spacer()
                if !selected.isEmpty { Text(L("Выбрано {0}", selected.count)).font(.callout).foregroundStyle(.secondary) }
                Button(L("Применить")) {
                    dismiss()
                    apply(selected)
                }.buttonStyle(.glassProminent).tint(aqua).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }.padding(19).frame(width: 606).tint(aqua)
    }

    private func categoryButton(_ group: WorkshopCategory, active: Bool) -> some View {
        let count = group.tags.filter { selected.contains($0.id) }.count
        return Button { category = group.id } label: {
            HStack(spacing: 8) {
                Image(systemName: group.icon).frame(width: 17)
                Text(group.title).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if count > 0 { Text(String(count)).font(.caption.bold()).foregroundStyle(aqua) }
            }.font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? aqua : Color.primary)
                .padding(.horizontal, 10).frame(height: 33)
                .background(active ? aqua.opacity(0.13) : Color.clear, in: .rect(cornerRadius: 10))
                .contentShape(.rect)
        }.buttonStyle(.plain).help(group.title).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func tagButton(_ tag: WorkshopTag, in group: WorkshopCategory) -> some View {
        let checked = selected.contains(tag.id)
        return Button { choose(tag, in: group) } label: {
            HStack(spacing: 7) {
                Image(systemName: checked ? (group.multiple ? "checkmark.square.fill" : "checkmark.circle.fill") :
                        (group.multiple ? "square" : "circle"))
                    .foregroundStyle(checked ? aqua : Color.secondary)
                Text(group.id == "Resolution" ? tag.title.replacingOccurrences(of: " · ", with: "\n") : tag.title)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }.foregroundStyle(checked ? aqua : Color.primary)
                .padding(.horizontal, 9).padding(.vertical, 7).frame(minHeight: 32)
                .background(checked ? aqua.opacity(0.12) : .white.opacity(0.048), in: .rect(cornerRadius: 9))
                .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : []).help(tag.title)
    }
}
