import Foundation
import P256K

public enum NostrKeyError: Error, Equatable, Sendable {
    case invalidPublicKey, invalidSecretKey, unrecognizedText
}

extension NostrKeyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidPublicKey: "This is not a valid Nostr public key."
        case .invalidSecretKey: "This is not a valid Nostr private key."
        case .unrecognizedText: "Enter a key that starts with nsec or npub, or 64 hexadecimal characters."
        }
    }
}

/// An x-only secp256k1 public key that is known to lie on the curve.
public struct NostrPublicKey: Hashable, Sendable, CustomStringConvertible {
    public let bytes: [UInt8]

    public init(bytes: [UInt8]) throws {
        guard bytes.count == 32,
              (try? P256K.KeyAgreement.PublicKey(dataRepresentation: [0x02] + bytes)) != nil
        else { throw NostrKeyError.invalidPublicKey }
        self.bytes = bytes
    }

    public init(hex: String) throws {
        guard let bytes = Hex.decode(hex, count: 32) else { throw NostrKeyError.invalidPublicKey }
        try self.init(bytes: bytes)
    }

    public var hex: String { Hex.encode(bytes) }
    public var npub: String { NIP19.npub(self) }
    public var description: String { npub }

    /// BIP-340 verification over the raw 32-byte event id.
    func isValid(signature: [UInt8], for message: [UInt8]) -> Bool {
        guard message.count == 32, signature.count == 64,
              let signature = try? P256K.Schnorr.SchnorrSignature(dataRepresentation: signature) else { return false }
        var message = message
        return P256K.Schnorr.XonlyKey(dataRepresentation: bytes).isValid(signature, for: &message)
    }
}

/// A private key. It never prints itself, never encodes itself, and clears its
/// own buffer when the last reference goes away.
public final class NostrSecretKey: Sendable, CustomStringConvertible, CustomReflectable {
    private nonisolated(unsafe) let storage: UnsafeMutableRawBufferPointer
    public let publicKey: NostrPublicKey

    public init(bytes: [UInt8]) throws {
        guard bytes.count == 32, let key = try? P256K.Schnorr.PrivateKey(dataRepresentation: bytes) else {
            throw NostrKeyError.invalidSecretKey
        }
        publicKey = try NostrPublicKey(bytes: key.xonly.bytes)
        storage = .allocate(byteCount: 32, alignment: 1)
        storage.copyBytes(from: bytes)
    }

    deinit {
        for index in storage.indices { storage[index] = 0 }
        storage.deallocate()
    }

    public static func generate() -> NostrSecretKey {
        while true {
            // A uniform 32-byte string falls outside the group order about once in 2^128 draws.
            if let key = try? NostrSecretKey(bytes: SecureRandom.bytes(32)) { return key }
        }
    }

    /// Accepts an nsec or 64 hexadecimal characters, as people paste them.
    public static func parse(_ text: String) throws -> NostrSecretKey {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .secretKey(let bytes)? = try? NIP19.decode(text) { return try NostrSecretKey(bytes: bytes) }
        guard let bytes = Hex.decode(text.lowercased(), count: 32) else { throw NostrKeyError.unrecognizedText }
        return try NostrSecretKey(bytes: bytes)
    }

    /// For the Keychain and for an export the author explicitly asked for.
    public func withBytes<R>(_ body: ([UInt8]) throws -> R) rethrows -> R { try body(Array(storage)) }
    public var nsec: String { withBytes { NIP19.nsec($0) } }

    func sign(_ message: [UInt8], auxiliary: [UInt8] = SecureRandom.bytes(32)) throws -> [UInt8] {
        try withBytes { bytes in
            let key = try P256K.Schnorr.PrivateKey(dataRepresentation: bytes)
            var message = message
            var auxiliary = auxiliary
            return Array(try key.signature(message: &message, auxiliaryRand: &auxiliary, strict: true).dataRepresentation)
        }
    }

    /// The raw shared x coordinate that NIP-44 asks for, not a hash of the point.
    func sharedX(with other: NostrPublicKey) throws -> [UInt8] {
        try withBytes { bytes in
            let key = try P256K.KeyAgreement.PrivateKey(dataRepresentation: bytes)
            let point = try P256K.KeyAgreement.PublicKey(dataRepresentation: [0x02] + other.bytes)
            return key.sharedSecretFromKeyAgreement(with: point, format: .compressed).withUnsafeBytes { Array($0.dropFirst()) }
        }
    }

    public var description: String { "NostrSecretKey(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
