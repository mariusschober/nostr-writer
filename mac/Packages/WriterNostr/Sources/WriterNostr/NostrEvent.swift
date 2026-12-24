import Foundation
import WriterFoundation

public enum NostrEventError: Error, Equatable, Sendable {
    /// A control character NIP-01 has no escape for. `byteOffset` is in the content.
    case forbiddenControlCharacter(UInt8, byteOffset: Int)
    case malformed(String)
    case idMismatch, invalidSignature, tooLarge(bytes: Int, limit: Int)
}

extension NostrEventError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .forbiddenControlCharacter(let code, let offset):
            "The text contains an invisible control character (U+\(String(format: "%04X", code)), at byte \(offset)) that Nostr can’t carry. Remove it to publish."
        case .malformed(let reason): "A relay sent an event that can’t be read (\(reason))."
        case .idMismatch: "A relay sent an event whose id doesn’t match its content."
        case .invalidSignature: "A relay sent an event whose signature doesn’t fit."
        case .tooLarge(let bytes, let limit): "This is \(bytes) bytes as a Nostr event; the limit is \(limit)."
        }
    }
}

/// An event before it has a signature.
public struct UnsignedEvent: Hashable, Sendable, Codable {
    public var pubkey: String
    public var createdAt: Int64
    public var kind: Int
    public var tags: [[String]]
    public var content: String

    public init(author: NostrPublicKey, createdAt: Int64, kind: Int, tags: [[String]], content: String) {
        pubkey = author.hex; self.createdAt = createdAt; self.kind = kind; self.tags = tags; self.content = content
    }

    /// Exact NIP-01 serialization: `[0,pubkey,created_at,kind,tags,content]`.
    public var canonicalBytes: [UInt8] {
        var output = Array("[0,\"\(pubkey)\",\(createdAt),\(kind),".utf8)
        CanonicalJSON.append(tags, to: &output)
        output.append(UInt8(ascii: ","))
        CanonicalJSON.append(content, to: &output)
        output.append(UInt8(ascii: "]"))
        return output
    }

    public var id: EventID {
        // A SHA-256 digest is always the 32 bytes EventID requires.
        try! EventID(bytes: Digests.sha256(canonicalBytes))
    }

    /// Unsigned JSON object, the payload of a NIP-37 draft.
    public var json: String {
        var output = Array("{\"pubkey\":\"\(pubkey)\",\"created_at\":\(createdAt),\"kind\":\(kind),\"tags\":".utf8)
        CanonicalJSON.append(tags, to: &output)
        output += Array(",\"content\":".utf8)
        CanonicalJSON.append(content, to: &output)
        output.append(UInt8(ascii: "}"))
        return String(decoding: output, as: UTF8.self)
    }

    /// Refuses text that cannot be represented, rather than quietly changing it.
    public func validateForPublishing() throws {
        for text in [content] + tags.flatMap({ $0 }) {
            for (offset, byte) in text.utf8.enumerated() where byte < 0x20 && ![0x08, 0x09, 0x0A, 0x0C, 0x0D].contains(byte) {
                throw NostrEventError.forbiddenControlCharacter(byte, byteOffset: offset)
            }
        }
    }

    public func signed(with key: NostrSecretKey) throws -> NostrEvent {
        guard key.publicKey.hex == pubkey else { throw NostrKeyError.invalidSecretKey }
        try validateForPublishing()
        let id = id
        let signature = try key.sign(id.bytes)
        guard key.publicKey.isValid(signature: signature, for: id.bytes) else { throw NostrEventError.invalidSignature }
        return NostrEvent(unsigned: self, author: key.publicKey, id: id, signature: signature)
    }

    static func parse(_ value: JSONValue) throws -> (event: UnsignedEvent, author: NostrPublicKey) {
        guard let pubkey = value["pubkey"]?.string, let author = try? NostrPublicKey(hex: pubkey) else { throw NostrEventError.malformed("pubkey") }
        guard let createdAt = value["created_at"]?.integer, createdAt >= 0 else { throw NostrEventError.malformed("created_at") }
        guard let kind = value["kind"]?.integer, (0...65535).contains(kind) else { throw NostrEventError.malformed("kind") }
        guard let content = value["content"]?.string else { throw NostrEventError.malformed("content") }
        guard let list = value["tags"]?.array, list.count <= 5000 else { throw NostrEventError.malformed("tags") }
        let tags = try list.map { tag -> [String] in
            guard let items = tag.array, items.count <= 500 else { throw NostrEventError.malformed("tags") }
            return try items.map { item in
                guard let text = item.string else { throw NostrEventError.malformed("tags") }
                return text
            }
        }
        return (UnsignedEvent(author: author, createdAt: createdAt, kind: Int(kind), tags: tags, content: content), author)
    }

    public init(json: String) throws {
        self = try Self.parse(try StrictJSONParser.parse(json.utf8)).event
    }

    /// The only tag with this name; `nil` when absent or ambiguous.
    public func uniqueTag(_ name: String) -> String? {
        let matches = tags.filter { $0.first == name }
        return matches.count == 1 && matches[0].count > 1 ? matches[0][1] : nil
    }
}

/// An event whose id and signature have been checked. There is no other way to
/// make one, so holding a `NostrEvent` means it is authentic.
public struct NostrEvent: Hashable, Sendable {
    public let unsigned: UnsignedEvent
    public let author: NostrPublicKey
    public let id: EventID
    public let signature: [UInt8]

    fileprivate init(unsigned: UnsignedEvent, author: NostrPublicKey, id: EventID, signature: [UInt8]) {
        self.unsigned = unsigned; self.author = author; self.id = id; self.signature = signature
    }

    public init(verifying json: String) throws { try self.init(verifying: try StrictJSONParser.parse(json.utf8)) }

    init(verifying value: JSONValue) throws {
        let (event, author) = try UnsignedEvent.parse(value)
        guard let idText = value["id"]?.string, let claimed = Hex.decode(idText, count: 32) else { throw NostrEventError.malformed("id") }
        guard let signatureText = value["sig"]?.string, let signature = Hex.decode(signatureText, count: 64) else { throw NostrEventError.malformed("sig") }
        let id = event.id
        guard id.bytes == claimed else { throw NostrEventError.idMismatch }
        guard author.isValid(signature: signature, for: id.bytes) else { throw NostrEventError.invalidSignature }
        self.init(unsigned: event, author: author, id: id, signature: signature)
    }

    public var kind: Int { unsigned.kind }
    public var createdAt: Int64 { unsigned.createdAt }
    public var tags: [[String]] { unsigned.tags }
    public var content: String { unsigned.content }

    /// Exact bytes sent to relays. The same event always yields the same bytes.
    public var json: String {
        "{\"id\":\"\(id.hex)\"," + unsigned.json.dropFirst().dropLast() + ",\"sig\":\"\(Hex.encode(signature))\"}"
    }

    public var expiration: Int64? { unsigned.uniqueTag("expiration").flatMap { Int64($0) } }

    /// `nil` when the kind isn't replaceable or its required `d` tag is ambiguous.
    public var replaceable: VerifiedReplaceableEvent? {
        let kinds = ReplaceableAddress.classification(of: kind)
        guard kinds.replaceable else { return nil }
        let identifier = kinds.addressable ? unsigned.uniqueTag("d") : nil
        guard let address = try? ReplaceableAddress(kind: kind, pubkey: author.bytes, dTag: identifier) else { return nil }
        return VerifiedReplaceableEvent(address: address, createdAt: createdAt, eventID: id, expiration: expiration)
    }
}
