import Foundation
import WriterFoundation

public enum NIP19Error: Error, Equatable, Sendable { case invalidEncoding, invalidPayload, unsupportedPrefix(String) }

/// Bech32 links and keys that people copy between Nostr apps.
public enum NIP19 {
    public enum Entity: Equatable, Sendable {
        case publicKey(NostrPublicKey)
        case secretKey([UInt8])
        case note(EventID)
        case profile(NostrPublicKey, relays: [String])
        case event(EventID, relays: [String], author: NostrPublicKey?, kind: UInt32?)
        case address(identifier: String, relays: [String], author: NostrPublicKey, kind: UInt32)
    }

    static let maximumLength = 5000

    public static func npub(_ key: NostrPublicKey) -> String { Bech32.encode("npub", key.bytes) }
    public static func nprofile(_ key: NostrPublicKey, relays: [String]) -> String { encode("nprofile", [(0, key.bytes)] + relayFields(relays)) }
    static func nsec(_ bytes: [UInt8]) -> String { Bech32.encode("nsec", bytes) }

    /// Exact, immutable version of something published.
    public static func nevent(_ event: NostrEvent, relays: [String]) -> String {
        encode("nevent", [(0, event.id.bytes)] + relayFields(relays) + [(2, event.author.bytes), (3, bigEndian(UInt32(event.kind)))])
    }

    /// Editable article address, which always resolves to the newest version.
    public static func naddr(identifier: String, author: NostrPublicKey, kind: UInt32, relays: [String]) -> String {
        encode("naddr", [(0, Array(identifier.utf8))] + relayFields(relays) + [(2, author.bytes), (3, bigEndian(kind))])
    }

    private static func relayFields(_ relays: [String]) -> [(UInt8, [UInt8])] {
        relays.prefix(3).map { (1, Array($0.utf8)) }.filter { $0.1.count <= 255 }
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }

    private static func encode(_ prefix: String, _ fields: [(UInt8, [UInt8])]) -> String {
        Bech32.encode(prefix, fields.flatMap { field -> [UInt8] in
            precondition(field.1.count <= 255, "NIP-19 fields carry a one-byte length")
            return [field.0, UInt8(field.1.count)] + field.1
        })
    }

    public static func decode(_ text: String) throws -> Entity {
        var text = text
        if text.lowercased().hasPrefix("nostr:") { text.removeFirst(6) }
        guard text.utf8.count <= maximumLength else { throw NIP19Error.invalidEncoding }
        let (prefix, bytes) = try Bech32.decode(text)
        switch prefix {
        case "npub": return .publicKey(try NostrPublicKey(bytes: bytes))
        case "nsec":
            guard bytes.count == 32 else { throw NIP19Error.invalidPayload }
            return .secretKey(bytes)
        case "note": return .note(try EventID(bytes: bytes))
        case "nprofile", "nevent", "naddr": break
        default: throw NIP19Error.unsupportedPrefix(prefix)
        }
        var special: [UInt8]?, relays: [String] = [], author: NostrPublicKey?, kind: UInt32?
        var index = 0
        while index < bytes.count {
            guard index + 2 <= bytes.count, index + 2 + Int(bytes[index + 1]) <= bytes.count else { throw NIP19Error.invalidPayload }
            let field = Array(bytes[(index + 2)..<(index + 2 + Int(bytes[index + 1]))])
            switch bytes[index] {
            case 0:
                guard special == nil else { throw NIP19Error.invalidPayload }
                special = field
            case 1: if let relay = String(exactUTF8: field) { relays.append(relay) }
            case 2: author = try NostrPublicKey(bytes: field)
            case 3:
                guard field.count == 4 else { throw NIP19Error.invalidPayload }
                kind = field.reduce(0) { $0 << 8 | UInt32($1) }
            default: break // Unknown fields are ignored, as NIP-19 asks.
            }
            index += 2 + field.count
        }
        guard let special else { throw NIP19Error.invalidPayload }
        switch prefix {
        case "nprofile": return .profile(try NostrPublicKey(bytes: special), relays: relays)
        case "nevent": return .event(try EventID(bytes: special), relays: relays, author: author, kind: kind)
        default:
            guard let author, let kind, let identifier = String(exactUTF8: special) else { throw NIP19Error.invalidPayload }
            return .address(identifier: identifier, relays: relays, author: author, kind: kind)
        }
    }
}

enum Bech32 {
    private static let alphabet = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)

    private static func checksum(_ values: [UInt8]) -> UInt32 {
        let generators: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]
        var sum: UInt32 = 1
        for value in values {
            let top = sum >> 25
            sum = (sum & 0x1ffffff) << 5 ^ UInt32(value)
            for (index, generator) in generators.enumerated() where top >> index & 1 == 1 { sum ^= generator }
        }
        return sum
    }

    private static func expand(_ prefix: [UInt8]) -> [UInt8] { prefix.map { $0 >> 5 } + [0] + prefix.map { $0 & 31 } }

    static func encode(_ prefix: String, _ bytes: [UInt8]) -> String {
        var values: [UInt8] = [], buffer: UInt32 = 0, bits = 0
        for byte in bytes {
            buffer = (buffer << 8 | UInt32(byte)) & 0xFFFF
            bits += 8
            while bits >= 5 { bits -= 5; values.append(UInt8(buffer >> bits & 31)) }
        }
        if bits > 0 { values.append(UInt8(buffer << (5 - bits) & 31)) }
        let sum = checksum(expand(Array(prefix.utf8)) + values + [0, 0, 0, 0, 0, 0]) ^ 1
        values += (0..<6).map { UInt8(sum >> (5 * (5 - $0)) & 31) }
        return prefix + "1" + String(decoding: values.map { alphabet[Int($0)] }, as: UTF8.self)
    }

    static func decode(_ text: String) throws -> (prefix: String, bytes: [UInt8]) {
        guard text == text.lowercased() || text == text.uppercased() else { throw NIP19Error.invalidEncoding }
        let characters = Array(text.lowercased().utf8)
        guard let separator = characters.lastIndex(of: UInt8(ascii: "1")), separator > 0, characters.count - separator > 6 else { throw NIP19Error.invalidEncoding }
        let prefix = Array(characters[..<separator])
        let values = try characters[(separator + 1)...].map { character -> UInt8 in
            guard let value = alphabet.firstIndex(of: character) else { throw NIP19Error.invalidEncoding }
            return UInt8(value)
        }
        guard checksum(expand(prefix) + values) == 1 else { throw NIP19Error.invalidEncoding }
        var bytes: [UInt8] = [], buffer: UInt32 = 0, bits = 0
        for value in values.dropLast(6) {
            buffer = (buffer << 5 | UInt32(value)) & 0xFFF
            bits += 5
            if bits >= 8 { bits -= 8; bytes.append(UInt8(buffer >> bits & 255)) }
        }
        guard bits < 5, buffer & (1 << bits - 1) == 0 else { throw NIP19Error.invalidEncoding }
        return (String(decoding: prefix, as: UTF8.self), bytes)
    }
}
