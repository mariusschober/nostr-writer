import Foundation
import WriterFoundation
import XCTest

/// Texts nobody would write. Whatever stands in a file, nothing may crash, take
/// long or point outside the text.
final class BrokenTextTests: XCTestCase {
    private var state: UInt64 = 20_261_224

    /// SplitMix64, so a failure can be repeated.
    private func dice(_ sides: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) % UInt64(max(1, sides)))
    }
    private static let signs = ["*", "**", "_", "`", "```\n", "~~~", "\n", "\n\n", "\r\n", "\r", "> ", ">", "- ", "- [ ] ", "12. ", "# ", "####### ", "[", "](", ")", "![", "[^1]", "---\n", "title: ", "<!--", "-->",
                                "\\", "\t", "    ", " ", "\u{0}", "\u{2028}", "\u{202E}", "\u{200B}", "\u{FEFF}", "👩‍💻", "e\u{301}", "\u{301}", "ש", "…", ". ", "! ", "“", "”", "'", "https://a.b/", "Word", "word word", "Dr. ", "ein", "你好。", "12"]
    private func text() -> [UInt16] {
        var units = (0..<(1 + dice(40))).flatMap { _ in Array(Self.signs[dice(Self.signs.count)].utf16) }
        // Half a character, as a damaged file or another app can leave it.
        if dice(5) == 0 { units.insert(dice(2) == 0 ? 0xD83D : 0xDC69, at: dice(units.count + 1)) }
        return units
    }

    func testEveryCommandStaysInsideAnyText() {
        for round in 0..<20_000 {
            let text = text(), one = dice(text.count + 1), other = dice(3) == 0 ? dice(text.count + 1) : one
            let moves = TextMoves(text, selection: min(one, other)..<max(one, other), startsInCode: dice(8) == 0, isBeginning: dice(4) != 0)
            let all: [TextMove?] = [moves.newParagraph(), moves.newLine(), moves.back(), moves.tab(isOut: false), moves.tab(isOut: true), moves.emphasise(isBold: true), moves.emphasise(isBold: false),
                                    moves.code(), moves.link(), moves.link(to: "https://example.com"), moves.heading(dice(7)), moves.quotation(), moves.hide(), moves.moveSentence(1), moves.moveSentence(-1),
                                    moves.moveParagraph(1), moves.moveParagraph(-1)]
            for move in all.compactMap({ $0 }) {
                guard move.range.lowerBound >= 0, move.range.upperBound <= text.count else { XCTFail("round \(round), \(move.name): \(move.range) of \(text.count)"); continue }
                let length = text.count - move.range.count + move.replacement.utf16.count
                XCTAssertTrue(move.selection.lowerBound >= 0 && move.selection.upperBound <= length, "round \(round), \(move.name): \(move.selection) of \(length)")
            }
            for unit in [moves.hole(min(one, other)..<max(one, other))] { XCTAssertTrue(unit.lowerBound >= 0 && unit.upperBound <= text.count, "round \(round)") }
        }
    }

    /// An indented line belongs to what stands above it, words or an item.
    func testAParagraphPassesAListWhole() {
        for (text, caret, step, after) in [("words\n    x\n- a", 0, 1, "- a\nwords\n    x"), ("- a\n    x\nwords", 13, -1, "words\n- a\n    x"), ("words\n    x\n\n- a\n- b", 8, 1, "- a\n- b\n\nwords\n    x")] {
            let units = Array(text.utf16)
            guard let move = TextMoves(units, selection: caret..<caret).moveParagraph(step) else { XCTFail(text); continue }
            XCTAssertEqual(String(decoding: units[..<move.range.lowerBound] + Array(move.replacement.utf16) + units[move.range.upperBound...], as: UTF16.self), after)
        }
    }

    func testEveryViewStaysInsideAnyText() {
        for round in 0..<8_000 {
            let then = text(), now = dice(2) == 0 ? text() : then + text(), inside = 0..<now.count
            for unit in TextUnit.all(in: now) { XCTAssertTrue(unit.words.lowerBound >= 0 && unit.end <= now.count, "round \(round)") }
            _ = Rhythm(now)
            _ = SpokenText.sentences(of: now, in: inside)
            let diff = SentenceDiff(then: then, now: now)
            _ = diff.page()
            for place in diff.items.indices {
                guard let repair = diff.putBack(place) else { continue }
                XCTAssertTrue(repair.range.lowerBound >= 0 && repair.range.upperBound <= now.count, "round \(round)")
            }
            let marks = TextMoves(now, selection: 0..<0).wordMarks(lists: [:], language: { _ in "en" }, stems: { words, _ in words.map { WordStem(stem: $0.lowercased(), hasMeaning: true) } })
            for mark in marks { XCTAssertTrue(mark.range.lowerBound >= 0 && mark.range.upperBound <= now.count, "round \(round)") }
            XCTAssertEqual(TextFacts(now).words, TextFacts(Array(String(decoding: now, as: UTF16.self).utf16)).words, "round \(round)")
        }
    }

    /// Two Macs with any two versions: every word of both is still there.
    func testMergingLosesNothing() {
        for round in 0..<3_000 {
            let base = String(decoding: text(), as: UTF16.self), one = base + String(decoding: text(), as: UTF16.self), other = String(decoding: text(), as: UTF16.self) + base
            let merged = TextMerge.merge(base: dice(3) == 0 ? nil : base, one, other)
            XCTAssertTrue(merged.text.utf8.count >= max(one.utf8.count, other.utf8.count) - base.utf8.count, "round \(round)")
            XCTAssertEqual(TextMerge.merge(base: base, one, one).text, one, "round \(round)")
        }
    }

    /// A hundred thousand of one sign, and a megabyte in one line.
    func testLongRunsTakeNoTime() {
        for sign in ["[", ">", "> ", "*", "`", "_", "![", "](", "- ", "#", "\u{301}", "👩‍", "\"", ". ", "\n", "~", "<", "("] {
            let text = Array(String(repeating: sign, count: 100_000).utf16)
            let start = ContinuousClock.now
            _ = LineMark(text); _ = TextFacts(text); _ = Sentences.ranges(in: text); _ = Rhythm(text)
            let moves = TextMoves(text, selection: text.count / 2..<text.count / 2)
            _ = moves.newParagraph(); _ = moves.back(); _ = moves.emphasise(isBold: true); _ = moves.link(); _ = moves.moveSentence(1); _ = moves.hide()
            let spent = ContinuousClock.now - start
            XCTAssertLessThan(spent, .seconds(8), sign.debugDescription)
        }
    }
}
