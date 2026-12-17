import SwiftUI
import ServiceManagement

func steamLink(_ id: String) -> URL {
    URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=" + id)!
}

private extension WorkshopItem {
    var separateResource: Bool { tags.contains("Asset") || tags.contains("Preset") }
    var displayType: String {
        if tags.contains("Asset") { return L("Ресурс") }
        if tags.contains("Preset") { return L("Пресет") }
        return kind.name
    }
    var downloadSupported: Bool { kind != .application && !separateResource }
}

private extension LibraryModel {
    func workshopActionTitle(_ item: WorkshopItem, local: Bool) -> String {
        if local { return current?.workshopID == item.id ? L("Установлено") : L("Установить") }
        if download.contains(item.id) {
            return download.activeID == item.id ? L("Отменить загрузку") : L("Убрать из очереди")
        }
        return download.failures.contains { $0.id == item.id } ? L("Повторить") : L("Скачать и установить")
    }

    func performWorkshopAction(_ item: WorkshopItem) {
        guard current?.workshopID != item.id else { return }
        if download.contains(item.id) { download.cancel(item.id) }
        else { openWorkshopItem(item) }
    }

    func workshopCover(_ item: WorkshopItem) -> Poster {
        if let local = installed[item.id], local.preview != nil || item.preview == nil {
            return Poster(local, style: presets[local.id])
        }
        return Poster(web: item.preview)
    }
}

// An in-window preview has no second AppKit window to get stuck behind a
// sheet. Dismissal never enqueues or re-applies a wallpaper.
struct WorkshopDetailView: View {
    let model: LibraryModel
    let item: WorkshopItem
    private var active: Bool { model.current?.workshopID == item.id }
    private var local: Bool { model.installed[item.id] != nil }

    var body: some View {
        ZStack {
            Color.black.opacity(0.58).contentShape(.rect).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 9) {
                    Label(item.displayType, systemImage: item.kind.symbol).foregroundStyle(aqua)
                    if item.downloadSupported {
                        InfoButton(L("Об этих обоях"), item.kind.details)
                    }
                    Text([item.resolution, item.bytes > 0 ? ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file) : nil]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                        .lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button { model.dismissWorkshopDetail() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                            .frame(width: 34, height: 34).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .background(.white.opacity(0.10), in: .circle)
                    .background(WorkshopHitRegion(target: .close))
                    .accessibilityLabel(L("Закрыть просмотр")).help(L("Закрыть (Esc)"))
                }
                model.workshopCover(item).frame(width: 520, height: 290)
                    .clipShape(.rect(cornerRadius: 16)).allowsHitTesting(false)
                Text(item.title).font(.title2.bold()).lineLimit(2).help(item.title)
                HStack(spacing: 12) {
                    Link(L("Открыть в Steam ↗"), destination: steamLink(item.id)).foregroundStyle(aqua)
                    Spacer(minLength: 0)
                    if active {
                        Label(L("Установлено"), systemImage: "checkmark").foregroundStyle(aqua)
                    } else if !item.downloadSupported {
                        Text(item.separateResource ? L("Дополнение") : L("Требуется Windows")).foregroundStyle(.secondary)
                    }
                    Button(L("Закрыть")) { model.dismissWorkshopDetail() }
                        .buttonStyle(.glass).keyboardShortcut(.cancelAction)
                    if !active && item.downloadSupported {
                        Button(model.workshopActionTitle(item, local: local)) {
                            model.dismissWorkshopDetail()
                            model.performWorkshopAction(item)
                        }
                        .buttonStyle(.glassProminent).tint(aqua)
                        .disabled(!local && !model.download.contains(item.id) && model.account.busy)
                    }
                }.controlSize(.large).lineLimit(1)
            }
            .frame(width: 520).padding(20)
            .background(Color(red: 0.13, green: 0.14, blue: 0.16), in: .rect(cornerRadius: 24))
            .background(WorkshopHitRegion(target: .panel))
            .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.28), radius: 24, y: 10)
            .contentShape(.rect)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }.ignoresSafeArea()
    }
}

struct WorkshopView: View {
    @Bindable var model: LibraryModel
    let favorites: Bool
    var subscribed = false

    private var feed: SteamFavorites { subscribed ? model.subscriptions : model.steam }
    private var loading: Bool { favorites ? feed.loading : model.fetching }
    private var error: String? { favorites ? feed.error : model.workshopError }
    private var results: [WorkshopItem] {
        favorites ? feed.results : model.remote
    }

    var body: some View {
        let displayed = results
        VStack(alignment: .leading, spacing: 14) {
            if !favorites {
                WorkshopFiltersView(kind: $model.kind, filters: $model.filters,
                                    catalog: model.catalog) { model.fetch() }
                    .padding(.horizontal, 28)
            }
            if subscribed && !model.account.connected && !model.account.busy {
                VStack(spacing: 16) {
                    Image(systemName: "rectangle.stack").font(.system(size: 38, weight: .light)).foregroundStyle(aqua)
                    Text(L("Подписки Steam")).font(.title2.bold())
                    if let issue = model.account.issue {
                        Text(issue).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 350)
                    }
                    Button(L("Войти в Steam")) { model.account.presenting = true }
                        .buttonStyle(.glassProminent).tint(aqua).controlSize(.large)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if (loading || (favorites && model.account.busy)) && displayed.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayed.isEmpty {
                emptyState
            } else {
                if favorites, let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 28)
                }
                ScrollView {
                    LazyVGrid(columns: [.init(.adaptive(minimum: favorites ? 181 : 208, maximum: 320), spacing: 16)], spacing: 18) {
                        ForEach(displayed) { item in
                            card(item).onAppear {
                                if !favorites { model.prefetch(after: item.id) }
                            }
                        }
                    }.padding(.horizontal, 28).padding(.top, 2)
                    if !favorites { nextBatch }
                    Color.clear.frame(height: 20)
                }.scrollIndicators(.automatic)
                    .id(favorites ? feed.query + (feed.kind?.rawValue ?? "") +
                        feed.filters.tags.sorted().joined(separator: "|") : model.feedID.uuidString)
            }
        }.frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            if favorites {
                model.loadList(subscribed: subscribed, force: false)
            } else if model.remote.isEmpty && !model.fetching { model.fetch() }
        }
        .onDisappear {
            if !favorites { model.leaveWorkshop() }
        }
        .task { await model.refreshCategories() }
    }

    @ViewBuilder private var nextBatch: some View {
        if let message = model.workshopError {
            HStack(spacing: 12) {
                Text(message).font(.callout).foregroundStyle(.secondary)
                Button(L("Повторить")) { model.fetchMore(retry: true) }.buttonStyle(.glass)
            }.padding(.vertical, 12).padding(.horizontal, 28)
        } else if model.fetching {
            ProgressView().controlSize(.small).padding(.vertical, 12)
        } else if model.hasMore {
            Color.clear.frame(height: 15)
                .onScrollVisibilityChange(threshold: 0.1) { visible in
                    if visible { model.fetchMore() }
                }
        }
    }

    private var emptyText: String {
        if let error { return error }
        if !favorites { return L("Ничего не найдено") }
        if !feed.items.isEmpty { return L("С такими фильтрами обои не найдены.") }
        if feed.unavailable > 0 { return L("Steam не предоставил сведения об этих работах.") }
        if subscribed { return L("Пока нет подписок") }
        return L("В избранном пока нет обоев")
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: error != nil ? "exclamationmark.circle" : subscribed ? "rectangle.stack" : favorites ? "star" : "magnifyingglass")
                .font(.largeTitle).foregroundStyle(.secondary)
            Text(emptyText).font(.title3).multilineTextAlignment(.center).frame(maxWidth: 430)
            if favorites {
                if !feed.items.isEmpty {
                    Button(L("Сбросить фильтры")) {
                        feed.resetFilters()
                    }.buttonStyle(.glass)
                } else if error == nil {
                    Button(L("В Мастерскую")) { model.tab = .workshop }.buttonStyle(.glass)
                } else {
                    Button(L("Обновить")) { model.loadList(subscribed: subscribed) }.buttonStyle(.glass)
                }
            } else {
                Button(L("Обновить")) { model.fetch() }.buttonStyle(.glass)
                Link(L("Открыть Мастерскую Steam"), destination: URL(string: "https://steamcommunity.com/workshop/browse/?appid=431960")!)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card(_ item: WorkshopItem) -> some View {
        let local = model.installed[item.id] != nil
        let queued = model.download.contains(item.id)
        let failed = model.download.failures.contains { $0.id == item.id }
        let action = model.workshopActionTitle(item, local: local)
        let active = model.current?.workshopID == item.id
        let quick = favorites && !active && item.downloadSupported && !queued && (local || !model.account.busy)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if quick { model.openWorkshopItem(item) } else { model.workshopDetail = item }
            } label: {
                model.workshopCover(item).aspectRatio(1.7, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 14))
                    .overlay(alignment: .topLeading) {
                        Label(item.displayType, systemImage: item.kind.symbol).font(.caption.weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.64), in: .capsule).padding(9)
                    }
                    .overlay { RoundedRectangle(cornerRadius: 16).inset(by: -2).stroke(active ? aqua : .clear, lineWidth: 2) }
                    .contentShape(.rect(cornerRadius: 14))
            }.buttonStyle(.plain).help(quick ? action : L("Подробнее об обоях"))
                .accessibilityLabel(item.title + ". " + (quick ? action : L("Подробнее")))
                .accessibilityAddTraits(active ? .isSelected : [])
                .overlay(alignment: .topTrailing) {
                    if favorites {
                        Button { model.workshopDetail = item } label: {
                            Image(systemName: "info.circle").font(.system(size: 15, weight: .medium))
                                .frame(width: 26, height: 26).background(.black.opacity(0.55), in: .circle)
                        }.buttonStyle(.plain).padding(7).help(L("Подробнее об обоях"))
                            .accessibilityLabel(L("Об обоях «") + item.title + L("»"))
                    }
                }
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).help(item.title)
                    Text([item.resolution, item.bytes > 0 ? ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file) : nil]
                        .compactMap { $0 }.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if item.downloadSupported {
                    Button { model.performWorkshopAction(item) } label: {
                        Group {
                            if queued && model.download.activeID == item.id {
                                ZStack {
                                    if let fraction = model.download.fraction {
                                        Circle().trim(from: 0, to: fraction).stroke(aqua, lineWidth: 2)
                                            .rotationEffect(.degrees(-90))
                                    } else { ProgressView().controlSize(.mini) }
                                    Image(systemName: "stop.fill").font(.system(size: 7))
                                }
                            } else {
                                Image(systemName: active ? "checkmark" : local ? "desktopcomputer" : queued ? "clock" :
                                        failed ? "arrow.clockwise" : "arrow.down.to.line").fontWeight(.medium)
                            }
                        }.frame(width: 20, height: 20).foregroundStyle(local || queued ? aqua : .white)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .disabled(active || (!local && !queued && model.account.busy))
                    .help(action).accessibilityLabel(action)
                } else {
                    Link(destination: steamLink(item.id)) {
                        Image(systemName: "arrow.up.right").frame(width: 20, height: 21)
                    }.buttonStyle(.glass).buttonBorderShape(.circle).help(L("Открыть в Steam"))
                }
            }
        }
        .contextMenu {
            if item.downloadSupported && !active { Button(action) { model.performWorkshopAction(item) }.disabled(active || (!local && !queued && model.account.busy)) }
            Button(L("Подробнее")) { model.workshopDetail = item }
            if let entry = model.installed[item.id], entry.issue == nil {
                Button(L("Редактировать…")) { model.editing = entry }
            }
            Link(L("Открыть в Steam"), destination: steamLink(item.id))
            Button(L("Скопировать ссылку")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(steamLink(item.id).absoluteString, forType: .string)
            }
        }
    }
}

struct DownloadStatus: View {
    let model: LibraryModel
    @State private var expanded = false
    private var queue: DownloadQueue { model.download }

    var body: some View {
        if !queue.isEmpty {
            Button { expanded.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: queue.needsLogin ? "person.crop.circle.badge.exclamationmark" :
                            queue.entries.isEmpty ? "exclamationmark.circle" : "arrow.down.circle")
                        .foregroundStyle(queue.needsLogin || !queue.failures.isEmpty ? .orange : aqua)
                    Text(queue.needsLogin ? L("Нужен вход") : queue.entries.isEmpty ? L("Ошибки") : L("Загрузки"))
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 0)
                    if queue.activeID != nil, let fraction = queue.fraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                    } else {
                        Text(String(queue.entries.count + queue.failures.count))
                    }
                }.lineLimit(1).monospacedDigit().contentShape(.rect)
            }
            .buttonStyle(.glass).controlSize(.regular)
            .help(L("Показать очередь загрузок"))
            .popover(isPresented: $expanded, arrowEdge: .trailing) { downloads }
            .onDisappear { expanded = false }
        }
    }

    private var downloads: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("Загрузки")).font(.title3.bold())
                InfoButton(L("Автоустановка"), L("После скачивания установятся последние выбранные обои. Если вы вручную поставите другие обои или вернёте системный фон, загрузки сохранятся в библиотеке."))
                Spacer()
                if queue.entries.count + queue.failures.count > 1 {
                    Button(queue.entries.isEmpty ? L("Очистить") : L("Отменить все")) { queue.cancel() }
                        .buttonStyle(.glass).controlSize(.small)
                }
            }
            if queue.needsLogin {
                HStack {
                    Text(L("Войдите в Steam, чтобы продолжить.")).font(.callout)
                    Spacer()
                    Button(L("Войти")) {
                        expanded = false
                        model.account.presenting = true
                    }.buttonStyle(.glassProminent).tint(aqua).disabled(model.account.busy || model.account.connected)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(queue.entries) { item in
                        row(item, error: nil)
                    }
                    ForEach(queue.failures) { failed in
                        row(failed.item, error: failed.message)
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
                .frame(height: min(320, CGFloat(queue.entries.count * 63 + queue.failures.count * 108)))
        }.padding(16).frame(width: 350)
    }

    private func row(_ item: WorkshopItem, error: String?) -> some View {
        let active = queue.activeID == item.id
        return HStack(spacing: 12) {
            Image(systemName: error != nil ? "exclamationmark.circle" : active ? "arrow.down.circle" : "clock")
                .foregroundStyle(error != nil ? .orange : active ? aqua : .secondary).font(.title3)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).fontWeight(.medium).lineLimit(1).help(item.title)
                if let error {
                    Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if active {
                    if let fraction = queue.fraction {
                        ProgressView(value: fraction).tint(aqua).controlSize(.small)
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else { Text(queue.status).font(.caption).foregroundStyle(.secondary) }
                } else { Text(L("В очереди")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 2)
            if error != nil {
                Button {
                    if !model.account.connected { expanded = false }
                    model.openWorkshopItem(item)
                } label: { Image(systemName: "arrow.clockwise") }
                    .help(L("Повторить")).accessibilityLabel(L("Повторить"))
                    .disabled(model.account.busy)
            }
            Button { queue.cancel(item.id) } label: { Image(systemName: "xmark") }
                .help(error == nil ? L("Отменить") : L("Скрыть ошибку"))
                .accessibilityLabel(error == nil ? L("Отменить") : L("Скрыть ошибку"))
        }.buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
    }
}

struct OptionsView: View {
    @AppStorage("renderFPS") private var frameRate = 0
    @AppStorage("renderFilter") private var renderFilter = "linear"

    @State private var advanced = GraphicsSettings.advanced
    @State private var showAdvanced = false

    private var sharedRate: Binding<Int> {
        Binding(get: {
            advanced.videoFPS >= 0 || advanced.animationFPS >= 0 ? -1 : frameRate
        }, set: { rate in
            if rate < 0 { showAdvanced = true; return }
            frameRate = rate
            advanced.videoFPS = -1
            advanced.animationFPS = -1
            GraphicsSettings.advanced = advanced
            model.refreshGraphics()
        })
    }

    @State private var loginStatus = SMAppService.mainApp.status
    @AppStorage(AppLanguage.overrideKey) private var language = "system"
    @State private var initialLanguage = UserDefaults.standard.string(forKey: AppLanguage.overrideKey) ?? "system"

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { model.error = L("Не удалось изменить запуск при входе. ") + error.localizedDescription }
        loginStatus = SMAppService.mainApp.status
    }
    @Bindable var model: LibraryModel
    var body: some View {
        @Bindable var power = model.power
        @Bindable var icons = model.icons
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                group("Liquid Engine", icon: "app.badge") {
                    HStack {
                        Text(L("Язык"))
                        Spacer()
                        Picker(L("Язык"), selection: $language) {
                            Text(L("Системный")).tag("system")
                            Text(verbatim: "English").tag("en")
                            Text(verbatim: "Русский").tag("ru")
                            Text(verbatim: "简体中文").tag("zh-Hans")
                        }.labelsHidden().frame(width: 204)
                    }
                    if initialLanguage != language {
                        Text(L("Язык изменится после перезапуска Liquid Engine."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack {
                        Text(L("Версия {0}", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"))
                        Spacer()
                        Button(L("Проверить обновления…")) { Updates.shared.check() }.buttonStyle(.glass)
                    }
                }
                group("Steam", icon: "person.crop.circle") {
                    HStack {
                        if model.account.busy {
                            ProgressView().controlSize(.small)
                        } else if model.account.connected {
                            Label(model.account.remembered ? L("Вход сохранён в Связке ключей") : L("Вход до выхода из приложения"),
                                  systemImage: model.account.remembered ? "checkmark.circle.fill" : "clock")
                            Spacer()
                            Button(L("Выйти из Steam")) {
                                Task { await model.account.signOut() }
                            }.disabled(model.download.item != nil)
                        } else {
                            Text(L("Вы не вошли в Steam")).foregroundStyle(.secondary)
                            InfoButton(L("Вход в Steam"), L("После входа вы сможете скачивать обои из Мастерской, открывать подписки и избранное."))
                            Spacer()
                            Button(L("Войти в Steam")) { model.account.presenting = true }
                        }
                    }.buttonStyle(.glass)
                    if let issue = model.account.issue {
                        Text(issue).font(.callout).foregroundStyle(.secondary)
                        if let value = model.account.credential, !model.account.remembered {
                            Button(L("Сохранить вход")) { Task { await model.account.accept(value) } }.disabled(model.account.busy)
                        }
                    }
                }
                group(L("Графика"), icon: "display") {
                    HStack {
                        Text(L("Частота кадров"))
                        InfoButton(L("Частота кадров"), L("Общая частота задаёт предел для видео и цель для эффектов. «Авто» сохраняет исходную частоту видео. Выбор общей частоты заменяет раздельные настройки."))
                        Spacer()
                        Picker(L("Частота кадров"), selection: sharedRate) {
                            if sharedRate.wrappedValue < 0 { Text(L("Раздельно")).tag(-1) }
                            ForEach(GraphicsSettings.rates, id: \.self) { fps in
                                Text(fps == 0 ? L("Авто") : "\(fps) FPS").tag(fps)
                            }
                        }.labelsHidden().frame(width: 204)
                    }
                    Divider()
                    HStack {
                        Text(L("Сглаживание"))
                        InfoButton(L("Сглаживание"), L("Трилинейный фильтр уменьшает мерцание деталей при масштабировании, но требует больше памяти. Для пиксельной графики отключите сглаживание."))
                        Spacer()
                        Picker(L("Сглаживание"), selection: $renderFilter) {
                            Text(L("Выкл.")).tag("nearest")
                            Text(L("Билинейное")).tag("linear")
                            Text(L("Трилинейное")).tag("trilinear")
                        }.labelsHidden().frame(width: 204).onChange(of: renderFilter) { _,_ in model.refreshGraphics() }
                    }
                    Divider()
                    HStack {
                        Text(L("Профиль"))
                        Text(advanced.profileName).foregroundStyle(.secondary)
                        Spacer()
                        Button { showAdvanced = true } label: {
                            Label(L("Дополнительно…"), systemImage: "slider.horizontal.3")
                        }.buttonStyle(.glass)
                    }
                }
                .sheet(isPresented: $showAdvanced) {
                    AdvancedGraphicsView(settings: advanced, baseRate: frameRate) { settings in
                        guard settings != advanced else { return }
                        advanced = settings
                        GraphicsSettings.advanced = settings
                        model.refreshGraphics()
                    }
                }
                group(L("Энергопотребление"), icon: "leaf") {
                    HStack {
                        Label(L("Пауза при смене рабочего стола"), systemImage: "rectangle.3.group")
                            .font(.body.weight(.medium))
                        InfoButton(L("Автоматическая пауза"), L("Видео встаёт на паузу на другом рабочем столе или в полноэкранном приложении и продолжается при возврате. Смена окон ему не мешает."))
                    }
                    Toggle(L("Пауза при работе от батареи"), isOn: $power.pauseOnBattery)
                    Divider()
                    Toggle(L("Пауза в режиме энергосбережения"), isOn: $power.pauseOnLowPower)
                }
                group(L("Рабочий стол"), icon: "desktopcomputer") {
                    Picker(L("Показывать на"), selection: Binding(get: { model.display }, set: { model.changeDisplay($0) })) {
                        Text(L("Все экраны")).tag(UInt32(0))
                        ForEach(model.screens, id: \.self) { screen in
                            if let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value {
                                Text(screen.localizedName).tag(id)
                            }
                        }
                    }
                    Divider()
                    HStack {
                        Toggle(L("Скрывать вырез экрана"), isOn: $model.shadeNotch)
                        InfoButton(L("Вырез экрана"), L("Верх обоев плавно темнеет за камерой. На экранах без выреза ничего не меняется."))
                    }
                    Divider()
                    HStack {
                        Toggle(L("Открывать при входе в macOS"), isOn: Binding(
                            get: { loginStatus == .enabled || loginStatus == .requiresApproval }, set: setLogin))
                            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                                loginStatus = SMAppService.mainApp.status
                            }
                        InfoButton(L("Запуск Liquid Engine"), L("После закрытия окна приложение останется в строке меню. Если выйти из приложения, вернутся системные обои."))
                    }
                    if loginStatus == .requiresApproval {
                        Button(L("Разрешить в настройках macOS…")) { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                group(L("Значок в Dock"), icon: "app.dashed") {
                    HStack(spacing: 16) {
                        Image(nsImage: model.icons.image ?? NSApp.applicationIconImage)
                            .resizable().frame(width: 56, height: 56)
                        Picker(L("Оформление"), selection: $icons.choice) {
                            Text(L("Системное")).tag("system")
                            Text(L("Светлое")).tag("light")
                            Text(L("Тёмное")).tag("dark")
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                group(L("Источники обоев"), icon: "folder") {
                    ForEach(model.roots, id: \.self) { path in
                        HStack {
                            Text(path).truncationMode(.middle).lineLimit(1).help(path)
                            Spacer()
                            Button { model.forget(path) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).help(L("Убрать из библиотеки, сохранив файлы"))
                        }
                    }
                    HStack {
                        Button(L("Добавить…")) { model.chooseFiles() }
                        InfoButton(L("Источники обоев"), L("Liquid Engine сам ищет папку 431960 в библиотеках Steam. Вручную можно добавить отдельные файлы или резервную копию Wallpaper Engine."))
                        if !model.hiddenFiles.isEmpty {
                            Button(L("Вернуть скрытые обои")) { model.restoreHiddenFiles() }
                        }
                        Button(L("Показать загрузки")) {
                            try? FileManager.default.createDirectory(at: WorkshopDownload.library, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(WorkshopDownload.library)
                        }
                    }.buttonStyle(.glass)
                }
                HStack {
                    Link("GitHub", destination: URL(string: "https://github.com/amen4weiz/Liquid-Engine")!)
                    Spacer()
                    Link("DepotDownloader", destination: URL(string: "https://github.com/SteamRE/DepotDownloader/tree/DepotDownloader_3.4.0")!)
                }.font(.caption)
            }.padding(.horizontal, 28).padding(.bottom, 26)
        }.toggleStyle(.switch).tint(aqua).scrollIndicators(.hidden)
    }

    private func group<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: icon).foregroundStyle(aqua).font(.system(size: 15, weight: .semibold))
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(.white.opacity(0.055), in: .rect(cornerRadius: 17))
    }
}
