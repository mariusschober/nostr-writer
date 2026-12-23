import Foundation
import XCTest
@testable import WriterFoundation

final class FreshWordsTests: XCTestCase {
    /// Edits a text and keeps the tracker beside it.
    private struct Desk {
        var text: String
        var fresh: FreshWords
        init(_ text: String) { self.text = text; fresh = FreshWords(startingAt: SourceSnapshot.sha256(Data(text.utf8))) }

        enum Way { case typed, other, reversal }
        mutating func replace(_ range: Range<Int>, _ new: String, _ way: Way = .typed) {
            var bytes = Data(text.utf8)
            let deleted = bytes.subdata(in: range)
            bytes.replaceSubrange(range, with: Data(new.utf8))
            text = String(decoding: bytes, as: UTF8.self)
            fresh.apply(range: range, deleted: deleted, inserted: Data(new.utf8), isTyped: way == .typed, isReversal: way == .reversal, resultingIn: SourceSnapshot.sha256(bytes))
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
}
