import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

/// Damaged things from relays, other Macs and paper, the same on every run.
final class BrokenSyncTests: XCTestCase {
    private var state: UInt64 = 20_261_224
    private func dice(_ sides: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) % UInt64(max(1, sides)))
    }
    private func damage(_ text: String, _ most: Int = 3) -> String {
        var bytes = Array(text.utf8)
        for _ in 0..<(1 + dice(most)) where !bytes.isEmpty {
            let place = dice(bytes.count)
            switch dice(4) {
            case 0: bytes.remove(at: place)
            case 1: bytes.insert(UInt8(dice(256)), at: place)
            case 2: bytes[place] = Array("\"[]{},:\\0e-9".utf8)[dice(12)]
            default: bytes[place] ^= UInt8(1 << dice(8))
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// A key read from paper is the right one or none.
    func testADamagedSheetIsNeverAnotherKey() throws {
        let sheet = RecoverySheet(key: try LibraryKey(bytes: (0..<32).map { UInt8($0 * 7 % 251) }), relays: ["wss://one.example", "wss://two.example"])
        XCTAssertEqual(try RecoverySheet(square: sheet.square), sheet)
        for round in 0..<4_000 {
            if let key = try? LibraryKey(code: damage(sheet.key.code)) { XCTAssertEqual(key, sheet.key, "round \(round)") }
            if let read = try? RecoverySheet(square: damage(sheet.square)) {
                XCTAssertEqual(read.key, sheet.key, "round \(round)")
                for relay in read.relays { XCTAssertTrue(relay.hasPrefix("wss://"), relay) }
            }
        }
        for long in [String(repeating: "q", count: 1_000_000), sheet.key.code + String(repeating: "\n", count: 1_000_000), String(repeating: "nwlib1", count: 100_000)] { _ = try? RecoverySheet(square: long) }
    }

    /// A version with a missing or changed piece is no version at all.
    func testADamagedShelfIsNeverAnotherText() throws {
        let text = (0..<900).map { "Sentence number \($0) says something of its own. " }.joined()
        let version = SyncedVersion(name: "Essays/On light.md", text: text), sent = Shelf(size: .init(least: 1_024, most: 4_096)).delivery(of: version)
        XCTAssertGreaterThan(sent.pieces.count, 3)
        let pieces = Dictionary(uniqueKeysWithValues: sent.pieces.map { ($0.piece.number, $0.text) })
        XCTAssertEqual(Shelf.read(sent.head) { pieces[$0] }?.text, text)
        let head = String(decoding: try JSONEncoder().encode(sent.head), as: UTF8.self)
        for round in 0..<1_500 {
            let numbers = Array(pieces.keys).sorted(), struck = numbers[dice(numbers.count)], broken = damage(pieces[struck]!)
            if broken != pieces[struck] { XCTAssertNil(Shelf.read(sent.head) { $0 == struck ? broken : pieces[$0] }, "round \(round)") }
            if let read = try? JSONDecoder().decode(Shelf.Head.self, from: Data(damage(head).utf8)) { _ = Shelf.read(read) { pieces[$0] } }
        }
    }

    func testDamagedNotesAndAddressesAreReadOrLeft() throws {
        let author = NostrSecretKey.generate().publicKey
        var note = ArticleNote()
        note.summary = "On light"; note.topics = ["light"]; note.people = ["Ana": .init(key: author.npub, name: "Ana")]
        note.remember(.init(author: author.hex, identifier: "on-light", publishedAt: 1_700_000_000, createdAt: 1_700_000_100, event: String(repeating: "a", count: 64), relays: ["wss://one.example"], title: "On light"))
        XCTAssertEqual(ArticleNote(note.text), note)
        let link = try XCTUnwrap(note.published.first?.link)
        for round in 0..<3_000 {
            if let read = ArticleNote(damage(note.text)) { for one in read.published { _ = one.link; _ = one.address } }
            let changed = damage(link)
            if changed.lowercased() != link { XCTAssertThrowsError(try NIP19.decode(changed), "round \(round)") }
        }
    }

    /// What strangers write is one short line and nothing else.
    func testWordsOfOthersStayWords() {
        for words in ["\u{202E}gpj.exe\u{202C}", "\u{1B}[31mred\u{07}", "a\nb\r\nc\u{2028}d\u{0}", "../../etc/passwd", String(repeating: "x", count: 1_000_000), String(repeating: "e\u{301}\u{301}\u{301}", count: 200_000), "\u{2066}a\u{2069}\u{200B}\u{FEFF}"] {
            let shown = RelayText.sanitized(words)
            XCTAssertLessThan(shown.count, 2_000)
            XCTAssertFalse(shown.unicodeScalars.contains { ($0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t") || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }, String(shown.prefix(40)).debugDescription)
        }
    }

    func testAnyTextCanBePublishedOrRefused() {
        let signs = ["*", "**", "_", "`", "```\n", "\n", "\n\n", "> ", "- ", "# ", "[", "](", ")", "![", "[^1]", "[^1]: ", "---\n", "title: ", "<!--", "-->", "<b>", "\\", "@Ana", "#light", "nostr:", "\u{0}", "\u{202E}", "👩‍💻", "e\u{301}", "https://a.b/", "Word ", "a.png", "|", "|-|\n"]
        for _ in 0..<3_000 {
            let text = (0..<(1 + dice(40))).map { _ in signs[dice(signs.count)] }.joined()
            let made = PublicText.make(source: text), note = PublicText.note(text)
            for tag in made.tags + note.tags { XCTAssertFalse(tag.isEmpty) }
        }
        for sign in ["[", ">", "> ", "*", "`", "_", "![", "](", "[^1]", "[^1]: ", "<!--", "#a ", "@", "<", "|", "- "] {
            let text = String(repeating: sign, count: 100_000), start = ContinuousClock.now
            _ = PublicText.make(source: text)
            _ = PublicText.note(text)
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(8), sign.debugDescription)
        }
    }
}
