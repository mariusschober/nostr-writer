import Foundation
import WriterFoundation

/// The public half of an identity. Views only ever see this.
public struct NostrIdentity: Codable, Hashable, Sendable, Identifiable {
    /// Derived from the public key, so restoring a key also restores its jobs.
    public let id: UUID
    public let publicKeyHex: String
    public var label: String
    /// False for an npub that was added to follow along, or whose key was removed.
    public var canSign: Bool

    init(_ key: NostrPublicKey, label: String, canSign: Bool) {
        let digest = Digests.sha256(Array("nostr-writer-identity".utf8) + key.bytes)
        id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        publicKeyHex = key.hex; self.label = label; self.canSign = canSign
    }

    public var publicKey: NostrPublicKey { get throws { try NostrPublicKey(hex: publicKeyHex) } }
    public var npub: String { (try? publicKey.npub) ?? publicKeyHex }
}

/// Why a stored key couldn't be used. None of these ever leads to a new key.
public enum NostrKeyAccessError: Error, Equatable, Sendable {
    case missing, locked, denied, corrupt, readOnly, unavailable(String)
}

extension NostrKeyAccessError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missing: "The private key for this identity isn't in your Keychain. Import it again to continue."
        case .locked: "Your Keychain is locked. Unlock your Mac and try again."
        case .denied: "macOS denied access to the private key."
        case .corrupt: "The stored private key is damaged or belongs to another identity. It was not changed."
        case .readOnly: "This identity has no private key here, so it can't publish or read encrypted drafts."
        case .unavailable(let reason): "The Keychain isn't available (\(reason))."
        }
    }
}

public protocol NostrKeyStoring: Sendable {
    func read(account: String) throws -> [UInt8]
    func save(_ key: [UInt8], account: String) throws
    func remove(account: String) throws
}

/// Keeps private keys inside one actor. Everything outside asks it to sign,
/// encrypt or decrypt, and never holds the key.
public actor NostrIdentityVault {
    private struct File: Codable { var identities: [NostrIdentity] = []; var active: UUID? }
    private static let name = "identities.json"

    private let folder: DurableFolder
    private let keys: any NostrKeyStoring
    private var file: File

    public init(folder: DurableFolder, keys: any NostrKeyStoring) throws {
        self.folder = folder; self.keys = keys
        file = try folder.load(File.self, from: Self.name) ?? File()
    }

    public var identities: [NostrIdentity] { file.identities }
    public var active: NostrIdentity? { file.identities.first { $0.id == file.active } }
    public func identity(_ id: UUID) -> NostrIdentity? { file.identities.first { $0.id == id } }

    private func commit(_ change: (inout File) -> Void) throws {
        var next = file
        change(&next)
        try folder.save(next, to: Self.name)
        file = next
    }

    /// Stores the key first, reads it back, and only then lists the identity.
    @discardableResult
    public func add(_ key: NostrSecretKey, label: String) throws -> NostrIdentity {
        let identity = NostrIdentity(key.publicKey, label: label, canSign: true)
        try key.withBytes { try keys.save($0, account: identity.publicKeyHex) }
        _ = try secretKey(for: identity)
        try insert(identity)
        return identity
    }

    @discardableResult
    public func addReadOnly(_ key: NostrPublicKey, label: String) throws -> NostrIdentity {
        let identity = NostrIdentity(key, label: label, canSign: false)
        if let existing = self.identity(identity.id), existing.canSign { return existing }
        try insert(identity)
        return identity
    }

    private func insert(_ identity: NostrIdentity) throws {
        try commit { file in
            if let index = file.identities.firstIndex(where: { $0.id == identity.id }) { file.identities[index] = identity }
            else { file.identities.append(identity) }
            file.active = identity.id
        }
    }

    public func activate(_ id: UUID) throws {
        guard identity(id) != nil else { throw NostrKeyAccessError.missing }
        try commit { $0.active = id }
    }

    public func rename(_ id: UUID, to label: String) throws {
        try commit { file in
            if let index = file.identities.firstIndex(where: { $0.id == id }) { file.identities[index].label = label }
        }
    }

    /// Deletes the key from this Mac. Anything already published stays public.
    public func remove(_ id: UUID) throws {
        guard let identity = identity(id) else { return }
        if identity.canSign { try keys.remove(account: identity.publicKeyHex) }
        try commit { file in
            file.identities.removeAll { $0.id == id }
            if file.active == id { file.active = file.identities.first?.id }
        }
    }

    /// Only for a backup the author asked for.
    public func exportSecret(_ id: UUID) throws -> String { try secretKey(for: id).nsec }

    public func sign(_ event: UnsignedEvent, as id: UUID) throws -> NostrEvent { try event.signed(with: secretKey(for: id)) }
    /// Answers one relay's question who is there.
    public func login(to relay: RelayURL, challenge: String, as id: UUID) throws -> NostrEvent {
        let key = try secretKey(for: id)
        return try RelayLists.authentication(author: key.publicKey, relay: relay, challenge: challenge, now: Clock.now()).signed(with: key)
    }
    public func encryptToSelf(_ text: String, as id: UUID) throws -> String { try NIP44.encryptToSelf(text, with: secretKey(for: id)) }
    public func decryptFromSelf(_ payload: String, as id: UUID) throws -> String { try NIP44.decryptFromSelf(payload, with: secretKey(for: id)) }

    private func secretKey(for id: UUID) throws -> NostrSecretKey {
        guard let identity = identity(id) else { throw NostrKeyAccessError.missing }
        return try secretKey(for: identity)
    }

    private func secretKey(for identity: NostrIdentity) throws -> NostrSecretKey {
        guard identity.canSign else { throw NostrKeyAccessError.readOnly }
        let bytes = try keys.read(account: identity.publicKeyHex)
        guard let key = try? NostrSecretKey(bytes: bytes), key.publicKey.hex == identity.publicKeyHex else { throw NostrKeyAccessError.corrupt }
        return key
    }
}

#if DEBUG
/// For tests and previews.
public final class MemoryKeyStore: NostrKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: [UInt8]] = [:]
    private var failure: NostrKeyAccessError?
    public init() {}
    public func fail(with error: NostrKeyAccessError?) { lock.withLock { failure = error } }
    public func read(account: String) throws -> [UInt8] {
        try lock.withLock {
            if let failure { throw failure }
            guard let value = values[account] else { throw NostrKeyAccessError.missing }
            return value
        }
    }
    public func save(_ key: [UInt8], account: String) throws { try lock.withLock { if let failure { throw failure }; values[account] = key } }
    public func remove(account: String) throws { lock.withLock { values[account] = nil } }
}
#endif
