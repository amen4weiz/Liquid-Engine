import SwiftUI
import Observation

// Keychain and its access prompts run off the AppKit thread. Serialize the
// operations so a sign-out cannot race a pending save or restoration.
actor SteamVault {
    private let read: () throws -> SteamCredential?
    private let save: (SteamCredential) throws -> Void
    private let remove: () throws -> Void
    init(read: @escaping () throws -> SteamCredential? = SteamKeychain.read,
         save: @escaping (SteamCredential) throws -> Void = SteamKeychain.save,
         remove: @escaping () throws -> Void = SteamKeychain.remove) {
        self.read = read
        self.save = save
        self.remove = remove
    }
    func load() throws -> SteamCredential? { try read() }
    func store(_ value: SteamCredential) throws { try save(value) }
    func clear() throws { try remove() }
}

@Observable @MainActor
final class SteamAccount {
    private let vault: SteamVault
    private(set) var credential: SteamCredential?
    private(set) var busy = false
    private(set) var saving = false
    private(set) var remembered = false
    private(set) var issue: String?
    private(set) var challenge: CGImage?
    private(set) var loginError: String?
    var presenting = false
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(vault: SteamVault = SteamVault()) { self.vault = vault }
    var connected: Bool { credential != nil }

    func restore() async {
        guard !busy && !connected else { return }
        busy = true
        defer { busy = false }
        do {
            credential = try await vault.load()
            remembered = connected
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    func begin() {
        guard !connected, !saving, presenting else { return }
        cancel()
        let current = generation
        loginError = nil
        request = Task { [weak self] in
            do {
                let value = try await SteamBridge.login { [weak self] code in
                    guard let self, self.generation == current, self.presenting, !self.saving else { return }
                    self.challenge = code
                }
                try Task.checkCancellation()
                guard let self, self.generation == current, self.presenting else { return }
                self.challenge = nil
                self.request = nil
                await self.accept(value)
                self.presenting = false
            } catch {
                guard let self, self.generation == current, !Task.isCancelled else { return }
                self.challenge = nil
                self.loginError = error.localizedDescription
            }
        }
    }

    func accept(_ value: SteamCredential) async {
        guard !busy else { return }
        busy = true
        saving = true
        defer { busy = false; saving = false }
        do {
            try await vault.store(value)
            remembered = true
            issue = nil
        } catch {
            remembered = false
            issue = error.localizedDescription + L(" Вход действует до выхода из приложения.")
        }
        credential = value
    }

    func cancel() {
        generation &+= 1
        request?.cancel()
        request = nil
        challenge = nil
        loginError = nil
    }

    func signOut(expired: Bool = false) async {
        guard !busy else { return }
        cancel()
        busy = true
        defer { busy = false }
        do {
            try await vault.clear()
            remembered = false
            issue = expired ? L("Сеанс истёк. Войдите в Steam ещё раз.") : nil
            credential = nil
        } catch {
            issue = L("Ключ сеанса не удалён. ") + error.localizedDescription
            if expired { credential = nil }
        }
    }
}

struct SteamAccountView: View {
    let account: SteamAccount
    var body: some View {
        VStack(spacing: 17) {
            HStack {
                Text(L("Войти в Steam")).font(.title2.bold())
                Spacer()
                Button { account.cancel(); account.presenting = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.glass).buttonBorderShape(.circle).keyboardShortcut(.cancelAction)
                    .disabled(account.saving)
            }
            Group {
                if let qr = account.challenge {
                    Image(decorative: qr, scale: 1).interpolation(.none).resizable()
                        .frame(width: 222, height: 222)
                        .padding(9).background(.white, in: .rect(cornerRadius: 16))
                        .accessibilityLabel(L("QR-код Steam Guard"))
                } else if let problem = account.loginError {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle").font(.largeTitle).foregroundStyle(.secondary)
                        Text(problem)
                        Button(L("Повторить")) { account.begin() }.buttonStyle(.glass)
                    }
                } else {
                    ProgressView(account.saving ? L("Сохранение сеанса…") : L("Подключение к Steam…"))
                }
            }.frame(height: 244)
            Text(L("Отсканируйте код в Steam Guard и подтвердите вход в Liquid Engine.")).font(.body.weight(.medium))
            HStack(spacing: 6) {
                Text(L("Ключ сеанса сохранится в Связке ключей macOS."))
                    .font(.callout).foregroundStyle(.secondary)
                InfoButton(L("Как удалить ключ сеанса"), L("В настройках Liquid Engine откройте раздел Steam и нажмите «Выйти из Steam»."))
            }
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(24).frame(width: 400).interactiveDismissDisabled(account.saving)
            .onAppear { account.begin() }
            .onDisappear { account.cancel() }
    }
}
