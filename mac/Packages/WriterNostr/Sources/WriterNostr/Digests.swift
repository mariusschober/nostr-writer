import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// CryptoKit stays in this file so its names never meet P256K's own `SHA256`.
enum Digests {
    static func sha256(_ bytes: some DataProtocol) -> [UInt8] { Array(SHA256.hash(data: bytes)) }

    static func hkdfExtract(salt: [UInt8], input: [UInt8]) -> [UInt8] {
        Array(HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: input), salt: salt))
    }

    static func hkdfExpand(key: [UInt8], info: [UInt8], count: Int) -> [UInt8] {
        HKDF<SHA256>.expand(pseudoRandomKey: SymmetricKey(data: key), info: info, outputByteCount: count).withUnsafeBytes { Array($0) }
    }

    static func hmac(key: [UInt8], message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    /// Constant-time comparison, supplied by CryptoKit.
    static func isValidHMAC(_ code: [UInt8], key: [UInt8], message: [UInt8]) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: message, using: SymmetricKey(data: key))
    }
}

public enum SecureRandom {
    public static func bytes(_ count: Int) -> [UInt8] {
        // SystemRandomNumberGenerator is the platform CSPRNG on macOS and Linux.
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }
}

public enum Hex {
    public static func encode(_ bytes: some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var output: [UInt8] = []
        for byte in bytes { output.append(digits[Int(byte >> 4)]); output.append(digits[Int(byte & 15)]) }
        return String(decoding: output, as: UTF8.self)
    }

    /// Lowercase only, as NIP-01 requires on the wire.
    static func decode(_ text: String, count: Int) -> [UInt8]? {
        let characters = Array(text.utf8)
        guard characters.count == count * 2 else { return nil }
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: byte - 0x30
            case 0x61...0x66: byte - 0x61 + 10
            default: nil
            }
        }
        var output: [UInt8] = []
        for index in stride(from: 0, to: characters.count, by: 2) {
            guard let high = digit(characters[index]), let low = digit(characters[index + 1]) else { return nil }
            output.append(high << 4 | low)
        }
        return output
    }
}

extension String {
    /// `String(validating:as:)` needs macOS 15. Repair changes bytes, so equality means the input was valid.
    init?(exactUTF8 bytes: [UInt8]) {
        self.init(decoding: bytes, as: UTF8.self)
        guard utf8.elementsEqual(bytes) else { return nil }
    }
}
