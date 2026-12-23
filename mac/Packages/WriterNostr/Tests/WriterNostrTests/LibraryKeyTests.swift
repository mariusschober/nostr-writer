import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class LibraryKeyTests: XCTestCase {
    private let key = try! LibraryKey(bytes: Digests.sha256(Data("Nostr Writer example library key".utf8)))

    func testThreeKeysComeOutOfOne() {
        XCTAssertEqual(key.signer.withBytes(Hex.encode), "1aa8a098f0d26a3b7043a4e657b840bcc7b0fadd8dac936933f08cde654a50ab")
        XCTAssertEqual(key.publicKey.hex, "78beaf1cffec42819a52268d253a716bd3978eafd07513f33e877263dfab17b4")
        XCTAssertEqual(Hex.encode(key.sealing), "6cd17a28b43169aa0be25c1f8cd8a12e91d2d0cbc7600c84bd719fae1f2f9555")
        XCTAssertEqual(Hex.encode(key.addressing), "424e9f6255ae7e898b5a3b8fec69ebf0711e422ac7ea0b0edb8ea8e2cfbfd006")
        XCTAssertEqual("\(key)", "LibraryKey(redacted)")
    }

    func testTheSheetIsReadHoweverItIsTyped() throws {
        let code = "nwlib1pnce7df3cjggqaurhz8lrrevhprurcmqdv8rct2nxadqcxpspfdqzmtj4y"
        XCTAssertEqual(key.code, code)
        XCTAssertEqual(try LibraryKey(code: key.groups.joined(separator: " ").uppercased() + "\n"), key)
        XCTAssertEqual(try RecoverySheet(square: RecoverySheet(key: key, relays: ["wss://a.example", "wss://b.example"]).square), RecoverySheet(key: key, relays: ["wss://a.example", "wss://b.example"]))
        func problem(_ text: String) -> LibraryKey.CodeProblem? { do { _ = try LibraryKey(code: text); return nil } catch { return error as? LibraryKey.CodeProblem } }
        var letters = Array(code)
        letters[20] = "b"; XCTAssertEqual(problem(String(letters)), .wrongLetters([20]))
        letters[20] = letters[21] == "q" ? "p" : "q"; XCTAssertEqual(problem(String(letters)), .wrongSum)
        var groups = key.groups; groups.swapAt(4, 5); XCTAssertEqual(problem(groups.joined()), .wrongSum)
        XCTAssertEqual(problem(String(code.dropLast(3))), .tooShort)
        XCTAssertEqual(problem("nsec1abc"), .otherKind)
    }

    func testNoEventIsLargerThanEveryRelayTakes() throws {
        var side = TextSide()
        side.aside = (0..<200).map { .init(id: "\($0)", text: String(repeating: "A passage \"set\" aside.\n", count: 45), when: Double($0), how: "cut", after: nil) }
        let long = (0..<9_000).map { "Sentence \($0) stands \($0 * 7 % 13) here.\($0 % 9 == 0 ? "\n\n" : " ")" }.joined()
        for text in ["", "Short.", long, String(repeating: "\n", count: 90_000), String(repeating: "\u{1}é", count: 30_000)] {
            for side in [TextSide(), side] {
                var version = SyncedVersion(clock: SyncClock(["a": 3]), name: "Essays/On light.md", text: text, side: side)
                version.places = []
                var shelf = Shelf()
                let out = shelf.delivery(of: version)
                var there: [Int: String] = [:]
                for (piece, words) in out.pieces {
                    let event = try LibraryItem.piece(text: "00000000-0000-0000-0000-000000000001", mac: "a", number: piece.number, words: words).event(key, at: 1)
                    XCTAssertLessThanOrEqual(event.content.utf8.count, 65_535)
                    guard case .piece(_, _, let number, let read) = try LibraryItem(event, key) else { return XCTFail() }
                    there[number] = read; shelf.confirm(piece)
                }
                let head = try LibraryItem.head(text: "00000000-0000-0000-0000-000000000001", mac: "a", out.head, saved: 1).event(key, at: 1)
                XCTAssertLessThanOrEqual(head.content.utf8.count, 65_535)
                guard case .head(_, _, let read, _) = try LibraryItem(head, key) else { return XCTFail() }
                XCTAssertEqual(Shelf.read(read, piece: { there[$0] }), version)
                shelf.confirm(out.head)
                // One changed sentence changes little.
                if text == long {
                    version.text = text.replacingOccurrences(of: "Sentence 4000 stands", with: "Sentence 4000 stood")
                    XCTAssertLessThanOrEqual(shelf.delivery(of: version).pieces.count, 2)
                }
            }
        }
    }

    func testWhatLiesElsewhereOrIsMalformedIsRefused() throws {
        let item = LibraryItem.piece(text: "00000000-0000-0000-0000-000000000001", mac: "a", number: 1, words: "x"), event = try item.event(key, at: 5)
        let moved = try UnsignedEvent(author: key.publicKey, createdAt: 5, kind: 30078, tags: [["d", String(repeating: "0", count: 64)]], content: event.content).signed(with: key.signer)
        XCTAssertThrowsError(try LibraryItem(moved, key))
        XCTAssertThrowsError(try LibraryItem(event, .make()))
        XCTAssertThrowsError(try LibraryItem(Array(#"{"v":2,"what":"text","mac":"a"}"#.utf8))) { XCTAssertEqual($0 as? LibraryItem.Problem, .newer) }
        for name in ["../a.md", "/a.md", ".a.md", "a/../b.md", "a//b.md", "a.app", "a", "a\u{0}.md", String(repeating: "a", count: 1_025) + ".md", "Essays/.git/a.md"] { XCTAssertFalse(LibraryName.isSafe(name), name) }
        for name in ["a.md", "Essays/On light.md", "Über/ä.txt"] { XCTAssertTrue(LibraryName.isSafe(name), name) }
    }

    func testWhatStandsBesideJoinsTheSameInAnyOrder() {
        var random = SystemRandomNumberGenerator()
        func side() -> TextSide {
            var one = TextSide()
            func pick() -> Int { Int.random(in: 0..<6, using: &random) }
            one.aside = Set((0..<pick()).map { _ in pick() }).map { .init(id: "\($0)", text: "T\(pick())", when: Double(pick()), how: "cut", after: nil) }
            for _ in 0..<pick() / 2 { one.asideGone["\(pick())"] = Double(pick()) }
            one.meant = Set((0..<pick()).map { _ in "m\(pick())" }).sorted(); one.published = one.meant
            one.sources = Set((0..<pick()).map { _ in TextSide.Source(kind: "pasted", when: Double(pick()), from: nil, link: nil, words: Array("w\(pick())".utf8)) }).map(\.self)
            if pick() > 2 { one.next = .init(at: Double(pick()), .init(words: "\(pick())", place: 1)); one.caret = .init(at: Double(pick()), pick()) }
            return one
        }
        for _ in 0..<2_000 {
            let a = side(), b = side(), c = side(), all = a.joined(with: b).joined(with: c)
            XCTAssertEqual(a.joined(with: b), b.joined(with: a))
            XCTAssertEqual(all, c.joined(with: a).joined(with: b)); XCTAssertEqual(all, a.joined(with: b.joined(with: c)))
            XCTAssertEqual(all, all.joined(with: b)); XCTAssertEqual(all, all.joined(with: all))
        }
    }
}
