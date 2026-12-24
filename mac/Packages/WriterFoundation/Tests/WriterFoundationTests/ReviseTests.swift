import Foundation
import WriterFoundation
import XCTest

final class ReviseTests: XCTestCase {
    private func units(_ text: String) -> [UInt16] { Array(text.utf16) }
    private func string(_ units: [UInt16]) -> String { String(decoding: units, as: UTF16.self) }
    private func diff(_ then: String, _ now: String) -> SentenceDiff { SentenceDiff(then: units(then), now: units(now)) }

    func testATextIsItsSentences() {
        let text = "\n\n# A title\r\n\r\nOne. Two!  \n- a\n\n```\nlet a. b\n\nc\n```\nEnd"
        let all = TextUnit.all(in: units(text))
        XCTAssertEqual(all.map { string(Array(units(text)[$0.words])) }, ["# A title", "One.", "Two!", "- a", "```", "let a. b", "c", "```", "End"])
        XCTAssertEqual(all.dropFirst().map(\.words.lowerBound), all.dropLast().map(\.end))
        XCTAssertEqual(all.last?.end, text.utf16.count)
        XCTAssertEqual(TextUnit.all(in: units("  \n \n")), [])
    }

    func testWhatHappenedIsSaidInSentences() {
        let same = "My grandmother sharpened pencils with a kitchen knife. She turned the pencil, not the blade.\n\n"
        let compared = diff(same + "It was a small ritual. I thought it was thrift.\n\nWe talk about attention as if it were something we have and waste. It does not keep.\n\nThere is a word for this. Andacht means devotion.\n",
                            same + "I thought it was thrift. I know now that she was getting ready.\n\nWe talk about attention as if it were something we have and spend. It does not keep.\n\n## The size of a sentence\n\nYou cannot do that with a page. A page is too big to love at once.\n")
        XCTAssertEqual(compared.summary, "four sentences new, one changed, three gone")
        let changed = compared.items.first { $0.kind == .changed }!
        XCTAssertEqual(compared.parts(of: changed).map { "\($0.kind) \(string($0.words))" }, ["same We talk about attention as if it were something we have and ", "gone waste", "new spend", "same ."])
        XCTAssertEqual(diff("A one. B two.", "A one. B two.").summary, "nothing has changed")
        XCTAssertEqual(diff("A one. B two.\n", "A one.\n\n\nB two.").summary, "nothing has changed", "An empty line is no change")
        XCTAssertEqual(diff("The first. The second. The third. The fourth.", "The second. The third. The fourth. The first.").summary, "one sentence moved")
    }

    func testBothTextsStandOnOnePage() {
        let compared = diff("One is here. Two is gone away. Three stays.\n\nFour.", "One is here. Three stays.\n\nFour. Five came later today.")
        let page = compared.page()
        XCTAssertEqual(string(page.text), "One is here. Two is gone away. Three stays.\n\nFour. Five came later today.")
        XCTAssertEqual(page.parts.map { "\($0.kind) \(string(Array(page.text[$0.range])))" }, ["gone Two is gone away.", "new Five came later today."])
        XCTAssertEqual(page.places.count, compared.items.count)
    }

    func testOneSentenceComesBackWhereItStood() {
        func back(_ then: String, _ now: String, _ change: Int = 0) -> String {
            let compared = diff(then, now)
            return string(SentenceDiff.apply(compared.putBack(compared.changes[change])!, to: compared.now))
        }
        XCTAssertEqual(back("One. Two. Three.", "One. Three."), "One. Two. Three.")
        XCTAssertEqual(back("One. Two.\n\nThree.", "One.\n\nThree."), "One. Two.\n\nThree.")
        XCTAssertEqual(back("One.\n\nTwo.\n\nThree.", "One.\n\nThree."), "One.\n\nTwo.\n\nThree.")
        XCTAssertEqual(back("Zero. One.", "One."), "Zero. One.")
        XCTAssertEqual(back("One. Two.", "One."), "One. Two.")
        XCTAssertEqual(back("One. Three.", "One. Two. Three."), "One. Three.")
        XCTAssertEqual(back("One.\n\nThree.", "One.\n\nTwo.\n\nThree."), "One.\n\nThree.")
        XCTAssertEqual(back("One.", "One. Two."), "One.")
        XCTAssertEqual(back("Only.", ""), "Only.")
        XCTAssertEqual(back("She had a very long day.", "She had a long day."), "She had a very long day.")
    }

    /// Whatever was done to a text, taking back one change after the other ends where it began.
    func testEveryChangeCanBeTakenBack() {
        var random = Seeded(state: 71)
        let words = ["river", "old", "mill", "asked", "nobody", "slow", "letter", "past", "it", "the", "Häuser", "😀"]
        func sentence() -> String { (0..<Int.random(in: 1...9, using: &random)).map { _ in words.randomElement(using: &random)! }.joined(separator: " ").capitalized + [".", "!", "?"].randomElement(using: &random)! }
        func paragraph() -> String { ["", "", "", "- ", "> ", "## "].randomElement(using: &random)! + (0..<Int.random(in: 1...5, using: &random)).map { _ in sentence() }.joined(separator: " ") }
        for round in 0..<2_000 {
            let then = (0..<Int.random(in: 1...6, using: &random)).map { _ in paragraph() }.joined(separator: "\n\n")
            var now = then
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                var parts = now.components(separatedBy: " ")
                let place = Int.random(in: 0..<parts.count, using: &random)
                switch Int.random(in: 0..<4, using: &random) {
                case 0: parts.removeSubrange(place..<min(parts.count, place + Int.random(in: 1...12, using: &random)))
                case 1: parts.insert(sentence(), at: place)
                case 2: parts[place] = words.randomElement(using: &random)!
                default: parts.insert("\n\n" + paragraph() + "\n\n", at: place)
                }
                now = parts.joined(separator: " ")
            }
            var text = units(now)
            for _ in 0..<200 {
                let compared = SentenceDiff(then: units(then), now: text)
                guard let change = compared.changes.randomElement(using: &random) else { break }
                text = SentenceDiff.apply(compared.putBack(change)!, to: text)
            }
            let left = SentenceDiff(then: units(then), now: text)
            XCTAssertEqual(left.changes, [Int](), "round \(round)\n\(then)\n---\n\(now)")
            func sentences(_ text: [UInt16]) -> [String] { TextUnit.all(in: text).map { string(Array(text[$0.words])) }.sorted() }
            guard sentences(text) == sentences(units(then)) else { return XCTFail("round \(round)\n\(then)\n--- now\n\(now)\n--- after\n\(string(text))") }
        }
    }

    func testRhythmPointsAtWhatTakesTheBreath() {
        let long = (0..<52).map { $0 == 0 ? "Word" : "word" }.joined(separator: " ") + "."
        let rhythm = Rhythm(units("# A heading of words\n\nFour words are here. \(long) And three more.\n\n```\nnot a sentence. at all\n```\n"))
        XCTAssertEqual(rhythm.sentences.map(\.words), [4, 52, 3])
        XCTAssertEqual(rhythm.marks.map(\.title), ["52 words"])
        XCTAssertEqual(rhythm.marks.first?.note, "The longest sentence here. The others have 4 on average. Read it aloud, and trust your breath.")
        let alike = Rhythm(units((0..<5).map { _ in "The old mill turns so very slowly now again." }.joined(separator: " ") + " Short one."))
        XCTAssertEqual(alike.marks.map(\.title), ["Five alike"])
        XCTAssertEqual(alike.marks.first?.sentences, 0..<5)
        XCTAssertEqual(alike.marks.first?.note, "Five sentences in a row have 9 words. If it sounds like marching, break step.")
        XCTAssertEqual(Rhythm(units("One here. And two are here.")).marks.map(\.title), ["4 words"])
        XCTAssertEqual(Rhythm(units("")).marks, [])
        let many = Rhythm(units((0..<7_000).map { "Sentence \($0) " + String(repeating: "x ", count: $0 % 7) + "ends." }.joined(separator: " ")))
        XCTAssertEqual(many.sentences.count, 7_000)
    }

    func testAMonthOfVersionsHasTenStops() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10))!.timeIntervalSince1970
        var entries: [Stop.Entry] = [], id: Int64 = 0
        func add(_ daysAgo: Double, _ hour: Double, _ kind: Stop.Entry.Kind = .plain, size: Int = 1_000) {
            id += 1
            entries.append(.init(id: id, at: calendar.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970 - daysAgo * 86_400 + hour * 3_600, kind: kind, size: size))
        }
        for day in stride(from: 30.0, to: 1, by: -1) { add(day, 9); add(day, 9.1, day == 11 ? .published : .plain) }
        add(1, 7); add(1, 7 + 5 / 60); add(1, 22 + 2 / 3); add(0, 9, .big, size: 2_000); add(0, 9.2)
        let stops = Stop.choose(entries, now: now, calendar: calendar)
        XCTAssertEqual(stops.count, 10)
        XCTAssertEqual(stops.prefix(4).map(\.title), ["Now", "Today, 9:12", "Yesterday, 22:40", "Yesterday, 7:05"])
        XCTAssertEqual(stops.last?.title, "23 November"); XCTAssertEqual(stops.last?.note, "the first sentence")
        XCTAssertEqual(stops.first { $0.note == "what readers have" }?.title, "Published, 12 December")
        XCTAssertEqual(stops[Stop.start(in: stops, now: now)].note, "what readers have")
        XCTAssertEqual(stops.map(\.at), stops.map(\.at).sorted(by: >))

        let today = Stop.choose([.init(id: 1, at: now - 7_200, size: 40), .init(id: 2, at: now - 60, kind: .big, size: 900), .init(id: 3, at: now - 30, size: 100)], now: now, calendar: calendar)
        XCTAssertEqual(today.map(\.id), [nil, 3, 1])
        XCTAssertEqual(Stop.start(in: today, now: now), 2)
        XCTAssertEqual(Stop.choose([], now: now, calendar: calendar).map(\.title), ["Now"])
        // The clock was set back: nothing breaks, and the order stays.
        XCTAssertEqual(Stop.choose([.init(id: 1, at: now + 90_000), .init(id: 2, at: now - 10)], now: now, calendar: calendar).map(\.id), [nil, 2, 1])
        let thrice = Stop.choose([.init(id: 1, at: now - 9e5, kind: .published), .init(id: 2, at: now - 6e5, kind: .published), .init(id: 3, at: now - 3e5, kind: .published)], now: now, calendar: calendar)
        XCTAssertEqual(thrice.filter { $0.note == "what readers have" }.map(\.id), [3])
    }
}
