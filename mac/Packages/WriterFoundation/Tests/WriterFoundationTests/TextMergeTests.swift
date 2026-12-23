import XCTest
@testable import WriterFoundation

final class TextMergeTests: XCTestCase {
    private func both(_ base: String?, _ a: String, _ b: String) -> (text: String, places: [TextMerge.Place]) {
        let one = TextMerge.merge(base: base, a, b), two = TextMerge.merge(base: base, b, a)
        XCTAssertEqual(one.text, two.text, "the order of the sides must not matter"); XCTAssertEqual(one.places, two.places)
        return one
    }

    func testChangesInDifferentSentencesCombine() {
        let base = "The first light. A table by the window. Someone writes. The end."
        let result = both(base, "The first light. A small table by the window. Someone writes. The end.", "The first light. A table by the window. Someone writes. The end. Not quite.")
        XCTAssertEqual(result.text, "The first light. A small table by the window. Someone writes. The end. Not quite.")
        XCTAssertTrue(result.places.isEmpty)
        XCTAssertEqual(both(base, "The first light. Someone writes. The end.", base + " More.").text, "The first light. Someone writes. The end. More.")
    }

    func testTwoVersionsOfOneSentenceAreBothKept() {
        let result = both("One. The light falls. Three.", "One. The light fades. Three.", "One. The light returns. Three.")
        XCTAssertEqual(result.text, "One. The light fades. The light returns. Three.")
        XCTAssertEqual(result.places, [.init(first: "The light fades. ", second: "The light returns. ", isChoice: true)])
        XCTAssertFalse(result.places[0].isOpen(in: "One. The light returns. Three."), "the mark ends when the author chooses")
    }

    func testAChangedSentenceSurvivesItsDeletionElsewhere() {
        XCTAssertEqual(both("One. Two. Three.", "One. Three.", "One. Two and a half. Three.").text, "One. Two and a half. Three.")
    }

    func testNeighbouringChangesDoNotDisturbEachOther() {
        let next = both("One. Two. Three. Four.", "One. Two again. Three. Four.", "One. Two. Three again. Four.")
        XCTAssertEqual(next.text, "One. Two again. Three again. Four."); XCTAssertTrue(next.places.isEmpty)
        // Written next to a sentence that someone else removed: the new one stays, the removed one doesn't come back.
        let beside = both("One. Two. Three.", "One. Three.", "One. Two. Two and a half. Three.")
        XCTAssertEqual(beside.text, "One. Two and a half. Three."); XCTAssertTrue(beside.places.isEmpty)
        let around = both("One. Two. Three. Four.", "One. Something else. Four.", "One. Two. Three!. Four.")
        XCTAssertEqual(around.text, "One. Something else. Three!. Four."); XCTAssertEqual(around.places.map(\.isChoice), [true])
    }

    func testWritingOnIsNotAConflict() {
        XCTAssertEqual(both("The li", "The light", "The light falls on the table").text, "The light falls on the table")
        let ends = both("A.\n", "A.\n\nWritten on the train.", "A.\n\nWritten at home.")
        XCTAssertEqual(ends.text, "A.\n\nWritten at home. Written on the train.")
        XCTAssertEqual(ends.places.map(\.isChoice), [false], "both added something, there is nothing to choose")
    }

    func testTwinsDoNotHideEachOther() {
        // One Mac removed the first of two equal sentences, the other Mac the second.
        let result = both("Yes. No. Yes.", "No. Yes.", "Yes. No.").text
        XCTAssertTrue(result.contains("Yes.") && result.contains("No."), result)
        XCTAssertEqual(both("Yes. No. Yes.", "Yes. No.", "Yes. No. Yes. Then.").text, "Yes. No. Then.")
    }

    func testWritingOnAtTheEndOfBothIsNoChoice() {
        let result = both("The end.", "The end. One more.", "The end. Another one.")
        XCTAssertEqual(result.text, "The end. Another one. One more."); XCTAssertEqual(result.places.map(\.isChoice), [false])
    }

    func testWithoutACommonVersionNothingIsLost() {
        let result = both(nil, "One. Two. Three.", "One. Three. Four.")
        for word in ["One.", "Two.", "Three.", "Four."] { XCTAssertTrue(result.text.contains(word), result.text) }
    }

    func testOtherScriptsAreNeverCutInsideACharacter() {
        let base = "Zuerst „so“. Dann… 終わり。次。\r\n👩‍👩‍👧 Ende."
        XCTAssertEqual(both(base, base.replacingOccurrences(of: "Dann", with: "Danach"), base + " Und weiter.").text, "Zuerst „so“. Danach… 終わり。次。\r\n👩‍👩‍👧 Ende. Und weiter.")
    }

    func testANovelMergesInMilliseconds() {
        var parts: [String] = []
        for i in 0..<8000 { parts.append("Sentence \(i) has a few plain words that fill the page. "); if i % 7 == 0 { parts.append("\n\n") } }
        let base = parts.joined()
        let a = base.replacingOccurrences(of: "Sentence 100 ", with: "Sentence one hundred "), b = base.replacingOccurrences(of: "Sentence 7000 ", with: "Sentence seven thousand ")
        var start = ContinuousClock.now
        let result = TextMerge.merge(base: base, a, b)
        print("a novel, \(base.utf8.count) bytes, two small changes:", ContinuousClock.now - start)
        XCTAssertTrue(result.text.contains("Sentence one hundred ") && result.text.contains("Sentence seven thousand ") && result.places.isEmpty)
        // A wholly different text of the same length must not take minutes or gigabytes.
        let other = base.replacingOccurrences(of: "Sentence", with: "Paragraph"), third = base.replacingOccurrences(of: "Sentence", with: "Line")
        start = ContinuousClock.now
        XCTAssertGreaterThan(TextMerge.merge(base: base, other, third).text.utf8.count, base.utf8.count)
        print("the same, wholly rewritten on both sides:", ContinuousClock.now - start)
    }
}
