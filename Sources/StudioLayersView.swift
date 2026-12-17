import SwiftUI

struct StudioTools: View {
    @Bindable var document: StudioDocument
    let editCursor: () -> Void
    let selectArt: (StudioArt) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tools(labels: true)
            tools(labels: false)
        }.padding(.horizontal, 7).padding(.vertical, 4)
            .background(.white.opacity(0.06), in: .capsule)
            .overlay { Capsule().strokeBorder(.white.opacity(0.06)) }
    }
    private func tools(labels: Bool) -> some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(StudioText.Kind.allCases.filter { $0 != .text }, id: \.self) { kind in
                    Button { document.insert(kind.makeLayer()) } label: { Label(kind.title, systemImage: kind.symbol) }
                }
            } label: { chip(L("Время"), "clock", labels) }.help(L("Добавить часы, дату или обратный отсчёт"))
            Button { document.insert(StudioText.Kind.text.makeLayer()) } label: {
                chip(L("Текст"), "textformat", labels)
            }.help(L("Добавить текст"))
            Button { if let art = StudioArt.chooseImage() { selectArt(art) } } label: {
                chip(L("Фото"), "photo", labels)
            }.help(L("Добавить изображение с Mac"))
            Menu {
                ForEach([StudioArt.rectangle(), .circle(), .line(), .gradient()], id: \.kind) { art in
                    let layer = StudioLayer(content: .art(art))
                    Button { selectArt(art) } label: { Label(art.title, systemImage: layer.symbol) }
                }
            } label: { chip(L("Фигуры"), "square.on.circle", labels) }.help(L("Фигуры и градиент"))
            Divider().frame(height: 17).padding(.horizontal, 3)
            Menu {
                ForEach(Ambience.allCases.filter { $0 != .none }, id: \.self) { mode in
                    Button { document.addWeather(mode) } label: { Label(mode.title, systemImage: mode.symbol) }
                }
                Divider()
                Button(action: editCursor) { Label(L("Курсор и параллакс"), systemImage: "cursorarrow.motionlines") }
            } label: { chip(L("Эффекты"), "sparkles", labels) }.help(L("Добавить частицы или настроить движение"))
        }.fixedSize().menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain)
    }

    private func chip(_ title: String, _ symbol: String, _ labels: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).frame(width: 17).foregroundStyle(aqua)
            if labels { Text(title).lineLimit(1) }
        }.font(.system(size: 12, weight: .medium)).frame(height: 28)
            .padding(.horizontal, 9).contentShape(.capsule).accessibilityLabel(title)
    }
}

struct StudioLayerList: View {
    @Bindable var document: StudioDocument
    let photo: Bool
    @State private var collapsed = false
    @State private var target: UUID?
    private var count: Int { document.layers.count }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { collapsed.toggle() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.caption.bold())
                        Text(collapsed ? document.selection?.title ?? L("Фон") : L("Слои")).lineLimit(1).fontWeight(.semibold)
                        if !collapsed { Text(String(count + 1)).font(.caption).foregroundStyle(.secondary) }
                    }.frame(height: 21)
                }.disabled(count == 0)
                Spacer(minLength: 4)
                if let layer = document.selection, let index = document.layers.firstIndex(where: { $0.id == layer.id }) {
                    command("chevron.up", L("Поднять слой")) { document.move(layer, to: index - 1) }.disabled(index == 0 || layer.locked)
                    command("chevron.down", L("Опустить слой")) { document.move(layer, to: index + 1) }.disabled(index + 1 == count || layer.locked)
                    command("plus.square.on.square", L("Дублировать слой")) { document.duplicate(layer) }.keyboardShortcut("d")
                    command("trash", L("Удалить слой")) { document.remove(layer) }.disabled(layer.locked)
                }
            }.padding(.horizontal, 5)
            if !collapsed {
                if count > 0 {
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(spacing: 3) {
                                ForEach(Array(document.layers.enumerated()), id: \.element.id) { index, layer in
                                    row(layer, index: index).id(layer.id)
                                }
                            }.padding(.trailing, 3)
                        }.frame(height: min(105, CGFloat(count * 35 - 3)))
                            .scrollBounceBehavior(.basedOnSize)
                            .onChange(of: document.selected) { _, value in
                                if let value { reader.scrollTo(value) }
                            }
                    }
                }
                Button { document.selected = nil } label: {
                    HStack(spacing: 8) {
                        Image(systemName: photo ? "photo" : "display").frame(width: 22)
                        Text(L("Фон")).fontWeight(.medium)
                        Spacer()
                        Image(systemName: "slider.horizontal.3")
                    }.padding(.horizontal, 9).frame(height: 31)
                        .background(document.selected == nil ? aqua.opacity(0.14) : Color.white.opacity(0.03), in: .rect(cornerRadius: 9))
                        .contentShape(.rect)
                }.foregroundStyle(document.selected == nil ? aqua : Color.white.opacity(0.82))
            }
        }.buttonStyle(.plain)
            .onChange(of: count) { _, _ in collapsed = false }
    }

    private func command(_ icon: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 20, height: 22).contentShape(.rect)
        }.help(name).accessibilityLabel(name)
    }

    private func row(_ layer: StudioLayer, index: Int) -> some View {
        let active = document.selected == layer.id
        return HStack(spacing: 7) {
            Button { document.selected = layer.id } label: {
                HStack(spacing: 7) {
                    Image(systemName: layer.symbol)
                        .foregroundStyle(layer.color.map { Color(cgColor: $0.cgColor) } ?? aqua)
                        .frame(width: 23, height: 23)
                        .background(.white.opacity(0.10), in: .rect(cornerRadius: 6))
                    Text(layer.title).fontWeight(active ? .semibold : .regular).lineLimit(1)
                    Spacer(minLength: 2)
                }.contentShape(.rect)
            }.opacity(layer.visible ? 1 : 0.45)
            command(layer.locked ? "lock.fill" : "lock.open", layer.locked ? L("Разблокировать") : L("Заблокировать")) {
                document.edit(layer.id) { $0.locked.toggle() }
            }.foregroundStyle(layer.locked ? aqua : .white.opacity(0.45))
            command(layer.visible ? "eye" : "eye.slash", layer.visible ? L("Скрыть слой") : L("Показать слой")) {
                document.edit(layer.id) { $0.visible.toggle() }
            }
        }.padding(.horizontal, 8).frame(height: 32)
            .background(active ? aqua.opacity(0.14) : Color.white.opacity(0.025), in: .rect(cornerRadius: 9))
            .overlay { if target == layer.id { RoundedRectangle(cornerRadius: 9).strokeBorder(aqua) } }
            .contextMenu {
                Button(L("Дублировать")) { document.duplicate(layer) }
                Button(L("На передний план")) { document.move(layer, to: 0) }.disabled(layer.locked || index == 0)
                Button(L("На задний план")) { document.move(layer, to: count - 1) }.disabled(layer.locked || index == count - 1)
                Divider()
                Button(L("Удалить"), role: .destructive) { document.remove(layer) }.disabled(layer.locked)
            }
            .draggable("liquid-layer-" + layer.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
                guard let token = items.first, let source = document.layers.first(where: { "liquid-layer-" + $0.id.uuidString == token }) else { return false }
                document.move(source, to: index)
                return true
            } isTargeted: { hovering in target = hovering ? layer.id : nil }
    }
}
