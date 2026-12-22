import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class NostrEventTests: XCTestCase {
    func testCanonicalSerializationKeepsEveryByte() throws {
        let key = NostrSecretKey.generate()
        let content = "# e\u{301} é\r\n\tcode \"x\" \\ \u{2028} 🌊\u{8}\u{C}\u{7F} /\n\n"
        let event = UnsignedEvent(author: key.publicKey, createdAt: 1, kind: 30023, tags: [], content: content)
        XCTAssertEqual(String(decoding: event.canonicalBytes, as: UTF8.self),
                       "[0,\"\(key.publicKey.hex)\",1,30023,[],\"# e\u{301} é\\r\\n\\tcode \\\"x\\\" \\\\ \u{2028} 🌊\\b\\f\u{7F} /\\n\\n\"]")
        let signed = try event.signed(with: key)
        let received = try NostrEvent(verifying: signed.json)
        XCTAssertEqual(Array(received.content.utf8), Array(content.utf8))
        XCTAssertEqual(received, signed)
        XCTAssertEqual(received.json, signed.json)
        // The unescaped form is what independent JSON readers see too.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(signed.json.utf8)) as? [String: Any])
        XCTAssertEqual(Array(try XCTUnwrap(object["content"] as? String).utf8), Array(content.utf8))
    }

    func testForbiddenControlCharactersAreRejectedWithTheirPlace() {
        let key = NostrSecretKey.generate()
        let event = UnsignedEvent(author: key.publicKey, createdAt: 1, kind: 1, tags: [], content: "aé\u{1}")
        XCTAssertThrowsError(try event.signed(with: key)) {
            XCTAssertEqual($0 as? NostrEventError, .forbiddenControlCharacter(1, byteOffset: 3))
        }
    }

    func testAnyChangeToAReceivedEventIsRefused() throws {
        let key = NostrSecretKey.generate()
        let json = try UnsignedEvent(author: key.publicKey, createdAt: 1700000000, kind: 1, tags: [["t", "a"]], content: "hello").signed(with: key).json
        XCTAssertNoThrow(try NostrEvent(verifying: json))
        let other = NostrSecretKey.generate().publicKey.hex
        for changed in [
            json.replacingOccurrences(of: "hello", with: "hellO"),
            json.replacingOccurrences(of: "1700000000", with: "1700000001"),
            json.replacingOccurrences(of: key.publicKey.hex, with: other),
            json.replacingOccurrences(of: "\"sig\":\"", with: "\"sig\":\"0").replacingOccurrences(of: "\"}", with: "}"),
            json.replacingOccurrences(of: "\"content\"", with: "\"content\":\"other\",\"content\""),
            json.replacingOccurrences(of: "\"kind\":1", with: "\"kind\":1.0"),
            json.replacingOccurrences(of: "\"kind\":1", with: "\"kind\":70000"),
            json.replacingOccurrences(of: "[[\"t\",\"a\"]]", with: "[[\"t\",1]]"),
            json + "x", String(json.dropLast()),
        ] { XCTAssertThrowsError(try NostrEvent(verifying: changed), changed) }
        // Same event, different signature: right id, invalid signature.
        let forged = json.prefix(json.count - 130) + String(repeating: "0", count: 128) + "\"}"
        XCTAssertThrowsError(try NostrEvent(verifying: String(forged))) { XCTAssertEqual($0 as? NostrEventError, .invalidSignature) }
    }

    func testAnotherKeyCannotSignForThisAuthor() {
        let event = UnsignedEvent(author: NostrSecretKey.generate().publicKey, createdAt: 1, kind: 1, tags: [], content: "x")
        XCTAssertThrowsError(try event.signed(with: .generate()))
    }

    func testStrictJSON() throws {
        XCTAssertEqual(try StrictJSONParser.parse("\"\\ud83c\\udf0a\\/\"".utf8).string, "🌊/")
        for bad in ["\"\\ud83c\"", "\"\\udf0a\"", "\"\n\"", "01", "[1,]", "{\"a\":1,}", "{\"a\":1,\"\\u0061\":2}", "nul", "", "[", "1 2", "-", "1.", "1e",
                    String(repeating: "[", count: 100)] {
            XCTAssertThrowsError(try StrictJSONParser.parse(bad.utf8), bad)
        }
        XCTAssertThrowsError(try StrictJSONParser.parse([0x22, 0xFF, 0x22] as [UInt8]))
        XCTAssertNil(try StrictJSONParser.parse("9223372036854775808".utf8).integer)
    }
}
