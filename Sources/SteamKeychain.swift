import Foundation
import Security

struct SteamCredential: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let username: String
    let token: String

    var description: String { "SteamCredential(<скрыто>)" }
    var debugDescription: String { description }

    fileprivate var isValid: Bool {
        [username, token].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                $0.rangeOfCharacter(from: .controlCharacters) == nil
        }
    }
}

// Use the macOS file-based keychain and its default application ACL. Neither
// iCloud synchronization nor the entitlement-based data protection store is
// enabled. Both private fields live in the encrypted value, never in metadata.
// Call off the main thread: macOS may request permission to access the item.
enum SteamKeychain {
    private static var identity: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.liquidengine.wallpapers.steam",
         kSecAttrAccount as String: "session"]
    }

    static func read() throws -> SteamCredential? {
        var query = identity
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.status(status) }
        guard let data = result as? Data,
              let value = try? JSONDecoder().decode(SteamCredential.self, from: data),
              value.isValid else { throw Failure.invalid }
        return value
    }

    static func save(_ value: SteamCredential) throws {
        guard value.isValid, let data = try? JSONEncoder().encode(value) else { throw Failure.invalid }
        var attributes = identity
        attributes[kSecAttrLabel as String] = "Liquid Engine — Steam"
        attributes[kSecValueData as String] = data
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Preserve the item's ACL and the previous session if updating fails.
            let changes = [kSecValueData as String: data]
            status = SecItemUpdate(identity as CFDictionary, changes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure.status(status) }
    }

    static func remove() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.status(status) }
    }

    private enum Failure: LocalizedError {
        case invalid
        case status(OSStatus)

        var errorDescription: String? {
            switch self {
            case .invalid, .status(errSecDecode):
                return L("Данные сеанса Steam повреждены. Войдите в Steam заново.")
            case .status(errSecUserCanceled):
                return L("Запрос доступа к Связке ключей отменён.")
            case .status(errSecAuthFailed), .status(errSecMissingEntitlement):
                return L("macOS не разрешила Liquid Engine доступ к сеансу Steam в Связке ключей.")
            case .status(errSecInteractionNotAllowed), .status(errSecInteractionRequired):
                return L("Разблокируйте Связку ключей и повторите попытку.")
            case .status(errSecNotAvailable), .status(errSecNoDefaultKeychain), .status(errSecNoSuchKeychain):
                return L("Локальная Связка ключей недоступна. Проверьте её настройки в macOS.")
            case .status(errSecReadOnly):
                return L("Связка ключей доступна только для чтения.")
            case .status(errSecDiskFull):
                return L("Недостаточно места на диске для изменения Связки ключей.")
            case .status(let code):
                return L("Ошибка Связки ключей при работе с сеансом Steam (код {0}).", code)
            }
        }
    }
}
