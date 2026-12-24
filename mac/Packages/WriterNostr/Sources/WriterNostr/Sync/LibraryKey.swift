import Foundation
import WriterFoundation

/// The key that opens every copy of the library. It is made on this Mac, lies in
/// its Keychain and on the author's sheet of paper, and has nothing to do with
/// the name articles are published under.
///
/// The 32 bytes are never used themselves. What a relay may keep for decades must
/// not open one day because the signing key was worked out from its public half.
public struct LibraryKey: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public static let prefix = "nwlib"
    let secret: [UInt8]
    /// Signs. Its public half is the author of everything on relays.
    public let signer: NostrSecretKey
    /// Closes the words, as the conversation key of NIP-44.
    let sealing: [UInt8]
    let addressing: [UInt8]

    public init(bytes: [UInt8]) throws {
        guard bytes.count == 32 else { throw NostrKeyError.invalidSecretKey }
        secret = bytes
        func derived(_ label: String) -> [UInt8] { Digests.hmac(key: bytes, message: Array("nostr-writer/\(label)".utf8)) }
        signer = try (try? NostrSecretKey(bytes: derived("sign/v1"))) ?? NostrSecretKey(bytes: derived("sign/v1/1"))
        sealing = derived("seal/v1"); addressing = derived("address/v1")
    }

    public static func make() -> LibraryKey {
        while true { if let key = try? LibraryKey(bytes: SecureRandom.bytes(32)) { return key } }
    }

    public static func == (one: LibraryKey, other: LibraryKey) -> Bool { one.secret == other.secret }
    public var publicKey: NostrPublicKey { signer.publicKey }
    public func withBytes<R>(_ body: ([UInt8]) throws -> R) rethrows -> R { try body(secret) }
    public var description: String { "LibraryKey(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: []) }

    // MARK: Closing

    public func seal(_ bytes: [UInt8]) throws -> String { try NIP44.encrypt(bytes, conversationKey: sealing) }
    public func open(_ payload: String) throws -> [UInt8] { try NIP44.decrypt(payload, conversationKey: sealing) }

    /// The name of a drawer on a relay. Without the key it says nothing.
    func address(_ what: String, _ text: String, _ mac: String, _ part: String) -> String {
        Hex.encode(Digests.hmac(key: addressing, message: Array("\(what)|\(text)|\(mac)|\(part)".utf8)))
    }

    // MARK: On paper

    public var code: String { Bech32.encode(Self.prefix, secret) }
    /// As it stands on the sheet: the beginning, then groups of four.
    public var groups: [String] {
        let letters = Array(code.dropFirst(Self.prefix.count + 1))
        return [Self.prefix + "1"] + stride(from: 0, to: letters.count, by: 4).map { String(letters[$0..<min($0 + 4, letters.count)]) }
    }

    public enum CodeProblem: Error, Equatable, Sendable, LocalizedError {
        /// Places in what was typed, without spaces.
        case wrongLetters([Int]), tooShort, wrongSum, otherKind
        public var errorDescription: String? {
            switch self {
            case .wrongLetters: "A letter that can’t occur in a code is marked."
            case .tooShort: "There are letters missing."
            case .wrongSum: "One of these letters isn’t right. Compare group by group."
            case .otherKind: "This isn’t the code of a recovery sheet. It begins with nwlib1."
            }
        }
    }

    /// As people type it: capitals, spaces and line breaks don't matter.
    public init(code: String) throws {
        let letters = code.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        let known = Self.prefix + "1"
        guard letters.hasPrefix(known) || known.hasPrefix(letters) else { throw CodeProblem.otherKind }
        let wrong = letters.enumerated().dropFirst(known.count).filter { !"qpzry9x8gf2tvdw0s3jn54khce6mua7l".contains($0.element) }.map(\.offset)
        guard wrong.isEmpty else { throw CodeProblem.wrongLetters(wrong) }
        guard letters.count >= 64 else { throw CodeProblem.tooShort }
        guard let (prefix, bytes) = try? Bech32.decode(letters), prefix == Self.prefix, bytes.count == 32 else { throw CodeProblem.wrongSum }
        try self.init(bytes: bytes)
    }
}

/// What the square on the sheet holds: the code, then one relay on each line.
public struct RecoverySheet: Equatable, Sendable {
    public let key: LibraryKey
    public let relays: [String]
    public init(key: LibraryKey, relays: [String]) { self.key = key; self.relays = relays }
    public var square: String { ([key.code] + relays).joined(separator: "\n") }
    public init(square: String) throws {
        let lines = square.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        key = try LibraryKey(code: lines.first ?? "")
        relays = lines.dropFirst().prefix(20).compactMap { try? RelaySettings.normalized($0) }
    }
}
