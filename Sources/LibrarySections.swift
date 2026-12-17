import SwiftUI

struct LibrarySections: View {
    @Bindable var model: LibraryModel
    @State private var choosingTags = false
    private var feed: SteamFavorites? { model.libraryFeed }
    private var loading: Bool { feed?.loading ?? model.importing }
    private var signedOut: Bool { model.librarySection == .subscriptions && !model.account.connected }

    private func count(_ section: LibrarySection) -> Int? {
        switch section {
        case .downloaded: return model.items.count
        case .subscriptions: return model.subscriptions.items.isEmpty ? nil : model.subscriptions.items.count
        case .favorites: return model.steam.items.isEmpty ? nil : model.steam.items.count
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            ViewThatFits(in: .horizontal) {
                sections(detailed: true)
                sections(detailed: false)
            }
            Spacer(minLength: 0)
            if !signedOut {
                HStack(spacing: 4) {
                    menu
                    InfoButton(L("Форматы обоев"), WallpaperKind.helpText)
                }
                if let feed { tags(feed) }
                if loading {
                    ProgressView().controlSize(.small).frame(width: 28, height: 28)
                } else {
                    Button { refresh() } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 18, height: 18)
                    }.buttonStyle(.glass).buttonBorderShape(.circle)
                        .keyboardShortcut("r")
                        .disabled(feed != nil && model.account.busy)
                        .help(feed == nil ? L("Обновить библиотеку") : L("Обновить список из Steam"))
                        .accessibilityLabel(L("Обновить раздел «") + L(model.librarySection.rawValue) + L("»"))
                }
            }
        }
        .onChange(of: model.librarySection) { _,_ in choosingTags = false }
    }

    private func sections(detailed: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(LibrarySection.allCases, id: \.self) { section in
                let selected = section == model.librarySection
                Button { model.librarySection = section } label: {
                    HStack(spacing: 6) {
                        if detailed { Image(systemName: section.symbol).font(.system(size: 13)) }
                        Text(L(section.rawValue)).font(.system(size: 13, weight: .semibold))
                        if detailed, let total = count(section) {
                            Text(String(total)).font(.caption.weight(.medium)).monospacedDigit()
                                .foregroundStyle(selected ? aqua.opacity(0.82) : Color.secondary)
                        }
                    }
                    .foregroundStyle(selected ? aqua : Color.white.opacity(0.8))
                    .padding(.horizontal, detailed ? 13 : 10).frame(height: 32)
                    .background(selected ? aqua.opacity(0.14) : Color.clear, in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L(section.rawValue))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3).background(.white.opacity(0.055), in: .capsule)
        .overlay { Capsule().strokeBorder(.white.opacity(0.045)) }
        .fixedSize()
    }

    private var menu: some View {
        let kind: WallpaperKind? = if let feed { feed.kind } else { model.libraryKind }
        let available = Set(feed?.items.map(\.kind) ?? model.items.map(\.kind))
        let formats: [WallpaperKind] = [.video, .image, .scene, .web, .application, .unknown]
        let choices = formats.filter { available.contains($0) || kind == $0 }
        return Menu {
            Button { select(nil) } label: {
                if kind == nil { Label(L("Все обои"), systemImage: "checkmark") }
                else { Text(L("Все обои")) }
            }
            if !choices.isEmpty { Divider() }
            ForEach(choices, id: \.self) { entry in
                Button { select(entry) } label: {
                    Label(entry.name, systemImage: kind == entry ? "checkmark" : entry.symbol)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(kind?.name ?? L("Все обои")).font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }.foregroundStyle(kind != nil ? aqua : .white.opacity(0.78))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("Формат обоев"))
    }

    private func select(_ kind: WallpaperKind?) {
        guard let feed else { model.libraryKind = kind; return }
        feed.kind = kind
        if let kind {
            feed.filters.tags.subtract(model.catalog.assetTags)
            if kind != .web { feed.filters.tags.remove("Preset") }
        }
    }

    private func tags(_ source: SteamFavorites) -> some View {
        let selected = source.filters.tags
        return Button { choosingTags = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                if !selected.isEmpty { Text(String(selected.count)).monospacedDigit() }
            }.foregroundStyle(selected.isEmpty ? Color.primary : aqua).frame(minWidth: 18, minHeight: 18)
        }.buttonStyle(.glass)
            .help(L("Фильтры Steam")).accessibilityLabel(L("Фильтры Steam"))
            .popover(isPresented: $choosingTags, arrowEdge: .bottom) {
                WorkshopTagPicker(catalog: model.catalog, selected: selected) { tags in
                    if !tags.isDisjoint(with: model.catalog.assetTags) ||
                        (tags.contains("Preset") && source.kind != .web) { source.kind = nil }
                    source.filters.tags = tags
                }
            }
    }

    private func refresh() {
        if feed == nil { model.reload() }
        else { model.loadList(subscribed: model.librarySection == .subscriptions) }
    }
}
