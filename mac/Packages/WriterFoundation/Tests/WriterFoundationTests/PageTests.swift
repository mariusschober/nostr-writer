import WriterFoundation
import XCTest

final class PageTests: XCTestCase {
    private func parts(_ line: String, from: Int = 0) -> [String] {
        let units = Array(line.utf16)
        return Sentences.ranges(in: units, from: from).map { String(decoding: units[$0], as: UTF16.self) }
    }

    /// "|" stands where one sentence ends and the next begins.
    func testSentencesAreWhatAReaderWouldSay() {
        let lines = """
        One. |Two! |Three? |Four… |Five.
        No end here
        What?! |Really?? |Yes...
        “Really?” she asked. |“Yes.” |He left.
        "Go." |She went.
        He said “no.” |Then he left.
        (Not now.) |Later.
        [Later.] |Now.
        **Bold.** |Next.
        _Slow._ |Next.
        Version 2.5 is out. |Get it.
        See https://example.com/a.b?c=d for more. |Bye.
        See example.com. |Bye.
        It costs 3.50 euros. |Cheap!
        Dr. Meyer met Mr. Smith and Mrs. Jones. |They talked.
        J. R. R. Tolkien wrote it. |I read it.
        That was I. |Nobody else.
        We need milk, eggs, etc. and bread. |Go.
        This is, i.e. it was, e.g. Monday. |Fine.
        See fig. 3 and No. 7. |Good.
        He turned 12. |Then 13.
        It was 1999. |A good year.
        And then ... nothing. |Silence.
        And then… nothing. |Silence.
        Wait… |What?
        Party 🎉! |More 🙂. |Done.
        Ende. |👩‍💻 schreibt.
        Das ist z. B. so, d. h. genau so. |Gut.
        Am 3. März kam er. |Am 24. Dezember nicht.
        Er kam bzw. ging. |Prof. Dr. Klein blieb.
        „Wirklich?“, fragte sie. |„Ja.“ |Er ging.
        Vgl. Seite 3. |Dann Nr. 4.
        Das sind ca. 5 Meter. |Mehr nicht.
        Äpfel sind gut. |Öl auch. |Über alles.
        Es war u. a. schön usw. und so. |Ende.
        « Vraiment ? » dit-elle. |Il partit.
        M. Dupont et Mme. Durand arrivent. |Bonjour !
        C'est env. 3 km. |Loin.
        Il dit : « Oui. » |Puis rien.
        ¿Qué? |¡Nada! |Vale.
        ¿Vienes? |¿O no?
        Llegó tarde. |Él también.
        他来了。|她走了！|真的吗？|是。
        他说：“好。”|然后走了。
        我喜欢 Swift。|你呢？
        A sentence. |(With a note.) |And more.
        First.No space here. |Next.
        End.  |Two spaces.
        Point 1. |Point 2.
        7B. |Next.
        Tab.\t|Next.
        """.split(separator: "\n").map(String.init)
        XCTAssertGreaterThanOrEqual(lines.count, 50)
        for line in lines {
            let expected = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            XCTAssertEqual(parts(line.replacingOccurrences(of: "|", with: "")), expected, line)
        }
    }

    func testATextIsCountedInSentences() {
        XCTAssertEqual(Sentences.count(in: ""), 0)
        XCTAssertEqual(Sentences.count(in: "# A title\n\nOne here. Two there!\r\n\r\n- a thing\n- \n\n   \nz. B. nothing"), 5)
    }

    func testSentencesGiveTheLineBackWhateverIsInIt() {
        let bits = ["a", "A", ". ", ".", "!", "?", "…", "。", " ", "”", "**", "_", "Dr", "3", "März", "👩‍💻", "e\u{301}", "\n", "\r\n", "(", "]", "\u{A0}", "z", "I"]
        for _ in 0..<5_000 {
            let units = Array((0..<Int.random(in: 0...14)).map { _ in bits.randomElement()! }.joined().utf16), from = Int.random(in: 0...units.count)
            // Not between the two halves of a pair.
            if from < units.count, UTF16.isTrailSurrogate(units[from]) { continue }
            let ranges = Sentences.ranges(in: units, from: from)
            XCTAssertEqual(ranges.flatMap { Array(units[$0]) }, Array(units[from...]))
            XCTAssertFalse(ranges.contains(where: \.isEmpty))
        }
        XCTAssertEqual(parts("- One. Two.", from: 2), ["One. ", "Two."])
        XCTAssertEqual(Sentences.index(of: 5, in: [0..<5, 5..<9]), 1); XCTAssertEqual(Sentences.index(of: 9, in: [0..<5, 5..<9]), 1); XCTAssertNil(Sentences.index(of: 0, in: []))
    }

    // MARK: Ink

    private struct Hand {
        var text: [UInt16] = [], ink = InkState(), now = 0.0
        mutating func type(_ words: String, every: Double = 0.1) {
            for one in words.utf16 {
                now += every; ink.passes(at: now)
                text.append(one)
                ink.edited(EditSpan((text.count - 1)..<text.count, delta: 1))
                let sentence = Sentences.ranges(in: text).last!
                ink.changed(sentence, ending: Sentences.ending(of: text[sentence]), at: now)
            }
        }
        mutating func rests(_ seconds: Double) { now += seconds; ink.passes(at: now) }
        func wetness(_ place: Int) -> Double { ink.wetness(at: place, now: now) }
    }

    func testWhatIsBeingWrittenIsWetAndDriesWhenItIsFinished() {
        var hand = Hand()
        hand.type("Still writing"); hand.rests(3_600)
        XCTAssertEqual(hand.wetness(0), 1, "an unfinished sentence waits as long as its author")
        hand.type("."); hand.rests(0.5)
        XCTAssertEqual(hand.wetness(0), 1)
        XCTAssertEqual(hand.ink.due ?? 0, hand.now + 0.1, accuracy: 0.001)
        hand.rests(0.1); XCTAssertTrue(hand.ink.isDrying)
        hand.rests(0.45); XCTAssertTrue((0.1..<0.9).contains(hand.wetness(0)))
        hand.rests(0.5); XCTAssertEqual(hand.wetness(0), 0)
        XCTAssertFalse(hand.ink.isDrying); XCTAssertNil(hand.ink.due); XCTAssertNil(hand.ink.wet)
    }

    func testTheNextSentenceIsWetWhileTheLastOnesDry() {
        var hand = Hand()
        hand.type("Yes… ")
        XCTAssertTrue(hand.ink.isDrying, "a space after the end is enough")
        hand.type("**Good.** ", every: 0.05); hand.type("And", every: 0.05)
        XCTAssertEqual(hand.ink.drying.count, 2)
        XCTAssertEqual(hand.wetness(hand.text.count - 1), 1)
        XCTAssertLessThan(hand.wetness(0), hand.wetness(6))
        hand.rests(1); XCTAssertEqual(hand.wetness(0), 0); XCTAssertEqual(hand.wetness(hand.text.count - 1), 1)
    }

    func testLeavingDriesAndLookingDoesNothing() {
        var hand = Hand()
        hand.type("One. Two")
        hand.rests(2)
        hand.ink.visits(0..<5, at: hand.now)
        XCTAssertNil(hand.ink.wet); XCTAssertEqual(hand.ink.drying.map(\.range), [5..<8])
        XCTAssertEqual(hand.wetness(0), 0, "only looked at")
        hand.rests(1)
        hand.ink.changed(0..<5, ending: (true, false), at: hand.now)
        XCTAssertEqual(hand.wetness(0), 1)
        hand.ink.edited(EditSpan(0..<3, delta: 3))
        XCTAssertEqual(hand.ink.wet, 3..<8)
        hand.ink.edited(EditSpan(0..<0, delta: -8)); XCTAssertNil(hand.ink.wet)
    }

    func testInkDriesEvenlyFromFreshToDry() {
        var ink = InkState()
        ink.changed(0..<4, ending: (true, true), at: 0)
        let steps = stride(from: 0, through: 0.9, by: 0.03).map { ink.wetness(at: 0, now: $0) }
        XCTAssertEqual(steps.first!, 1, accuracy: 0.001); XCTAssertEqual(steps.last!, 0, accuracy: 0.001)
        XCTAssertEqual(steps, steps.sorted(by: >))
    }

    // MARK: The writing line

    func testTheHandsAlwaysWriteAtTheSameHeight() {
        var line = WritingLine(isOn: true)
        XCTAssertNil(line.follow(caret: (500, 34), visible: (200, 800), .typing), "where typing begins is the line")
        XCTAssertEqual(line.anchor, 300)
        XCTAssertEqual(line.follow(caret: (534, 34), visible: (200, 800), .typing), 234, "up by exactly one line")
        XCTAssertNil(line.follow(caret: (534, 34), visible: (234, 800), .typing))
        line.pause()
        XCTAssertNil(line.anchor, "a click moves nothing")
        XCTAssertNil(line.follow(caret: (900, 34), visible: (234, 800), .typing)); XCTAssertEqual(line.anchor, 666)
        XCTAssertEqual(line.follow(caret: (5_000, 34), visible: (234, 800), .typing), 4_640, "from outside back to 45 %")
        XCTAssertEqual(line.follow(caret: (1_000, 34), visible: (900, 800), .switchedOn), 640)
    }

    func testWithoutTheLineOnlyTheLowerEdgeCounts() {
        var line = WritingLine()
        XCTAssertNil(line.follow(caret: (500, 34), visible: (0, 800), .typing))
        XCTAssertEqual(line.follow(caret: (650, 34), visible: (0, 800), .typing), 14)
        XCTAssertNil(line.follow(caret: (650, 34), visible: (14, 800), .typing))
        XCTAssertEqual(line.follow(caret: (100, 34), visible: (600, 800), .typing), -260)
        line.pause()
        XCTAssertNil(line.follow(caret: (100, 34), visible: (60, 800), .switchedOn), "off")
    }
}
