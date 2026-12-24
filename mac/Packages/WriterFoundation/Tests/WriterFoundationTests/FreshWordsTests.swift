import Foundation
import XCTest
@testable import WriterFoundation

final class FreshWordsTests: XCTestCase {
    /// Edits a text and keeps the tracker beside it.
    private struct Desk {
        var text: String
        var fresh: FreshWords
        init(_ text: String) { self.text = text; fresh = FreshWords(startingAt: TextFacts(text.utf16).name) }

        enum Way { case typed, other, reversal }
        mutating func replace(_ range: Range<Int>, _ new: String, _ way: Way = .typed) {
            var bytes = Data(text.utf8)
            let deleted = bytes.subdata(in: range)
            bytes.replaceSubrange(range, with: Data(new.utf8))
            text = String(decoding: bytes, as: UTF8.self)
            fresh.apply(range: range, deleted: deleted, inserted: Data(new.utf8), isTyped: way == .typed, isReversal: way == .reversal, resultingIn: TextFacts(text.utf16).name)
        }
        mutating func type(_ new: String, _ way: Way = .typed) { replace(text.utf8.count..<text.utf8.count, new, way) }
        var count: Int {
            var words: [Range<Int>] = [], start: Int?
            for (offset, byte) in text.utf8.enumerated() {
                if byte == 0x20 { if let from = start { words.append(from..<offset); start = nil } } else if start == nil { start = offset }
            }
            if let start { words.append(start..<text.utf8.count) }
            return fresh.count(of: words)
        }
    }

    func testOnlyTypedWordsCount() {
        var desk = Desk("old words ")
        XCTAssertEqual(desk.count, 0)
        for letter in "new idea" { desk.type(String(letter)) }
        XCTAssertEqual(desk.count, 2)
        desk.type(" pasted text", .other)
        XCTAssertEqual(desk.count, 2)
        desk.replace(0..<3, "older")
        XCTAssertEqual(desk.count, 2, "Changing an old word doesn't make it new")
        desk.replace(0..<5, "young")
        XCTAssertEqual(desk.count, 3)
    }

    func testFinishingAnOldWordIsNotANewWord() {
        var desk = Desk("writ")
        desk.type("ing")
        XCTAssertEqual(desk.count, 0)
        desk = Desk("")
        desk.type("some"); desk.replace(2..<2, "XX", .other)
        XCTAssertEqual(desk.count, 0, "A word with pasted letters inside isn't typed whole")
    }

    func testUndoNeverEarnsTwice() {
        var desk = Desk("before gone ")
        desk.replace(7..<12, "")
        desk.replace(7..<7, "gone ", .reversal)
        XCTAssertEqual(desk.count, 0, "Bringing back an old word earns nothing")
        desk.type("fresh")
        XCTAssertEqual(desk.count, 1)
        desk.replace(12..<17, "")
        XCTAssertEqual(desk.count, 0)
        desk.replace(12..<12, "fresh", .reversal)
        XCTAssertEqual(desk.count, 1, "The same word counts again, once")
        desk.type(" fresh", .other)
        XCTAssertEqual(desk.count, 1, "A copy of it doesn't")
    }

    func testInputMethodReplacingTheWholeTextMarksOnlyTheChange() {
        var desk = Desk("既存 ")
        desk.replace(0..<desk.text.utf8.count, "既存 新しい")
        XCTAssertEqual(desk.count, 1)
    }

    /// Compares the ranges with a plain list of marks, byte by byte.
    func testRangesAgreeWithASimpleModel() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var desk = Desk("aaaaaaaa"), marks = Array(repeating: false, count: 8)
            for step in 0..<60 {
                let from = Int.random(in: 0...marks.count, using: &random), to = Int.random(in: from...min(marks.count, from + 5), using: &random)
                // Every edit writes its own letter, so no two states look alike.
                let new = String(repeating: String(UnicodeScalar(UInt8(98 + step % 24))), count: Int.random(in: 0...4, using: &random))
                let old = Array(desk.text.utf8)[from..<to]
                guard new.isEmpty || !old.contains(new.utf8.first!) else { continue }
                let typed = Bool.random(using: &random)
                desk.replace(from..<to, new, typed ? .typed : .other)
                marks.replaceSubrange(from..<to, with: Array(repeating: typed, count: new.utf8.count))
                XCTAssertEqual(marks, (0..<marks.count).map { index in desk.fresh.ranges.contains { $0.contains(index) } })
                XCTAssertTrue(zip(desk.fresh.ranges, desk.fresh.ranges.dropFirst()).allSatisfy { $0.upperBound < $1.lowerBound })
            }
        }
    }

    // MARK: Beside the facts of the page

    /// A long way round: every state is named by its whole text and every word of it is read.
    private struct OldWay {
        var ranges: [Range<Int>] = [], states: [String: [Range<Int>]] = [:]
        func count(in text: String) -> Int {
            FreshWordsTests.words(of: text).filter { word in ranges.contains { $0.lowerBound <= word.lowerBound && $0.upperBound >= word.upperBound } }.count
        }
    }
    private static func words(of text: String) -> [Range<Int>] {
        var out: [Range<Int>] = [], byte = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            out += TextFacts.wordRanges(in: Array(line.utf16), at: byte); byte += line.utf8.count + 1
        }
        return out
    }

    func testAThousandHistoriesGiveTheSameNumber() {
        var random = SystemRandomNumberGenerator()
        let pieces = ["word ", "two words", "é", " ", "\n", "\n\n", "it’s", "書", "x", "[a](b c)", "- ", "e-mail "]
        for _ in 0..<1_000 {
            var text = Array("An old line.\nAnother one here.\n".utf16), facts = TextFacts(text)
            var fresh = FreshWords(startingAt: facts.name), old = OldWay()
            var before: [[UInt16]] = [], after: [[UInt16]] = []
            old.states[String(decoding: text, as: UTF16.self)] = []
            func change(to new: [UInt16], isTyped: Bool, isReversal: Bool) {
                var head = 0
                while head < min(text.count, new.count), text[head] == new[head] { head += 1 }
                var tail = 0
                while tail < min(text.count, new.count) - head, text[text.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
                let gone = Array(text[head..<(text.count - tail)]), come = Array(new[head..<(new.count - tail)])
                let start = String(decoding: text[..<head], as: UTF16.self).utf8.count
                let deleted = Data(String(decoding: gone, as: UTF16.self).utf8), inserted = Data(String(decoding: come, as: UTF16.self).utf8)
                facts.edited(head..<(head + come.count), delta: come.count - gone.count) { Array(new[$0]) }
                text = new
                XCTAssertEqual(facts.name, TextFacts(new).name)
                fresh.apply(range: start..<(start + deleted.count), deleted: deleted, inserted: inserted, isTyped: isTyped, isReversal: isReversal, resultingIn: facts.name)
                let whole = String(decoding: new, as: UTF16.self)
                if isReversal, let earlier = old.states[whole] { old.ranges = earlier } else { old.ranges = fresh.ranges }
                old.states[whole] = old.ranges
                XCTAssertEqual(fresh.ranges, old.ranges)
            }
            for _ in 0..<25 {
                switch Int.random(in: 0..<6, using: &random) {
                case 0 where !before.isEmpty: after.append(text); change(to: before.removeLast(), isTyped: false, isReversal: true)
                case 1 where !after.isEmpty: before.append(text); change(to: after.removeLast(), isTyped: false, isReversal: true)
                default:
                    let from = Int.random(in: 0...text.count, using: &random), to = min(text.count, from + Int.random(in: 0...3, using: &random))
                    var new = text; new.replaceSubrange(from..<to, with: Array(pieces.randomElement(using: &random)!.utf16))
                    guard new != text else { continue }
                    before.append(text); after = []
                    change(to: new, isTyped: Bool.random(using: &random), isReversal: false)
                }
            }
            XCTAssertEqual(fresh.count(in: facts) { Array(text[$0]) }, old.count(in: String(decoding: text, as: UTF16.self)))
        }
    }

    func testCodeIsNoWriting() {
        let text = Array("one\n```\ntwo\n```\nthree".utf16), facts = TextFacts(text)
        var fresh = FreshWords(startingAt: TextFacts([]).name)
        fresh.apply(range: 0..<0, deleted: Data(), inserted: Data(String(decoding: text, as: UTF16.self).utf8), isTyped: true, isReversal: false, resultingIn: facts.name)
        XCTAssertEqual(fresh.count(in: facts) { Array(text[$0]) }, 2)
        XCTAssertEqual(facts.words, 2)
    }
}
