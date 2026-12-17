import AppKit

@MainActor
final class PinMenu: NSObject {
    weak var model: LibraryModel?
    var openLibrary: (() -> Void)?
    var react: (PinterestBrowser, PinCandidate) async throws -> Bool = { try await $0.react(to: $1) }
    private var work: Task<Void, Never>?
    private var pending: PinCandidate?
    private var confirmed = [String]()
    private var unconfirmed = [String]()
    private var saveFailed: PinCandidate?

    func reset() {
        work?.cancel()
        work = nil
        pending = nil
        confirmed.removeAll()
        unconfirmed.removeAll()
        saveFailed = nil
    }

    func addItems(to menu: NSMenu, for wallpaper: Wallpaper) {
        guard let model, model.isPinterestPhoto(wallpaper) else { return }
        let file = wallpaper.url
        let pin = PinCandidate(url: file, pinID: PinOrigin.read(file))
        let saved = model.items.contains {
            $0.url.deletingLastPathComponent().path == LibraryModel.pinFolder.path &&
            $0.url.lastPathComponent == file.lastPathComponent
        }
        let liked = pin.pinID.map(confirmed.contains) ?? false
        let heart = NSMenuItem(title: L("Нравится"), action: #selector(like(_:)), keyEquivalent: "")
        heart.target = self
        // Capture the selection at menu-open time, including its original pin.
        heart.representedObject = pin
        heart.toolTip = L("Сохранить в библиотеку и поставить отметку в Pinterest")
        var symbol = "heart"
        if pending == pin {
            heart.title = L("Сохранение…")
            heart.action = nil
        } else if saveFailed == pin {
            heart.title = L("Повторить сохранение")
        } else if let id = pin.pinID, unconfirmed.contains(id), saved {
            heart.title = L("Проверить в Pinterest…")
            heart.toolTip = L("Фото в библиотеке. Pinterest не подтвердил отметку.")
            heart.action = #selector(check(_:))
            symbol = "exclamationmark.circle"
        } else if liked && saved {
            symbol = "heart.fill"
            heart.action = nil
            heart.toolTip = L("Фото в библиотеке. Отметка подтверждена в Pinterest.")
        } else if pin.pinID == nil || liked {
            heart.title = saved ? L("В библиотеке") : L("Сохранить в библиотеку")
            heart.toolTip = pin.pinID == nil ? L("У фото нет ссылки на исходный пин.") : nil
            if saved { heart.action = nil; symbol = "heart.fill" }
        }
        if work != nil || model.pinterest.clearing { heart.action = nil }
        heart.image = NSImage(systemSymbolName: symbol, accessibilityDescription: heart.title)
        menu.addItem(heart)
        if model.canFitPin(wallpaper) {
            let fit = NSMenuItem(title: L("Full Size"), action: #selector(toggleFit), keyEquivalent: "")
            fit.target = self
            fit.state = model.pinFullSize ? .on : .off
            fit.toolTip = L("Сохранить пропорции снимка и размыть фон по краям")
            menu.addItem(fit)
        }
        menu.addItem(.separator())
    }

    @objc private func toggleFit() { model?.pinFullSize.toggle() }

    @objc private func check(_ sender: NSMenuItem) {
        guard let model, let pin = sender.representedObject as? PinCandidate, pin.page != nil else { return }
        model.tab = .pinterest
        openLibrary?()
        model.pinterest.openPin(pin) { [weak model] url in model?.importPin(url) }
    }

    @objc private func like(_ sender: NSMenuItem) {
        guard let model, work == nil, !model.pinterest.clearing,
              let pin = sender.representedObject as? PinCandidate,
              PinOrigin.read(pin.url) == pin.pinID else { return }
        pending = pin
        saveFailed = nil
        work = Task {
            defer {
                if !Task.isCancelled { pending = nil; work = nil }
            }
            do {
                try await model.savePinCopy(pin)
            } catch {
                if !Task.isCancelled {
                    saveFailed = pin
                    model.error = L("Не удалось сохранить фото в библиотеку.")
                }
                return
            }
            guard !Task.isCancelled, let id = pin.pinID, !confirmed.contains(id), !unconfirmed.contains(id) else { return }
            let success = try? await react(model.pinterest, pin)
            guard !Task.isCancelled else { return }
            if success == true {
                confirmed = Array((confirmed + [id]).suffix(PinPool.historyLimit))
            } else {
                unconfirmed = Array((unconfirmed + [id]).suffix(PinPool.historyLimit))
            }
        }
    }
}
