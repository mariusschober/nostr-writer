#if canImport(Security)
import Foundation
import Security

/// Private keys in the macOS Keychain, on this device only and never synced.
///
/// Release builds use the data protection Keychain, which only this app can
/// read. A build without that entitlement falls back to the login Keychain.
public struct KeychainKeyStore: NostrKeyStoring {
    private let service: String

    public init(service: String = "com.mariusschober.nostrwriter.nostr-identity") { self.service = service }

    private func query(_ account: String, protected: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        if protected { query[kSecUseDataProtectionKeychain as String] = true }
        return query
    }

    /// The login Keychain is tried only when the protected one is impossible for this build.
    private func perform(_ operation: (_ protected: Bool) -> OSStatus) -> OSStatus {
        let status = operation(true)
        return status == errSecMissingEntitlement ? operation(false) : status
    }

    public func read(account: String) throws -> [UInt8] {
        var result: CFTypeRef?
        let status = perform { protected in
            var query = query(account, protected: protected)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            return SecItemCopyMatching(query as CFDictionary, &result)
        }
        try check(status)
        guard let data = result as? Data, data.count == 32 else { throw NostrKeyAccessError.corrupt }
        return Array(data)
    }

    public func save(_ key: [UInt8], account: String) throws {
        let status = perform { protected in
            var item = query(account, protected: protected)
            item[kSecValueData as String] = Data(key)
            item[kSecAttrLabel as String] = "Nostr Writer identity"
            if protected { item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
            return SecItemAdd(item as CFDictionary, nil)
        }
        if status == errSecDuplicateItem {
            // The account is the public key, so an existing valid item is already this key.
            guard (try? read(account: account)) != key else { return }
            throw NostrKeyAccessError.corrupt
        }
        try check(status)
    }

    public func remove(account: String) throws {
        let status = perform { SecItemDelete(query(account, protected: $0) as CFDictionary) }
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecItemNotFound: throw NostrKeyAccessError.missing
        case errSecInteractionNotAllowed, errSecInteractionRequired: throw NostrKeyAccessError.locked
        case errSecAuthFailed, errSecUserCanceled: throw NostrKeyAccessError.denied
        case errSecDecode: throw NostrKeyAccessError.corrupt
        default: throw NostrKeyAccessError.unavailable(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")
        }
    }
}
#endif
