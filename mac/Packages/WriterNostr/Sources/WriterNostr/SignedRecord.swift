import Foundation
import WriterFoundation

/// An author's signature on a writing record. It says who stands behind the
/// record, never that a human wrote the text. The event stays in the file and
/// is not sent to any relay.
public enum SignedRecord {
    /// Application data in NIP-78, so other tools recognise the event as such.
    static let kind = 30078

    static func event(for data: Data, sourceSHA256: String, author: NostrPublicKey, createdAt: Date) -> UnsignedEvent {
        let digest = Hex.encode(Digests.sha256(data))
        return UnsignedEvent(author: author, createdAt: Int64(createdAt.timeIntervalSince1970), kind: kind,
                             tags: [["d", "writing-record:\(digest)"], ["x", digest], ["source", sourceSHA256]],
                             content: "I stand behind this writing record from Nostr Writer.")
    }

    public static func html(_ record: WritingRecord, as identity: NostrIdentity, vault: NostrIdentityVault, at date: Date = Date()) async throws -> Data {
        let event = event(for: try record.data(), sourceSHA256: record.sourceSHA256, author: try identity.publicKey, createdAt: date)
        let signed = try await vault.sign(event, as: identity.id)
        return try record.html(signature: .init(event: signed.json, signer: identity.npub))
    }

    public enum Verdict: Equatable, Sendable {
        case unsigned
        case signed(npub: String)
        /// There is a signature, but not one over this data.
        case invalid
    }

    public static func check(_ html: Data) throws -> (record: WritingRecord, verdict: Verdict) {
        let record = try WritingRecord(html: html), parts = try WritingRecord.parts(of: html)
        guard let signature = parts.signature else { return (record, .unsigned) }
        let digest = Hex.encode(Digests.sha256(parts.data))
        guard let event = try? NostrEvent(verifying: signature), event.kind == kind,
              event.unsigned.uniqueTag("x") == digest, event.unsigned.uniqueTag("source") == record.sourceSHA256 else { return (record, .invalid) }
        return (record, .signed(npub: event.author.npub))
    }
}
