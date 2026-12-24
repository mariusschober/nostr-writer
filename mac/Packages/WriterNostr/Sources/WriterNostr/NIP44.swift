import CryptoSwift
import Foundation
import WriterFoundation

public enum NIP44Error: Error, Equatable, Sendable {
    case unsupportedVersion, malformedPayload
    /// Wrong key, altered bytes or bad padding. The cases are not told apart,
    /// because the difference would help someone probing the key.
    case authenticationFailed
}

extension NIP44Error: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion: "This was encrypted with a method Nostr Writer doesn’t support."
        case .malformedPayload: "The encrypted data is damaged."
        case .authenticationFailed: "The encrypted data doesn’t match this identity, or it was changed."
        }
    }
}

/// NIP-44 version 2 encryption.
public enum NIP44 {
    struct MessageKeys: Equatable { let cipher: [UInt8], nonce: [UInt8], authentication: [UInt8] }

    static func conversationKey(_ secret: NostrSecretKey, _ other: NostrPublicKey) throws -> [UInt8] {
        Digests.hkdfExtract(salt: Array("nip44-v2".utf8), input: try secret.sharedX(with: other))
    }

    static func messageKeys(conversationKey: [UInt8], nonce: [UInt8]) -> MessageKeys {
        let bytes = Digests.hkdfExpand(key: conversationKey, info: nonce, count: 76)
        return MessageKeys(cipher: Array(bytes[0..<32]), nonce: Array(bytes[32..<44]), authentication: Array(bytes[44..<76]))
    }

    static func encrypt(_ plaintext: [UInt8], conversationKey: [UInt8], nonce: [UInt8] = SecureRandom.bytes(32),
                        limits: NIP44Limits = .standard) throws -> String {
        let framing = try NIP44Lengths.framing(plaintextByteCount: UInt64(plaintext.count), limits: limits)
        let keys = messageKeys(conversationKey: conversationKey, nonce: nonce)
        var padded = try NIP44Lengths.encodeLengthPrefix(plaintextLength: UInt64(plaintext.count)) + plaintext
        padded += [UInt8](repeating: 0, count: Int(framing.ciphertextByteCount) - padded.count)
        let ciphertext = try ChaCha20(key: keys.cipher, iv: keys.nonce).encrypt(padded)
        let code = Digests.hmac(key: keys.authentication, message: nonce + ciphertext)
        return Data([2] + nonce + ciphertext + code).base64EncodedString()
    }

    static func decrypt(_ payload: String, conversationKey: [UInt8], limits: NIP44Limits = .standard) throws -> [UInt8] {
        guard !payload.utf8.starts(with: "#".utf8) else { throw NIP44Error.unsupportedVersion }
        guard payload.utf8.count >= 132, UInt64(payload.utf8.count) <= limits.outerWireCap else { throw NIP44Error.malformedPayload }
        guard let data = Data(base64Encoded: payload), data.base64EncodedString() == payload, data.count >= 99 else { throw NIP44Error.malformedPayload }
        let bytes = Array(data)
        guard bytes[0] == 2 else { throw NIP44Error.unsupportedVersion }
        let nonce = Array(bytes[1..<33]), ciphertext = Array(bytes[33..<(bytes.count - 32)]), code = Array(bytes.suffix(32))
        let keys = messageKeys(conversationKey: conversationKey, nonce: nonce)
        guard Digests.isValidHMAC(code, key: keys.authentication, message: nonce + ciphertext) else { throw NIP44Error.authenticationFailed }
        let padded = try ChaCha20(key: keys.cipher, iv: keys.nonce).decrypt(ciphertext)
        guard let (prefix, length) = try? NIP44Lengths.decodeLengthPrefix(padded[...]),
              let expected = try? NIP44Lengths.paddedLength(of: length),
              UInt64(padded.count) == UInt64(prefix) + expected,
              padded[(prefix + Int(length))...].allSatisfy({ $0 == 0 }) else { throw NIP44Error.authenticationFailed }
        guard length <= limits.applicationPlaintextCap else {
            throw NIP44LengthError.plaintextAboveApplicationCap(bytes: length, cap: limits.applicationPlaintextCap)
        }
        return Array(padded[prefix..<(prefix + Int(length))])
    }

    public static func encryptToSelf(_ text: String, with key: NostrSecretKey) throws -> String {
        try encrypt(Array(text.utf8), conversationKey: conversationKey(key, key.publicKey))
    }

    public static func decryptFromSelf(_ payload: String, with key: NostrSecretKey) throws -> String {
        let bytes = try decrypt(payload, conversationKey: conversationKey(key, key.publicKey))
        guard let text = String(exactUTF8: bytes) else { throw NIP44Error.malformedPayload }
        return text
    }
}
