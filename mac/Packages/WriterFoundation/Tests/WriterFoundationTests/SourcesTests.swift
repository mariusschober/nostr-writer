import Foundation
@testable import WriterFoundation
import XCTest

final class SourcesTests: XCTestCase {
    /// A text and its marks, edited as the app would.
    private struct Page {
        var text = Data(), marks = SourceMarks(), now = 1_000.0
        mutating func put(_ words: String, at place: Int? = nil, over gone: Int = 0, _ origin: EditOrigin = .directNativeInput) {
            let place = place ?? text.count, range = place..<(place + gone)
            marks.edit(at: place, gone: Data(text[range]), come: Data(words.utf8), origin: origin, now: now, from: nil)
            text.replaceSubrange(range, with: Data(words.utf8))
        }
        var units: [UInt16] { Array(String(decoding: text, as: UTF8.self).utf16) }
        var said: String { marks.count(in: units).said }
        func words(_ kind: SourceMark.Kind) -> [String] { marks.marks.filter { $0.kind == kind }.map { String(decoding: text[$0.range], as: UTF8.self) } }
    }

    func testTypedPastedAndSaid() {
        var page = Page()
        page.put("I wrote this. ")
        page.put("Somebody else wrote that.", .pasteExternal)
        page.put(" And I went on.")
        XCTAssertEqual(page.said, "Typed here 7 words, pasted 4.")
        page.put("really ", at: 23)
        XCTAssertEqual(page.words(.pasted), ["Somebody ", "else wrote that."], "Typed inside, it is two")
        page.put("", at: 23, over: 7, .undo(UUID()))
        XCTAssertEqual(page.words(.pasted), ["Somebody else wrote that."], "and one again")
        page.put(" Hello", .knownAssistance(.dictation)); page.now += 5
        page.put(" there", .knownAssistance(.dictation))
        XCTAssertEqual(page.words(.dictated), [" Hello there"])
        page.marks.say(SourceMark(range: 23..<27, kind: .quotation, when: 1, from: "A book"))
        XCTAssertEqual(page.said, "Typed here 7 words, pasted 3, dictated 2, quoted 1.")
        XCTAssertTrue(page.marks.isQuotation(24..<25))
    }

    func testWordsKeepWhatTheyWereOnTheirWay() {
        var page = Page()
        page.put("Mine one. "); page.put("Theirs two. ", .pasteExternal); page.put("Mine three.")
        // Cut and pasted elsewhere, with some of one's own around it.
        let cut = String(decoding: page.text[5..<22], as: UTF8.self)
        page.put("", at: 5, over: 17, .cut)
        XCTAssertEqual(page.words(.pasted), [])
        page.put(cut, .internalMove(UUID()))
        XCTAssertEqual(page.words(.pasted), ["Theirs two. "])
        // Deleted key by key, and back at once.
        let end = page.text.count
        for place in ((end - 6)..<end).reversed() { page.put("", at: place, over: 1) }
        page.put(" two. ", .undo(UUID()))
        XCTAssertEqual(page.words(.pasted), ["Theirs two. "])
        // Copied into another text.
        let place = page.text.range(of: Data("Theirs".utf8))!
        var other = Page()
        other.marks.remember(page.marks.carry(Data(page.text[place]), at: place.lowerBound))
        other.put("Theirs", .internalCopy(UUID()))
        XCTAssertEqual(other.words(.pasted), ["Theirs"])
        // Made bold, and a paragraph moved.
        var third = Page()
        third.put("Mine.\nTheirs is long.", .directNativeInput)
        third.marks.say(SourceMark(range: 6..<21, kind: .pasted, when: 1))
        third.put("Theirs is long.\nMine.", at: 0, over: 21, .formatting)
        XCTAssertEqual(third.words(.pasted), ["Theirs is long."])
        third.put("Theirs is **long**.\nMine.", at: 0, over: 21, .formatting)
        XCTAssertEqual(third.words(.pasted).joined(), "Theirs is long.")
    }

    func testAnotherAppChangedTheFile() {
        var page = Page()
        page.put("Häuser stehen hier. Das habe ich getippt.\n\n"); page.put("Das kam von anderswo.", .pasteExternal)
        let new = "Neu ist dieser Satz. Häuser stehen hier. Das habe ich gestern getippt.\n\nDas kam von anderswo."
        var marks = page.marks
        marks.comesBack(from: page.text, to: Data(new.utf8), now: 5)
        page.text = Data(new.utf8); page.marks = marks
        XCTAssertEqual(page.words(.pasted), ["Das kam von anderswo."])
        XCTAssertEqual(page.words(.elsewhere).map { $0.trimmingCharacters(in: .whitespaces) }, ["Neu ist dieser Satz.", "gestern"])
        marks.comesBack(from: nil, to: page.text, now: 6)
        XCTAssertEqual(marks.count(in: page.units).typed, 0, "Never said to be typed if the app hasn't seen it")
        XCTAssertEqual(SourceMarks.foundHere(bytes: 0, at: 1).marks, [])
    }

    func testNumbersAlwaysAddUp() throws {
        var random = Seeded(state: 5), page = Page()
        let words = ["one ", "Häuser ", "😀 ", "two. ", "\n\n", "it’s ", "`x` ", "字"]
        let origins: [EditOrigin] = [.directNativeInput, .pasteExternal, .cut, .undo(UUID()), .internalMove(UUID()), .formatting, .externalReload, .knownAssistance(.dictation), .knownAssistance(.spelling)]
        for round in 0..<3_000 {
            let units = Array(String(decoding: page.text, as: UTF8.self).unicodeScalars), a = Int.random(in: 0...units.count, using: &random), b = min(units.count, a + Int.random(in: 0...12, using: &random))
            func bytes(_ count: Int) -> Int { units[..<count].reduce(0) { $0 + UTF8.width($1) } }
            let place = bytes(a), new = page.text.count > 400 ? "" : (0..<Int.random(in: 0...4, using: &random)).map { _ in words.randomElement(using: &random)! }.joined()
            page.now += 1
            page.put(new, at: place, over: bytes(b) - place, origins.randomElement(using: &random)!)
            var last = 0
            for mark in page.marks.marks {
                guard mark.range.lowerBound >= last, mark.range.upperBound <= page.text.count, String(data: page.text[mark.range], encoding: .utf8) != nil else { return XCTFail("Round \(round): \(mark.range)") }
                last = mark.range.upperBound
            }
            XCTAssertEqual(Set(page.marks.marks.map(\.id)).count, page.marks.marks.count)
            let tally = page.marks.count(in: page.units)
            XCTAssertEqual(tally.typed + tally.others.values.reduce(0, +), TextFacts(page.units).words, "Round \(round)")
        }
        let back = try JSONDecoder().decode(SourceMarks.self, from: JSONEncoder().encode(page.marks))
        XCTAssertEqual(back, page.marks)
    }

    func testThePastOfASentence() {
        func units(_ text: String) -> [UInt16] { Array(text.utf16) }
        let now = "First. The old mill turns slowly in the wind. Last."
        var past = SentencePast(of: 12, in: units(now), now: 10)!
        XCTAssertFalse(past.look(at: units("First. The old mill turns slowly in the wind."), from: 9))
        XCTAssertTrue(past.look(at: units("The old mill turns in the wind. First and new."), from: 8))
        XCTAssertFalse(past.look(at: units("The old mill turns slowly in the wind."), from: 7))
        XCTAssertFalse(past.look(at: units("The old mill turns in the wind."), from: 6))
        XCTAssertTrue(past.look(at: units("The mill turns in wind."), from: 5))
        XCTAssertFalse(past.look(at: units("Nothing."), from: 4))
        XCTAssertTrue(past.isFinished)
        XCTAssertEqual(past.wordings.map { String(decoding: $0.words, as: UTF16.self) }, ["The old mill turns slowly in the wind.", "The old mill turns in the wind.", "The mill turns in wind."])
        XCTAssertEqual(past.wordings.map(\.at), [10, 6, 5])
        XCTAssertNil(SentencePast(of: 0, in: [], now: 1))
    }

    func testPassagesLieBeside() throws {
        var aside = SetAside()
        XCTAssertFalse(aside.cut("One sentence only.", at: 0))
        XCTAssertTrue(aside.cut("Two of them. Here they are.", at: 0, after: "Before."))
        XCTAssertFalse(aside.cut("Two of them. Here they are.\n", at: 1), "Once is enough")
        aside.park(.init(text: "A thought", when: 0, how: .parked))
        let text = Array("Start. Before. After.".utf16)
        XCTAssertEqual(SetAside.place(of: aside.passages[1], in: text), 14)
        XCTAssertEqual(SetAside.sentence(before: 15, in: text), "Before.")
        let back = try JSONDecoder().decode(SetAside.self, from: JSONEncoder().encode(aside))
        XCTAssertEqual(back, aside)
        XCTAssertTrue(aside.tidy(now: 31 * 86_400))
        XCTAssertEqual(aside.passages.map(\.text), ["A thought"])
        XCTAssertTrue(aside.returned(" A thought"))
        XCTAssertEqual(aside.passages, [])
        XCTAssertEqual(Meant(lens: "rhythm", sentence: Array(" It is so. ".utf16)), Meant(lens: "rhythm", sentence: Array("It is so.".utf16)))
    }

    /// Whatever is cut and brought back, no word is lost and none doubled.
    func testAThousandCutsAndReturns() {
        var random = Seeded(state: 9), aside = SetAside(), text = (1...60).map { "Sentence number \($0) stands here." }
        let all = text.sorted()
        for round in 0..<1_000 {
            if Bool.random(using: &random), text.count > 4 {
                let from = Int.random(in: 0..<(text.count - 3), using: &random), part = Array(text[from..<(from + 3)])
                text.removeSubrange(from..<(from + 3))
                XCTAssertTrue(aside.cut(part.joined(separator: " "), at: Double(round)))
            } else if let one = aside.passages.randomElement(using: &random) {
                aside.take(one.id)
                let whole = Array(one.text.utf16)
                text.insert(contentsOf: TextUnit.all(in: whole).map { String(decoding: whole[$0.words], as: UTF16.self) }, at: Int.random(in: 0...text.count, using: &random))
            }
            let beside = aside.passages.flatMap { one in let whole = Array(one.text.utf16); return TextUnit.all(in: whole).map { String(decoding: whole[$0.words], as: UTF16.self) } }
            XCTAssertEqual((text + beside).sorted(), all)
        }
    }
}

final class SpokenTextTests: XCTestCase {
    func testOnlyWordsAreRead() {
        let text = "# A **title**\n\nSee [the *mill*](https://a.b/c) now. It ~~was~~ is `x` old. <!-- not this -->\n\n```\ncode\n```\n- snake_case stays"
        let found = SpokenText.sentences(of: Array(text.utf16), in: 0..<text.utf16.count)
        XCTAssertEqual(found.map(\.words).prefix(2), ["A title", "See the mill now."])
        XCTAssertTrue(found[0].isHeading)
        XCTAssertFalse(found.contains { $0.words.contains("code\n") || $0.words.contains("not this") || $0.words.contains("https") })
        XCTAssertEqual(found.last?.words, "snake_case stays")
        let part = SpokenText.sentences(of: Array(text.utf16), in: 15..<30)
        XCTAssertEqual(part.count, 1)
    }
}
