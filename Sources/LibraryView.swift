import SwiftUI

let aqua = Color(red: 0.39, green: 0.88, blue: 0.85)
let canvas = Color(red: 0.061, green: 0.071, blue: 0.098)

struct LibraryView: View {
    // Reserve the title bar once for both columns. The glass belongs only to navigation.
    private let titleBarHeight: CGFloat = 44
    private let headingHeight: CGFloat = 40
    private let sectionSpacing: CGFloat = 13
    private let sectionHeight: CGFloat = 38
    private let contentGap: CGFloat = 14

    @Bindable var model: LibraryModel
    @State private var hovering = false
    @State private var preview: Wallpaper?
    @State private var webSettings: Wallpaper?
    @State private var pendingRemoval: LibraryRemoval?
    var body: some View {
        @Bindable var steamAccount = model.account
        Group {
            if let item = model.editing {
                EffectsView(model: model, item: item).id(item.id)
            } else {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: contentGap) {
                        // The brand occupies the same two rows as the title and
                        // library switcher. Both glass and artwork begin below.
                        HStack(spacing: 6) {
                            Image(nsImage: model.icons.image ?? NSApp.applicationIconImage)
                                .resizable().frame(width: 42, height: 42)
                            Text("Liquid Engine").font(.system(size: 17, weight: .semibold))
                                .kerning(-0.4).lineLimit(1)
                        }
                        .frame(height: headingHeight + sectionSpacing + sectionHeight)
                        .frame(maxWidth: .infinity, alignment: .center)

                        GeometryReader { proxy in
                            sidebar(compact: proxy.size.height < (model.download.isEmpty ? 505 : 580))
                        }
                    }
                    .frame(width: 184)
                    .padding([.leading, .bottom], 12)
                    VStack(spacing: 0) {
                        if model.tab != .pinterest {
                            header.padding(.horizontal, 28).padding(.bottom, model.tab == .library ? sectionSpacing : 18)
                        }
                        switch model.tab {
                        case .playlist: PlaylistView(model: model)
                        case .settings: OptionsView(model: model)
                        case .workshop: WorkshopView(model: model, favorites: false)
                        case .pinterest: PinterestView(model: model)
                        case .library:
                            LibrarySections(model: model).frame(height: sectionHeight).padding(.horizontal, 28).padding(.bottom, contentGap)
                            switch model.librarySection {
                            case .downloaded: library
                            case .subscriptions, .favorites:
                                WorkshopView(model: model, favorites: true, subscribed: model.librarySection == .subscriptions)
                                    .id(model.librarySection)
                            }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .padding(.top, titleBarHeight)
            }
        }
        .disabled(model.workshopDetail != nil)
        .allowsHitTesting(model.workshopDetail == nil)
        .accessibilityHidden(model.workshopDetail != nil)
        .overlay {
            if let item = model.workshopDetail {
                WorkshopDetailView(model: model, item: item)
            }
        }
        .background {
            ZStack {
                canvas
                RadialGradient(colors: [.blue.opacity(0.12), .clear], center: .topLeading, startRadius: 0, endRadius: 800)
            }.ignoresSafeArea()
        }
        .environment(\.locale, AppLanguage.locale)
        .onChange(of: model.account.busy ? nil : model.account.connected) { _, ready in
            guard ready != nil else { return }
            model.accountChanged()
            if model.tab == .library && model.libraryFeed != nil && model.editing == nil {
                model.loadList(subscribed: model.librarySection == .subscriptions, force: false)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $steamAccount.presenting, onDismiss: model.afterLogin) {
            SteamAccountView(account: model.account)
        }
        .sheet(item: $webSettings) { item in
            WebSettingsView(item: item) {
                if model.current?.id == item.id { model.apply(item, restoring: true) }
            }
        }
        .sheet(item: $preview) { item in VideoPreview(item: item) }
        .alert(pendingRemoval?.question ?? "", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { removal in
            Button(removal.action, role: .destructive) { Task { await model.remove(removal) } }
            Button(L("Отмена"), role: .cancel) {}
        } message: { removal in
            Text(removal.message(current: model.current, items: model.items))
        }
        .alert("Liquid Engine", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button(L("Закрыть")) { model.error = nil }
        } message: { Text(model.error ?? "") }
        .dropDestination(for: URL.self) { urls, _ in model.add(urls); return true } isTargeted: { hovering = $0 }
        .overlay {
            if hovering { RoundedRectangle(cornerRadius: 28).strokeBorder(aqua, lineWidth: 3).allowsHitTesting(false) }
        }
    }

    private func sidebar(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach([Tab.library, .workshop, .pinterest, .playlist], id: \.self) { sideButton($0, compact: compact) }
            Spacer(minLength: 4)
            DownloadStatus(model: model)
            if let current = model.current {
                VStack(alignment: .leading, spacing: 9) {
                    if !compact { Poster(current, style: model.presets[current.id]).frame(height: 63).clipShape(.rect(cornerRadius: 11)) }
                    Text(current.title).fontWeight(.semibold).lineLimit(1)
                    Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(model.status)
                    HStack {
                        if model.animates || model.pinRotation.enabled {
                            Button {
                                if model.power.reason != nil && !model.manualPause && !model.power.canPlayOnce { model.tab = .settings }
                                else { model.togglePause() }
                            } label: {
                                Image(systemName: model.playbackSymbol)
                            }.help(model.playbackHelp)
                        }
                        Button { model.stop() } label: { Image(systemName: "stop.fill") }
                            .help(L("Вернуть системные обои"))
                    }.buttonStyle(.glass)
                }.padding(.horizontal, 11).padding(.bottom, 15)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label(model.power.onBattery ? L("От батареи") : L("От сети"), systemImage: model.power.onBattery ? "leaf.fill" : "powerplug.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(aqua)
                    if let reason = model.power.reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                }.padding(.leading, 13).padding(.bottom, 17)
            }
            if !model.account.connected {
                Button(L("Войти в Steam")) { model.account.presenting = true }
                    .buttonStyle(.glass).controlSize(.regular).disabled(model.account.busy)
                    .frame(maxWidth: .infinity).padding(.bottom, 6)
            }
            Divider().padding(.horizontal, 9).padding(.bottom, 4)
            sideButton(.settings, compact: compact)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 11 : 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    private func sideButton(_ tab: Tab, compact: Bool) -> some View {
        let active = model.tab == tab
        return Button {
            model.tab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.symbol).frame(width: 20).font(.system(size: 15, weight: .medium))
                Text(L(tab.rawValue)).font(.system(size: 14, weight: active ? .semibold : .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }.foregroundStyle(active ? aqua : Color.white.opacity(0.84))
            .padding(.horizontal, 12).frame(height: compact ? 34 : 38)
            .background(active ? aqua.opacity(0.13) : Color.clear, in: .capsule)
            .contentShape(.rect)
        }.buttonStyle(.plain)
    }

    private var header: some View {
        HStack(spacing: 11) {
            HStack(spacing: 7) {
                Text(L(model.tab.rawValue)).font(.system(size: 27, weight: .bold)).kerning(-0.65)
                if model.tab == .library {
                    InfoButton(L(model.librarySection.rawValue), sectionHelp)
                } else if model.tab == .workshop {
                    InfoButton(L("Установка из Мастерской"), L("Стрелка скачивает обои и сразу ставит их на рабочий стол. Если выбрано несколько работ, установится последняя выбранная. Для загрузки нужен Steam с Wallpaper Engine."))
                }
            }.fixedSize()
            Spacer(minLength: 4)
            if model.tab == .workshop {
                SearchField(text: $model.workshopQuery, prompt: L("Название, ссылка Steam или ID"), action: { model.fetch() })
                    .frame(maxWidth: 305)
                Button(L("Найти")) { model.fetch() }.buttonStyle(.glassProminent).tint(aqua).controlSize(.large)
            } else if model.tab == .library {
                if let feed = model.libraryFeed {
                    @Bindable var source = feed
                    SearchField(text: $source.query, prompt: model.librarySection.placeholder) {}
                        .frame(maxWidth: 265).id(model.librarySection)
                } else {
                    SearchField(text: $model.libraryQuery, prompt: model.librarySection.placeholder) {}.frame(maxWidth: 230)
                    Button { model.chooseFiles() } label: { Label(L("Добавить"), systemImage: "plus") }
                        .buttonStyle(.glass).controlSize(.large).keyboardShortcut("o")
                }
            }
        }.frame(height: headingHeight)
    }

    private var sectionHelp: String {
        switch model.librarySection {
        case .downloaded:
            return L("Новые загрузки показаны первыми. Нажмите на обложку для установки. В меню «…» доступны предпросмотр, редактор и удаление.")
        case .subscriptions, .favorites:
            let source = model.librarySection == .subscriptions ?
                L("Здесь собраны подписки на обои Wallpaper Engine из Steam.") :
                L("Здесь собраны работы Wallpaper Engine, отмеченные звёздочкой в Steam.")
            var note = source + L(" Нажмите на обложку, чтобы поставить обои. Если файлов ещё нет на Mac, они скачаются автоматически.")
            if let feed = model.libraryFeed {
                if let profile = feed.profile { note += L(" Открытый профиль Steam — ") + profile.name + "." }
                if feed.unavailable > 0 { note += L(" Недоступных работ в Steam — ") + String(feed.unavailable) + "." }
            }
            return note
        }
    }

    private var library: some View {
        let entries = model.filtered
        let selected = entries.first { $0.id == model.selectedID } ?? entries.first
        return ScrollView {
            if let selected {
                VStack(alignment: .leading, spacing: 18) {
                    hero(selected)
                    LazyVGrid(columns: [.init(.adaptive(minimum: 181, maximum: 270), spacing: 16)], spacing: 17) {
                        ForEach(entries) { entry in
                            localCard(entry)
                        }
                    }.padding(.horizontal, 2)
                }.padding(.horizontal, 28).padding(.bottom, 28)
            } else if model.importing {
                ProgressView().padding(.top, 100)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
                    Text(L("Ничего не найдено")).font(.title3)
                    Button(L("Сбросить фильтры")) { model.libraryQuery = ""; model.libraryKind = nil }
                        .buttonStyle(.glass)
                }.padding(.top, 82).frame(maxWidth: .infinity)
            }
        }.scrollIndicators(.automatic)
            .id(model.libraryQuery + "|" + (model.libraryKind?.rawValue ?? ""))
    }

    private func localCard(_ entry: Wallpaper) -> some View {
        let active = entry.id == model.current?.id
        return VStack(alignment: .leading, spacing: 7) {
            Button {
                model.selectedID = entry.id
                model.apply(entry)
            } label: {
                Poster(entry, style: model.presets[entry.id]).aspectRatio(1.7, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 14))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: entry.issue != nil ? "exclamationmark.triangle.fill" :
                              active ? "checkmark" : entry.kind.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(active ? Color.black : Color.white)
                            .frame(width: 24, height: 24)
                            .background(active ? aqua : Color.black.opacity(0.55), in: .circle).padding(8)
                    }
                    .overlay { RoundedRectangle(cornerRadius: 16).inset(by: -2).stroke(active ? aqua : .clear, lineWidth: 2) }
                    .contentShape(.rect(cornerRadius: 14))
            }.buttonStyle(.plain)
                .help(entry.issue ?? (active ? L("Установлено") : L("Установить «") + entry.title + L("»")))
                .accessibilityLabel(entry.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            HStack(spacing: 6) {
                Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .help(entry.title).onTapGesture { model.selectedID = entry.id }
                Spacer(minLength: 2)
                Menu { cardMenu(entry) } label: {
                    Image(systemName: "ellipsis").frame(width: 21, height: 18).contentShape(.rect)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("Действия с обоями «") + entry.title + L("»"))
            }.padding(.horizontal, 2)
        }.contextMenu { cardMenu(entry) }
    }

    @ViewBuilder private func cardMenu(_ entry: Wallpaper) -> some View {
        if model.current?.id == entry.id {
            Label(L("Установлено"), systemImage: "checkmark")
        } else {
            Button(L("Установить")) { model.selectedID = entry.id; model.apply(entry) }.disabled(entry.issue != nil)
        }
        if entry.kind == .video && entry.issue == nil { Button(L("Предпросмотр")) { preview = entry } }
        if entry.kind == .web || entry.kind == .scene {
            Button(L("Параметры…")) { webSettings = entry }.disabled(entry.issue != nil)
        }
        Button(model.playlist.ids.contains(entry.id) ? L("Убрать из плейлиста") : L("В плейлист")) { model.togglePlaylistItem(entry) }.disabled(entry.issue != nil)
        Button(L("Редактировать…")) { model.editing = entry }.disabled(entry.issue != nil || model.removing)
        if !entry.isBuiltin {
            Button(L("Показать в Finder")) { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            if let id = entry.workshopID {
                Link(L("Открыть в Steam"), destination: steamLink(id))
            }
            if let removal = LibraryRemoval(entry) {
                Divider()
                Button(role: .destructive) { pendingRemoval = removal } label: {
                    Label(removal.action + "…", systemImage: removal.target == nil ? "minus.circle" : "trash")
                }.disabled(model.removing)
            }
        }
    }

    private func hero(_ item: Wallpaper) -> some View {
        let active = item.id == model.current?.id
        return ZStack(alignment: .bottomLeading) {
            Poster(item, hero: true, style: model.presets[item.id])
            LinearGradient(stops: [.init(color: .clear, location: 0.22), .init(color: .black.opacity(0.16), location: 0.51),
                                   .init(color: .black.opacity(0.84), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack {
                HStack {
                    Label(item.kind.name, systemImage: item.kind.symbol).font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 13).frame(height: 31).glassEffect(.regular.tint(.black.opacity(0.3)))
                    if item.kind == .scene || item.kind == .web {
                        InfoButton(item.kind.name, [active ? model.renderingNote : nil, item.kind.details]
                            .compactMap { $0 }.joined(separator: "\n\n"))
                            .padding(4).background(.black.opacity(0.55), in: .circle)
                    }
                    Spacer()
                    if item.kind == .web || item.kind == .scene {
                        Button { webSettings = item } label: {
                            Image(systemName: "gearshape").frame(width: 25, height: 25)
                        }.buttonStyle(.glass).buttonBorderShape(.circle).help(item.kind == .scene ? L("Параметры сцены") : L("Параметры веб-обоев"))
                    }
                    Button { model.editing = item } label: {
                        Label(L("Редактировать"), systemImage: "slider.horizontal.3").frame(height: 25)
                    }.buttonStyle(.glass).disabled(item.issue != nil || model.removing)
                    if let id = item.workshopID {
                        Link(destination: steamLink(id)) {
                            Image(systemName: "arrow.up.right").frame(width: 25, height: 25)
                        }.buttonStyle(.glass).buttonBorderShape(.circle).help(L("Открыть в Steam и добавить в избранное"))
                    }
                }
                Spacer()
                HStack(alignment: .bottom, spacing: 15) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(item.title).font(.system(size: 23, weight: .bold)).kerning(-0.45).lineLimit(1)
                        Text(item.issue ?? heroDetail(item, active: active)).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.78)).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if item.kind == .video && item.issue == nil {
                        Button { preview = item } label: { Image(systemName: "play.fill").frame(width: 23, height: 25) }
                            .help(L("Предпросмотр видео")).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                    }
                    Button {
                        if active { model.stop() } else { model.apply(item) }
                    } label: {
                        if model.updating { ProgressView().controlSize(.small) }
                        else {
                            Label(active ? L("Снять обои") : L("Установить"), systemImage: active ? "stop.fill" : "desktopcomputer")
                                .font(.system(size: 14, weight: .semibold)).padding(.horizontal, 5).frame(height: 25).foregroundStyle(.black.opacity(0.9))
                        }
                    }.buttonStyle(.glassProminent).tint(aqua).controlSize(.large).disabled(item.issue != nil || model.updating)
                }
                .padding(.horizontal, 5).padding(.bottom, 5)
            }.padding(15)
        }
        .frame(maxWidth: .infinity).frame(height: 158)
        .clipShape(.rect(cornerRadius: 23)).overlay { RoundedRectangle(cornerRadius: 23).strokeBorder(.white.opacity(0.10)) }
        .contextMenu { cardMenu(item) }
    }

    private func heroDetail(_ item: Wallpaper, active: Bool) -> String {
        if active { return L("Установлено") }
        return item.isBuiltin ? L("Liquid Engine   ·   1920 × 1080   ·   24 кадра/с") : item.source + "   ·   " + item.url.pathExtension.uppercased()
    }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String
    let action: () -> Void
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).onSubmit(action)
            if !text.isEmpty {
                Button { text = ""; action() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 13).frame(height: 35).glassEffect(.regular)
    }
}
