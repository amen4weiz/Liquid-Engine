import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct StudioAI: View {
    let document: StudioDocument
    let media: EditorMedia
    let display: CGSize
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Label(L("ИИ"), systemImage: "wand.and.stars").labelStyle(.titleAndIcon)
        }.buttonStyle(.glass).controlSize(.large).help(L("Проекты от нейросети и подключение MCP"))
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                StudioAssistant(document: document, media: media, display: display) { presented = false }
            }
    }
}

private struct StudioAssistant: View {
    let document: StudioDocument
    let media: EditorMedia
    let display: CGSize
    let dismiss: () -> Void
    @State private var tab = 0
    @State private var items: [StudioInbox.Entry] = []
    @State private var status = ""
    @State private var problem = false
    @State private var copying = false
    @State private var revision = 0
    @State private var includeStyle = false

    private var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/LiquidEngineMCP") }
    private var dimensions: String { "\(Int(display.width)) × \(Int(display.height))" }
    private var canCopy: Bool { media.still != nil || media.video != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(L("Оформление с ИИ")).font(.title3.bold())
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("Закрыть"))
            }
            Picker(L("Способ"), selection: $tab) {
                Text(L("Чат")).tag(0)
                Text(items.isEmpty ? L("Входящие") : L("Входящие · {0}", items.count)).tag(1)
                Text("MCP").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            Group {
                switch tab {
                case 1: inbox
                case 2: connection
                default: chat
                }
            }.font(.callout)
            if !status.isEmpty {
                Label(status, systemImage: problem ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.caption).foregroundStyle(problem ? Color.orange : aqua).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Text(L("Импорт заменит слои и эффекты. Кадр сохранится. Отмена — ⌘Z."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(19).frame(width: 403).preferredColorScheme(.dark)
            .onChange(of: tab) { _,_ in status = ""; if tab == 1 { revision += 1 } }
            .task(id: revision) {
                do {
                    let drafts = try await Task.detached(priority: .utility) { try StudioInbox.entries() }.value
                    if !Task.isCancelled { items = drafts }
                } catch { failure(error) }
            }
    }

    @ViewBuilder private var chat: some View {
        HStack(spacing: 5) {
            Text(L("1. Вставьте задание в чат")).fontWeight(.semibold)
            InfoButton(L("Задание для чата"), L("Сначала вставьте в чат текст задания и допишите пожелания. Затем, если нужно, скопируйте кадр и прикрепите его отдельным сообщением."))
        }
        HStack(spacing: 5) {
            Toggle(L("Включить настройки и текст моих слоёв"), isOn: $includeStyle).toggleStyle(.switch).controlSize(.small)
            InfoButton(L("Состав задания"), L("Включите эту настройку, чтобы доработать существующее оформление. В задание попадут параметры и текст слоёв. Файлы изображений и пути к ним не копируются."))
        }
        HStack {
            Button(L("Скопировать задание")) { copyPrompt() }.buttonStyle(.glassProminent)
            if canCopy {
                Button(copying ? L("Подготовка…") : L("Скопировать кадр")) { copyFrame() }
                    .disabled(copying).buttonStyle(.glass).help(L("Исходный фон без слоёв и виджетов"))
            }
        }
        Divider()
        Text(L("2. Откройте JSON из ответа")).fontWeight(.semibold)
        HStack {
            Button(L("Вставить JSON")) { paste() }
            Button(L("Выбрать файл…")) { choose() }
        }.buttonStyle(.glass)
    }

    @ViewBuilder private var connection: some View {
        HStack(spacing: 5) {
            Text(L("Подключите локальный сервер")).fontWeight(.semibold)
            InfoButton(L("Что доступно через MCP"), L("Помощник проверяет слои и видит макет на демонстрационном фоне. Сервер не читает ваши обои и не применяет настройки самостоятельно. Чтобы показать фон помощнику, прикрепите кадр в чате."))
        }
        HStack(spacing: 5) {
            Text(L("Конфигурация MCP · stdio")).foregroundStyle(.secondary)
            InfoButton(L("Подключение MCP"), L("Добавьте конфигурацию в клиент с поддержкой stdio. Перезапустите его и попросите создать оформление через Liquid Engine. Проекты появятся во «Входящих»."))
        }
        Text(helper.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.23), in: .rect(cornerRadius: 9))
        HStack {
            Button(L("Копировать JSON")) { copyConfiguration(toml: false) }
            Button(L("Копировать TOML")) { copyConfiguration(toml: true) }
        }.buttonStyle(.glass)
    }

    @ViewBuilder private var inbox: some View {
        HStack {
            Text(L("Проекты MCP")).fontWeight(.semibold)
            Spacer()
            Button { revision += 1 } label: { Label(L("Обновить"), systemImage: "arrow.clockwise") }
                .buttonStyle(.plain).foregroundStyle(aqua)
        }
        if items.isEmpty {
            Text(L("Пока пусто. Подключите помощника на вкладке MCP."))
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary).padding(.bottom, 16)
        } else {
            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(items) { entry in
                        HStack(spacing: 9) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.name).lineLimit(1).fontWeight(.medium)
                                Text(entry.date, format: .dateTime.day().month().hour().minute().second())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 3)
                            Button(L("Открыть")) { open(StudioInbox.path(entry.id)) }.buttonStyle(.glass)
                            Button {
                                do {
                                    try FileManager.default.trashItem(at: StudioInbox.path(entry.id), resultingItemURL: nil)
                                    items.removeAll { $0.id == entry.id }
                                } catch { failure(error) }
                            } label: { Image(systemName: "trash") }.buttonStyle(.plain).help(L("Переместить в Корзину"))
                        }.padding(10).background(.white.opacity(0.055), in: .rect(cornerRadius: 11))
                    }
                }
            }.frame(maxHeight: 231)
        }
    }
    private func copied(_ text: String, _ message: String) {
        let board = NSPasteboard.general
        board.clearContents()
        problem = !board.setString(text, forType: .string)
        status = problem ? L("Не удалось записать в буфер обмена") : message
    }
    private func failure(_ error: Error) {
        problem = true
        status = error.localizedDescription
    }
    private func copyConfiguration(toml: Bool) {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            failure(StudioInbox.Failure(L("Запустите редактор из установленной версии приложения.")))
            return
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["liquid-engine": ["command": helper.path, "args": [String]() ]]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            let path = String(decoding: try JSONSerialization.data(withJSONObject: helper.path,
                       options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
            let config = toml ? "[mcp_servers.liquid-engine]\ncommand = \(path)\n" : String(decoding: data, as: UTF8.self)
            copied(config, L("Настройки подключения скопированы"))
        } catch { failure(error) }
    }
    private func copyPrompt() {
        let request = L("Создай оформление для Liquid Engine. Размер моего экрана {0}. Если приложено изображение, используй его как основу для композиции и палитры. Оставь место под строку меню и Dock, сохрани главный объект свободным. Ответь только валидным JSON для вставки в редактор.", dimensions)
        var prompt = [request, StudioRecipe.guide, L("Пример формата") + "\n" + StudioRecipe.example]
            .joined(separator: "\n\n")
        if includeStyle {
            var source = document.draft
            source.stack = source.stack.filter {
                if case .art(let art) = $0.content { return art.kind != .image }
                return true
            }
            do {
                let data = try StudioRecipe.encode(name: L("Моё оформление"), style: source)
                prompt += L("\n\nТекущие настройки для доработки\n") + String(decoding: data, as: UTF8.self)
            } catch { failure(error); return }
        }
        copied(prompt, L("Задание скопировано. Сначала вставьте его в чат."))
    }
    private func copyFrame() {
        copying = true
        status = ""
        Task { @MainActor in
            defer { copying = false }
            do {
                let image: CGImage
                if let still = media.still { image = still }
                else if let player = media.video, let asset = player.currentItem?.asset {
                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 2048, height: 2048)
                    image = try await generator.image(at: player.currentTime()).image
                } else { throw StudioInbox.Failure(L("Нет доступного кадра.")) }
                let ratio = display.width / max(display.height, 1)
                let size = CGSize(width: max(1, (1440 * min(1, ratio)).rounded()),
                                  height: max(1, (1440 / max(1, ratio)).rounded()))
                let crop = (document.draft.framing ?? .init()).layout(image: CGSize(width: image.width, height: image.height), viewport: size)
                guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw StudioInbox.Failure(L("Не удалось подготовить фон.")) }
                context.interpolationQuality = .high
                context.concatenate(crop.transform(in: size))
                context.draw(image, in: CGRect(origin: .zero, size: crop.size))
                guard let frame = context.makeImage() else { throw StudioInbox.Failure(L("Кадр недоступен.")) }
                let board = NSPasteboard.general
                board.clearContents()
                problem = !board.writeObjects([NSImage(cgImage: frame, size: size)])
                status = problem ? L("Не удалось скопировать кадр") : L("Кадр без слоёв и виджетов скопирован")
            } catch { failure(error) }
        }
    }
    private func paste() {
        guard var raw = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            failure(StudioInbox.Failure(L("Скопируйте текст ответа с JSON."))); return
        }
        if raw.hasPrefix("```"), raw.hasSuffix("```"), let start = raw.firstIndex(of: "\n") {
            raw = String(raw[start...].dropLast(3))
        }
        accept(Data(raw.utf8))
    }
    private func choose() {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = false
        dialog.allowedContentTypes = [.json]
        if dialog.runModal() == .OK, let url = dialog.url { open(url) }
    }
    private func open(_ file: URL) {
        do { accept(try StudioInbox.read(file)) } catch { failure(error) }
    }
    private func accept(_ data: Data) {
        do {
            let design = try StudioRecipe.decode(data)
            document.apply(design.style)
            dismiss()
        } catch { failure(error) }
    }
}
