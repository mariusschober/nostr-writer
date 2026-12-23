import XCTest
import WriterFoundation

final class TextFactsTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
    }

    func testCountsWordsAsAPersonWould() {
        func words(_ text: String) -> Int { TextFacts(Array(text.utf16)).words }
        XCTAssertEqual(words(""), 0)
        XCTAssertEqual(words("# A title\n\n- one\n- two\n"), 4)
        XCTAssertEqual(words("It’s a well-known **fact**, isn't it?"), 6)
        XCTAssertEqual(words("See [the page](https://example.com/a/b) here."), 4)
        XCTAssertEqual(words("before\n```\nlet a = 1\n```\nafter"), 2)
        XCTAssertEqual(words("Größe – und café"), 3)
        XCTAssertEqual(words("我喜欢写作"), 5)
    }

    func testFindsHeadingsOutsideCode() {
        let text = "# One\n\n```\n# not one\n```\r\n## Two\r### Three"
        XCTAssertEqual(TextFacts(Array(text.utf16)).headings.map(\.level), [1, 2, 3])
        XCTAssertEqual(TextFacts(Array(text.utf16)).headings.map(\.location), [0, 26, 33])
    }

    func testALineOfDashesMakesAHeadingOfTheLineAbove() {
        func levels(_ text: String) -> [Int] { TextFacts(utf8: Data(text.utf8)).headings.map(\.level) }
        XCTAssertEqual(levels("Title\n===\n\nPart\r\n --- \r\n"), [1, 2])
        XCTAssertEqual(levels("words\n\n---\n\nmore"), [], "a rule under nothing")
        XCTAssertEqual(levels("# One\n---\n"), [1])
        XCTAssertEqual(levels("```\n~~~\nin\n---\n```\nout\n---"), [2], "only its own sign closes a block")
        let text = "ä\n# Größe\n", heading = TextFacts(utf8: Data(text.utf8)).headings[0]
        XCTAssertEqual([heading.location, heading.byte, heading.length], [2, 3, 8])
    }

    func testAPartOfTheTextHasItsOwnCount() {
        let text = Array("one two three\nfour\n```\ncode\n```\nfive six".utf16), facts = TextFacts(text)
        func words(_ range: Range<Int>) -> Int { facts.words(in: range) { Array(text[$0]) } }
        XCTAssertEqual(words(0..<text.count), facts.words)
        XCTAssertEqual(words(4..<18), 3)
        XCTAssertEqual(words(5..<5), 0)
        XCTAssertEqual(words(20..<26), 0, "code")
        XCTAssertEqual(words(33..<37), 1)
    }

    func testPositionsAndBytesBelongTogether() {
        let string = "plain\nGröße 👩‍💻 我\r\n\u{FEFF}e\u{301}\n\nend", text = Array(string.utf16), facts = TextFacts(text)
        let read = { (range: Range<Int>) in Array(text[range]) }
        var position = 0, byte = 0, ends: Set<Int> = [0], bytes: Set<Int> = [0]
        for scalar in string.unicodeScalars {
            XCTAssertEqual(facts.byte(at: position, read: read), byte); XCTAssertEqual(facts.position(atByte: byte, read: read), position)
            position += UTF16.width(scalar); byte += UTF8.width(scalar); ends.insert(position); bytes.insert(byte)
        }
        XCTAssertEqual(facts.byte(at: position, read: read), byte)
        for one in -1...(position + 1) where !ends.contains(one) { XCTAssertNil(facts.byte(at: one, read: read), "\(one)") }
        for one in -1...(byte + 1) where !bytes.contains(one) { XCTAssertNil(facts.position(atByte: one, read: read), "\(one)") }
    }

    /// Whatever is typed, cut or put in, the kept facts equal the ones counted afresh.
    func testAnyEditGivesTheSameFactsAsCountingAfresh() {
        let bits = ["\n", "\r", "\r\n", "\n\n", "# ", "#", "## Two", "```", "~~~\n", " ", "a", "word", "It’s", "-", "'", "–", "é", "e\u{301}", "👩‍💻", "我", "](", ")", "[a](b c)", "one two three", "\n```\ncode here\n```\n", "===\n", "\n---\n"]
        var dice = Dice(state: 7)
        for round in 0..<400 {
            var text: [UInt16] = [], facts = TextFacts()
            for step in 0..<120 {
                let length = text.count
                let from = Int.random(in: 0...length, using: &dice), cut = min(length - from, Bool.random(using: &dice) ? 0 : Int.random(in: 0...12, using: &dice))
                let put = Bool.random(using: &dice) || cut == 0 ? Array(bits.randomElement(using: &dice)!.utf16) : []
                text.replaceSubrange(from..<(from + cut), with: put)
                facts.edited(from..<(from + put.count), delta: put.count - cut) { Array(text[$0]) }
                let afresh = TextFacts(text)
                XCTAssertEqual(facts.paragraphs, afresh.paragraphs, "round \(round), step \(step)")
                XCTAssertEqual(facts.utf8, String(decoding: text, as: UTF16.self).utf8.count); XCTAssertEqual(facts.utf16, text.count)
                XCTAssertEqual(facts.words, afresh.words); XCTAssertEqual(facts.headings, afresh.headings)
                if facts.paragraphs != afresh.paragraphs { return }
            }
        }
    }
}
