import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class NoteSideTests: XCTestCase {
    func testWhatStandsBesideATextArrivesOnTheOtherMac() throws {
        let text = "First, in my own words. “A sentence from a book,” as she said. And an end."
        var note = WriterMemory.Note()
        note.aside = SetAside([.init(text: "Later perhaps.", when: 20, how: .parked, after: "And an end."), .init(text: "Gone in one go. And more.", when: 10, how: .cut)])
        note.meant = [Meant(lens: "rhythm", sentence: Array("And an end.".utf16)), Meant(lens: "words", sentence: Array("And an end.".utf16), word: "sehr gut")]
        let quote = Data(text.utf8).range(of: Data("“A sentence from a book,”".utf8))!
        note.sources = SourceMarks([SourceMark(range: quote.lowerBound..<quote.upperBound, kind: .quotation, when: 5, from: "A book", link: nil)])
        note.nextLine = NextLine("Why a knife?", at: 12); note.nextAt = 30
        note.selection = .init(location: 7, length: 3); note.selectedAt = 31
        let side = TextSide(note, text: Data(text.utf8))
        XCTAssertEqual(try JSONDecoder().decode(TextSide.self, from: JSONEncoder().encode(side)), side)
        // There a sentence was written before it.
        let theirs = "A new beginning. " + text
        var other = WriterMemory.Note()
        side.write(to: &other, text: Data(theirs.utf8))
        XCTAssertEqual(other.aside, note.aside); XCTAssertEqual(Set(other.meant ?? []), Set(note.meant ?? []))
        XCTAssertEqual(other.sources?.marks.map(\.range), [(quote.lowerBound + 17)..<(quote.upperBound + 17)]); XCTAssertEqual(other.sources?.marks.first?.from, "A book")
        XCTAssertEqual(other.nextLine?.words, "Why a knife?"); XCTAssertEqual(other.selection?.location, 7)
        // And back again it says the same.
        XCTAssertTrue(TextSide(other, text: Data(theirs.utf8)).isSame(as: side))
        // What was done here later stays.
        other.selection = .init(location: 40, length: 0); other.selectedAt = 50; other.nextLine = nil; other.nextAt = 51
        side.write(to: &other, text: Data(theirs.utf8))
        XCTAssertEqual(other.selection?.location, 40); XCTAssertNil(other.nextLine)
    }
}
