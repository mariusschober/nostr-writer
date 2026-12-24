import Foundation

/// The two places a Mac keeps passwords in. The protected one answers only to
/// builds Apple gave the right to it; the login Keychain answers to every build.
enum KeychainPlace: Sendable { case protected, login }

enum KeychainProblem: Error, Equatable {
    /// This build may not use the protected Keychain.
    case unentitled
    case duplicate
    case access(NostrKeyAccessError)
}

/// The three Keychain calls the store needs, so that its decisions can be
/// tested without anybody's Keychain.
protocol KeychainCalls: Sendable {
    func read(_ account: String, from place: KeychainPlace) throws -> [UInt8]
    func add(_ key: [UInt8], _ account: String, to place: KeychainPlace) throws
    func delete(_ account: String, from place: KeychainPlace) throws
}

/// Private keys in the macOS Keychain, on this device only and never synced.
///
/// A key is found wherever an earlier build put it: signing changes over the life
/// of an app, and with it the Keychain a build may use.
public struct KeychainKeyStore: NostrKeyStoring {
    private let calls: any KeychainCalls

    init(calls: any KeychainCalls) { self.calls = calls }

    public func read(account: String) throws -> [UInt8] {
        do { return try valid(calls.read(account, from: .protected)) }
        catch KeychainProblem.unentitled { return try login(account) }
        catch KeychainProblem.access(.missing) {
            let key = try login(account)
            // From now on the protected place has it too. The old one stays, for older builds.
            if (try? calls.add(key, account, to: .protected)) != nil, (try? calls.read(account, from: .protected)) != key {
                try? calls.delete(account, from: .protected)
            }
            return key
        } catch { throw Self.plain(error) }
    }

    public func save(_ key: [UInt8], account: String) throws {
        do {
            do { try calls.add(key, account, to: .protected) }
            catch KeychainProblem.unentitled { try calls.add(key, account, to: .login) }
        } catch KeychainProblem.duplicate {
            // The account is the public key, so an existing valid item is already this key.
            guard (try? read(account: account)) != key else { return }
            throw NostrKeyAccessError.corrupt
        } catch { throw Self.plain(error) }
    }

    /// Removes the key from both places. A place that never had it is fine.
    public func remove(account: String) throws {
        var problem: (any Error)?
        for place in [KeychainPlace.protected, .login] {
            do { try calls.delete(account, from: place) }
            catch KeychainProblem.unentitled, KeychainProblem.access(.missing) {}
            catch { problem = problem ?? Self.plain(error) }
        }
        if let problem { throw problem }
    }

    private func login(_ account: String) throws -> [UInt8] {
        do { return try valid(calls.read(account, from: .login)) } catch { throw Self.plain(error) }
    }

    private func valid(_ key: [UInt8]) throws -> [UInt8] {
        guard key.count == 32 else { throw NostrKeyAccessError.corrupt }
        return key
    }

    private static func plain(_ error: any Error) -> any Error {
        switch error {
        case KeychainProblem.access(let reason): reason
        case KeychainProblem.unentitled: NostrKeyAccessError.unavailable("not allowed for this build")
        case KeychainProblem.duplicate: NostrKeyAccessError.corrupt
        default: error
        }
    }
}

#if canImport(Security)
import Security

extension KeychainKeyStore {
    /// - Parameter label: what the Mac calls the item when it asks about it.
    public init(service: String = "com.mariusschober.nostrwriter.nostr-identity", label: String = "Nostr Writer identity") {
        self.init(calls: SystemKeychain(service: service, label: label))
    }
}

private struct SystemKeychain: KeychainCalls {
    let service: String
    let label: String

    private func query(_ account: String, _ place: KeychainPlace) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        if place == .protected { query[kSecUseDataProtectionKeychain as String] = true }
        return query
    }

    func read(_ account: String, from place: KeychainPlace) throws -> [UInt8] {
        var query = query(account, place), result: CFTypeRef?
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        try check(SecItemCopyMatching(query as CFDictionary, &result))
        guard let data = result as? Data else { throw KeychainProblem.access(.corrupt) }
        return Array(data)
    }

    func add(_ key: [UInt8], _ account: String, to place: KeychainPlace) throws {
        var item = query(account, place)
        item[kSecValueData as String] = Data(key)
        item[kSecAttrLabel as String] = label
        if place == .protected { item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    func delete(_ account: String, from place: KeychainPlace) throws { try check(SecItemDelete(query(account, place) as CFDictionary)) }

    private func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecMissingEntitlement: throw KeychainProblem.unentitled
        case errSecDuplicateItem: throw KeychainProblem.duplicate
        case errSecItemNotFound: throw KeychainProblem.access(.missing)
        case errSecInteractionNotAllowed, errSecInteractionRequired: throw KeychainProblem.access(.locked)
        case errSecAuthFailed, errSecUserCanceled: throw KeychainProblem.access(.denied)
        case errSecDecode: throw KeychainProblem.access(.corrupt)
        default: throw KeychainProblem.access(.unavailable(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"))
        }
    }
}
#endif
