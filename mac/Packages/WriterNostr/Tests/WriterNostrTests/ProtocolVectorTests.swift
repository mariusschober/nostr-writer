import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

/// Official vectors: BIP-340 (bitcoin/bips) and NIP-44 (paulmillr/nip44).
final class ProtocolVectorTests: XCTestCase {
    private func vector(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "Vectors/\(name)", withExtension: nil)))
    }

    func testBIP340VectorsForThirtyTwoByteMessages() throws {
        let rows = String(decoding: try vector("bip340.csv"), as: UTF8.self).split(whereSeparator: \.isNewline).dropFirst()
        var signed = 0, checked = 0
        for row in rows {
            let field = row.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard let message = Hex.decode(field[4].lowercased(), count: 32) else { continue }
            let expected = try XCTUnwrap(Hex.decode(field[5].lowercased(), count: 64))
            if let secret = Hex.decode(field[1].lowercased(), count: 32) {
                let key = try NostrSecretKey(bytes: secret)
                XCTAssertEqual(key.publicKey.hex, field[2].lowercased())
                XCTAssertEqual(try key.sign(message, auxiliary: XCTUnwrap(Hex.decode(field[3].lowercased(), count: 32))), expected, "row \(field[0])")
                signed += 1
            }
            let valid = (try? NostrPublicKey(hex: field[2].lowercased()))?.isValid(signature: expected, for: message) ?? false
            XCTAssertEqual(valid, field[6] == "TRUE", "row \(field[0])")
            checked += 1
        }
        XCTAssertEqual(signed, 4)
        XCTAssertGreaterThanOrEqual(checked, 15)
    }

    private struct NIP44File: Decodable {
        struct V2: Decodable { let valid: Valid, invalid: Invalid }
        struct Valid: Decodable {
            let get_conversation_key: [Conversation], get_message_keys: MessageKeys, calc_padded_len: [[UInt64]]
            let encrypt_decrypt: [Message], encrypt_decrypt_long_msg: [LongMessage]
        }
        struct Invalid: Decodable { let encrypt_msg_lengths: [UInt64], get_conversation_key: [Conversation], decrypt: [BadMessage] }
        struct Conversation: Decodable { let sec1: String, pub2: String, conversation_key: String? }
        struct MessageKeys: Decodable {
            struct Key: Decodable { let nonce: String, chacha_key: String, chacha_nonce: String, hmac_key: String }
            let conversation_key: String, keys: [Key]
        }
        struct Message: Decodable { let sec1: String, sec2: String, conversation_key: String, nonce: String, plaintext: String, payload: String }
        struct LongMessage: Decodable { let conversation_key: String, nonce: String, pattern: String, `repeat`: Int, plaintext_sha256: String, payload_sha256: String }
        struct BadMessage: Decodable { let conversation_key: String, payload: String, note: String }
        let v2: V2
    }

    private func bytes(_ hex: String) throws -> [UInt8] { try XCTUnwrap(Hex.decode(hex, count: hex.utf8.count / 2)) }

    func testNIP44Vectors() throws {
        let file = try JSONDecoder().decode(NIP44File.self, from: vector("nip44.vectors.json")).v2
        for item in file.valid.get_conversation_key {
            let key = try NIP44.conversationKey(NostrSecretKey(bytes: bytes(item.sec1)), NostrPublicKey(hex: item.pub2))
            XCTAssertEqual(Hex.encode(key), item.conversation_key)
        }
        for item in file.valid.get_message_keys.keys {
            let keys = NIP44.messageKeys(conversationKey: try bytes(file.valid.get_message_keys.conversation_key), nonce: try bytes(item.nonce))
            XCTAssertEqual(keys, .init(cipher: try bytes(item.chacha_key), nonce: try bytes(item.chacha_nonce), authentication: try bytes(item.hmac_key)))
        }
        for pair in file.valid.calc_padded_len { XCTAssertEqual(try NIP44Lengths.paddedLength(of: pair[0]), pair[1]) }
        for item in file.valid.encrypt_decrypt {
            let one = try NostrSecretKey(bytes: bytes(item.sec1)), two = try NostrSecretKey(bytes: bytes(item.sec2))
            let key = try NIP44.conversationKey(one, two.publicKey)
            XCTAssertEqual(Hex.encode(key), item.conversation_key)
            XCTAssertEqual(try NIP44.conversationKey(two, one.publicKey), key)
            XCTAssertEqual(try NIP44.encrypt(Array(item.plaintext.utf8), conversationKey: key, nonce: bytes(item.nonce)), item.payload)
            XCTAssertEqual(try NIP44.decrypt(item.payload, conversationKey: key), Array(item.plaintext.utf8))
        }
        XCTAssertFalse(file.valid.encrypt_decrypt_long_msg.isEmpty)
        for item in file.valid.encrypt_decrypt_long_msg {
            let plaintext = Array(String(repeating: item.pattern, count: item.repeat).utf8)
            XCTAssertEqual(Hex.encode(Digests.sha256(plaintext)), item.plaintext_sha256)
            let payload = try NIP44.encrypt(plaintext, conversationKey: bytes(item.conversation_key), nonce: bytes(item.nonce))
            XCTAssertEqual(Hex.encode(Digests.sha256(Array(payload.utf8))), item.payload_sha256, "\(plaintext.count) bytes")
            XCTAssertEqual(try NIP44.decrypt(payload, conversationKey: bytes(item.conversation_key)), plaintext)
        }
        for item in file.invalid.get_conversation_key {
            XCTAssertThrowsError(try NIP44.conversationKey(NostrSecretKey(bytes: bytes(item.sec1)), NostrPublicKey(hex: item.pub2)))
        }
        for item in file.invalid.decrypt {
            XCTAssertThrowsError(try NIP44.decrypt(item.payload, conversationKey: bytes(item.conversation_key)), item.note)
        }
    }

    func testExtendedLengthBoundariesRoundTrip() throws {
        let key = NostrSecretKey.generate()
        for (count, prefix) in [(65_535, 2), (65_536, 6), (65_537, 6)] {
            let text = String(repeating: "a", count: count)
            XCTAssertEqual(try NIP44Lengths.framing(plaintextByteCount: UInt64(count)).lengthPrefixByteCount, prefix)
            let payload = try NIP44.encryptToSelf(text, with: key)
            XCTAssertEqual(try NIP44.decryptFromSelf(payload, with: key), text)
            XCTAssertThrowsError(try NIP44.decryptFromSelf(payload, with: .generate())) { XCTAssertEqual($0 as? NIP44Error, .authenticationFailed) }
        }
        XCTAssertEqual(try NIP44.encryptToSelf(String(repeating: "a", count: 65_537), with: key).utf8.count, 109_324)
        XCTAssertThrowsError(try NIP44.encryptToSelf(String(repeating: "a", count: (1 << 20) + 1), with: key))
    }

    func testNIP19SpecificationExamples() throws {
        let key = try NostrPublicKey(hex: "7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e")
        XCTAssertEqual(key.npub, "npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg")
        XCTAssertEqual(try NIP19.decode(key.npub), .publicKey(key))
        let nsec = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
        XCTAssertEqual(try NostrSecretKey.parse(" \(nsec)\n").nsec, nsec)
        let profile = "nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p"
        XCTAssertEqual(try NIP19.decode("nostr:" + profile), .profile(
            try NostrPublicKey(hex: "3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d"), relays: ["wss://r.x.com", "wss://djbas.sadkb.com"]))
        // The naddr in NIP-23's example event.
        let address = "naddr1qqzkjurnw4ksz9thwden5te0wfjkccte9ehx7um5wghx7un8qgs2d90kkcq3nk2jry62dyf50k0h36rhpdtd594my40w9pkal876jxgrqsqqqa28pccpzu"
        guard case .address(let identifier, let relays, let author, 30023) = try NIP19.decode(address) else { return XCTFail() }
        XCTAssertEqual(identifier, "ipsum")
        XCTAssertEqual(author.hex, "a695f6b60119d9521934a691347d9f78e8770b56da16bb255ee286ddf9fda919")
        XCTAssertEqual(NIP19.naddr(identifier: identifier, author: author, kind: 30023, relays: relays), address)
        for bad in ["npub1", "npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptq", "Npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg", ""] {
            XCTAssertThrowsError(try NIP19.decode(bad))
        }
    }

    func testKeysNeverPrintThemselves() throws {
        let key = NostrSecretKey.generate()
        var dumped = ""
        dump(key, to: &dumped)
        for text in ["\(key)", String(reflecting: key), dumped] {
            XCTAssertFalse(text.contains(key.nsec) || key.withBytes { text.contains(Hex.encode($0)) })
        }
        for bad in [[UInt8](repeating: 0, count: 32), [UInt8](repeating: 0xFF, count: 32), [1]] {
            XCTAssertThrowsError(try NostrSecretKey(bytes: bad))
        }
    }
}
