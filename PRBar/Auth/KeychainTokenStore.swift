import Foundation
import Security

/// Stores the token as a generic password item in the Keychain.
struct KeychainTokenStore: TokenStore {
    /// The Keychain service the app uses.
    static let defaultService = "dev.kylejs.prbar"

    struct KeychainError: Error, Equatable, CustomStringConvertible {
        let status: OSStatus

        var description: String {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "Keychain error \(status): \(message)"
        }
    }

    let service: String
    let account: String

    init(service: String = KeychainTokenStore.defaultService, account: String = "github-token") {
        self.service = service
        self.account = account
    }

    private var identity: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    /// The query `save` passes to `SecItemAdd`.
    ///
    /// What this does for PR Bar, which is ad hoc signed with no team and no
    /// `keychain-access-groups` entitlement: there is no
    /// `kSecUseDataProtectionKeychain`, so the item goes in the login keychain
    /// (the legacy, file-based keychain). That keychain does not apply
    /// `kSecAttrAccessible`: the item is readable whenever the login keychain
    /// is unlocked, whatever class is set here. The attribute is kept so the
    /// intent is recorded and takes effect if the app ever moves to the data
    /// protection keychain, which needs a team ID and an entitlement and so
    /// fails here with `errSecMissingEntitlement`. `kSecAttrSynchronizable`
    /// is false, and the login keychain never syncs to iCloud anyway.
    func addQuery(for data: Data) -> [String: Any] {
        var add = identity
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return add
    }

    func save(_ token: String) throws {
        let data = Data(token.utf8)
        var status = SecItemAdd(addQuery(for: data) as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Replace the existing token.
            let update: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            ]
            status = SecItemUpdate(identity as CFDictionary, update as CFDictionary)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func read() throws -> String? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}
