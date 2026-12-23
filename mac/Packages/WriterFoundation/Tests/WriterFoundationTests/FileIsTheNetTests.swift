import XCTest
@testable import WriterFoundation

final class AutosaveClockTests: XCTestCase {
    /// Plays keystrokes and saves; returns when saves began.
    private func play(keys: [Double], bytes: Int, saveTakes: Double = 0, until end: Double) -> [Double] {
        var clock = AutosaveClock(), saves: [Double] = [], keys = keys[...], finish: Double?
        var now = 0.0
        while now <= end {
            if let at = finish, at <= now { clock.saved(at: at); finish = nil }
            while let key = keys.first, key <= now { clock.changed(at: key); keys.removeFirst() }
            if let due = clock.due(bytes: bytes), due <= now { clock.began(); saves.append(now); finish = now + saveTakes }
            now += 0.05
        }
        XCTAssertFalse(clock.hasUnsavedWords, "at the end everything is in the file")
        return saves
    }

    func testAPauseSavesOnce() {
        let saves = play(keys: [1, 1.2, 1.4], bytes: 400, until: 60)
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves[0], 3, accuracy: 0.11)
    }

    func testWithoutAPauseItSavesAllTheSame() {
        let keys = stride(from: 0, to: 300, by: 0.2).map { $0 }
        let short = play(keys: keys, bytes: 400, until: 320)
        XCTAssertTrue(zip(short, short.dropFirst()).allSatisfy { $1 - $0 <= 4.3 && $1 - $0 >= 1.9 }, "\(short.prefix(5))")
        let novel = play(keys: keys, bytes: 645_000, saveTakes: 0.3, until: 330)
        XCTAssertTrue(zip(novel, novel.dropFirst()).allSatisfy { $1 - $0 >= 9.8 }, "\(novel.prefix(5))")
        XCTAssertLessThanOrEqual(novel[0], 10.1)
        XCTAssertLessThanOrEqual(novel.count, 33)
    }

    func testWhatIsTypedDuringASlowSaveIsSavedNext() {
        let saves = play(keys: [0, 3], bytes: 400, saveTakes: 5, until: 40)
        XCTAssertEqual(saves.count, 2)
        XCTAssertEqual(saves[1], 9, accuracy: 0.15)
    }

    func testAFailedSaveIsTriedAgainLaterAndLater() {
        var clock = AutosaveClock()
        clock.changed(at: 0)
        var moments: [Double] = []
        for _ in 0..<5 {
            let due = clock.due(bytes: 10)!
            moments.append(due); clock.began(); XCTAssertNil(clock.due(bytes: 10)); clock.failed(at: due)
            XCTAssertTrue(clock.hasUnsavedWords); XCTAssertTrue(clock.hasFailed)
            clock.changed(at: due + 1)
        }
        XCTAssertEqual(moments, [2, 7, 22, 82, 142])
        clock.began(); clock.saved(at: 143)
        XCTAssertFalse(clock.hasFailed); XCTAssertNil(clock.due(bytes: 10))
    }
}

final class FileNameTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_798_027_200) // 23 December 2026, noon in Greenwich
    private var greenwich: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }
    private func name(_ text: String, writing: Bool = false) -> String { FileName.suggested(for: text, on: day, isStillWriting: writing, calendar: greenwich) }

    func testNamesComeFromTheFirstLine() {
        XCTAssertEqual(name("# On paying *attention*\n\nMy grandmother"), "On paying attention")
        XCTAssertEqual(name("\n\nMy grandmother sharpened pencils with a kitchen knife. She turned the pencil, not the blade."), "My grandmother sharpened pencils with a kitchen knife")
        XCTAssertEqual(name("My grandmother sharpened pencils"), "My grandmother sharpened pencils")
        XCTAssertEqual(name("- [ ] Buy **bread** and [milk](https://example.com)"), "Buy bread and milk")
        XCTAssertEqual(name("> \"Who is it?\" she asked"), "\"Who is it?\" she asked")
        XCTAssertEqual(name("2026/12 : a \\ slash"), "2026 12 a slash")
        XCTAssertEqual(name("...hidden"), "hidden")
        XCTAssertEqual(name("snake_case and 3 * 4 * 5"), "snake_case and 3 * 4 * 5")
        XCTAssertEqual(name("第一章 终わり"), "第一章 终わり")
        XCTAssertEqual(name("🙂🙂"), "🙂🙂")
        XCTAssertEqual(name("Straße\r\nzwei"), "Straße")
    }

    func testTextsWithoutWordsAreNamedAfterTheDay() {
        for text in ["", "\n\n", "# ", "---", "```", "..."] { XCTAssertEqual(name(text), "Text of 23 December", text) }
        XCTAssertEqual(name("My gran", writing: true), "Text of 23 December")
        XCTAssertEqual(name("My grandmother sharpened", writing: true), "My grandmother sharpened")
        XCTAssertEqual(name("Dear Ada\n", writing: true), "Dear Ada")
    }

    func testLongNamesEndBetweenWords() {
        let long = name(String(repeating: "word ", count: 60))
        XCTAssertEqual(long, String(repeating: "word ", count: 12).trimmingCharacters(in: .whitespaces))
        XCTAssertEqual(name(String(repeating: "x", count: 300)).count, 60)
        XCTAssertLessThanOrEqual(name(String(repeating: "👩‍👩‍👧", count: 100)).utf8.count, 200)
    }

    func testATakenNameGetsANumber() {
        let taken: Set = ["Dear Ada", "Dear Ada 2"]
        XCTAssertEqual(FileName.free("Dear Ada") { taken.contains($0) }, "Dear Ada 3")
        XCTAssertEqual(FileName.free("Dear Bob") { taken.contains($0) }, "Dear Bob")
    }
}

final class TextChangeTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return (state ^ (state >> 29)) &* 0xBF58476D1CE4E5B9 }
    }

    private func apply(_ changes: [TextChange], to text: String) -> String {
        let page = NSMutableString(string: text)
        for change in changes.reversed() { page.replaceCharacters(in: change.range, with: change.text) }
        return page as String
    }

    func testOnlyWhatDiffersIsTouched() {
        let old = "One light. A table by the window. Someone writes.", new = "One light. A small table by the window. Someone writes. The end."
        XCTAssertEqual(TextChange.between(old, new), [.init(range: NSRange(location: 13, length: 0), text: "small "), .init(range: NSRange(location: 49, length: 0), text: " The end.")])
        XCTAssertEqual(TextChange.between(old, old), [])
        XCTAssertEqual(TextChange.between("One.  Two.", "One. Two."), [.init(range: NSRange(location: 5, length: 1), text: "")])
        // The same letter written in two ways is a change.
        XCTAssertEqual(apply(TextChange.between("Cafe\u{301}.", "Caf\u{E9}."), to: "Cafe\u{301}.").utf8.count, "Caf\u{E9}.".utf8.count)
    }

    func testRandomTextsArriveByteForByte() {
        var dice = Dice(state: 7)
        let pieces = ["One. ", "Two two. ", "\n", "\r\n", "\n\n", "Wörter… ", "👩‍👩‍👧 ", "e\u{301}", "\u{E9}", "北京。", "“So,” ", "- item\n", " ", "x"]
        for _ in 0..<3_000 {
            var a = (0..<Int.random(in: 0...14, using: &dice)).map { _ in pieces.randomElement(using: &dice)! }
            let old = a.joined()
            for _ in 0..<Int.random(in: 1...4, using: &dice) {
                let at = Int.random(in: 0...a.count, using: &dice)
                if Bool.random(using: &dice) || at == a.count { a.insert(pieces.randomElement(using: &dice)!, at: at) } else { a.remove(at: at) }
            }
            let new = a.joined(), changes = TextChange.between(old, new), result = apply(changes, to: old)
            XCTAssertEqual(Array(result.utf8), Array(new.utf8), "\(old.debugDescription) to \(new.debugDescription)")
            let page = old as NSString, after = new as NSString
            for place in 0...page.length {
                let moved = TextChange.place(place, after: changes)
                XCTAssertTrue((0...after.length).contains(moved))
                let untouched = !changes.contains { $0.range.location < place && NSMaxRange($0.range) >= place }
                if place > 0, untouched { XCTAssertEqual(page.character(at: place - 1), after.character(at: moved - 1), "the letter before the caret") }
            }
        }
    }
}

final class WriterMemoryTests: XCTestCase {
    func testMemorySurvivesAndADamagedFileCostsOnlyItself() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "memory-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: url) }
        let number = UUID(), memory = try WriterMemory(url)
        XCTAssertEqual(memory.library(), .init()); XCTAssertEqual(memory.note(number), .init()); XCTAssertEqual(memory.quickNote(), "")
        var note = WriterMemory.Note(); note.selection = .init(location: 4, length: 2); note.isMadeByApp = true
        try memory.keep(note, for: number)
        var library = WriterMemory.Library(); library.texts[number.uuidString] = .init(path: "/a.md", isPinned: true)
        try memory.keep(library)
        try memory.keep(.init(windows: [.init(number: number, path: "/a.md", frame: .init(x: 1, y: 2, width: 3, height: 4))], savedAt: 5))
        try memory.keepQuickNote("Milk")
        let again = try WriterMemory(url)
        XCTAssertEqual(again.note(number), note); XCTAssertEqual(again.library(), library)
        XCTAssertEqual(again.session().windows.first?.frame.width, 3); XCTAssertEqual(again.quickNote(), "Milk")

        try Data("{ damaged".utf8).write(to: url.appending(path: "library.json"))
        XCTAssertEqual(again.library(), .init())
        XCTAssertEqual(again.note(number), note)
        XCTAssertEqual(try Data(contentsOf: url.appending(path: "library.json unreadable")), Data("{ damaged".utf8))
    }

    func testAnOrderlyEndIsKnown() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "memory-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .ours(let first, false) = RunningMark.take(in: url) else { return XCTFail("the first one") }
        guard case .taken(let holder) = RunningMark.take(in: url) else { return XCTFail("one app at a time") }
        XCTAssertEqual(holder, getpid())
        first.end()
        do {
            guard case .ours(let second, false) = RunningMark.take(in: url) else { return XCTFail("after an orderly end") }
            withExtendedLifetime(second) {}
        }
        guard case .ours(_, true) = RunningMark.take(in: url) else { return XCTFail("nobody said goodbye") }
    }

    /// The system lets go of a killed program's lock.
    func testAfterAKillTheNextOneStartsAndKnows() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "memory-\(UUID())", directoryHint: .isDirectory), file = url.appending(path: "Running")
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let other = Process()
        other.executableURL = URL(filePath: "/usr/bin/env")
        other.arguments = ["python3", "-c", "import fcntl,os,sys,time\nf=open(sys.argv[1],'w');fcntl.flock(f,fcntl.LOCK_EX);f.write(str(os.getpid()));f.flush();time.sleep(60)", file.path]
        try other.run()
        defer { if other.isRunning { kill(other.processIdentifier, SIGKILL) } }
        for _ in 0..<500 where (try? String(contentsOf: file, encoding: .utf8))?.isEmpty != false { usleep(20_000) }
        guard case .taken(let holder) = RunningMark.take(in: url) else { return XCTFail("the other one has it") }
        XCTAssertEqual(holder, other.processIdentifier)
        kill(other.processIdentifier, SIGKILL); other.waitUntilExit()
        guard case .ours(_, true) = RunningMark.take(in: url) else { return XCTFail("the lock was not let go") }
    }

    func testASpareCopyComesBackWithItsPlace() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "memory-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: url) }
        let memory = try WriterMemory(url), one = WriterMemory.Spare(number: UUID(), path: "/a.md", savedDigest: Data([1])), two = WriterMemory.Spare(number: UUID(), path: nil, savedDigest: nil)
        XCTAssertTrue(memory.spares().isEmpty)
        try memory.forgetSpare(one.number)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appending(path: "Spare").path))
        try memory.keep(one, words: Data("Old".utf8)); try memory.keep(one, words: Data("New".utf8)); try memory.keep(two, words: Data("Other".utf8))
        try Data("damaged".utf8).write(to: url.appending(path: "Spare/\(two.number.uuidString).json"))
        let found = try WriterMemory(url).spares()
        XCTAssertEqual(found.first { $0.spare.number == one.number }?.words, Data("New".utf8))
        XCTAssertEqual(found.first { $0.spare.number == one.number }?.spare, one)
        XCTAssertEqual(found.first { $0.spare.number == two.number }?.words, Data("Other".utf8), "words count more than where they came from")
        try memory.forgetSpare(one.number)
        XCTAssertEqual(memory.spares().map(\.spare.number), [two.number])
    }
}

final class TextNumberTests: XCTestCase {
    private let here = URL(filePath: "/texts/a.md"), there = URL(filePath: "/texts/b.md")
    private let number = UUID()

    func testTheNumberFollowsTheText() {
        XCTAssertEqual(TextNumber.settle(found: number, place: there, knownPlace: nil, atPlace: nil, text: "x"), number, "moved")
        XCTAssertEqual(TextNumber.settle(found: number, place: here, knownPlace: here, atPlace: nil, text: "x"), number)
        XCTAssertNotEqual(TextNumber.settle(found: number, place: there, knownPlace: here, atPlace: nil, text: "x"), number, "a duplicate")
    }

    func testWithoutANumberTheWordsDecide() {
        let last = "One thing. Another thing. A third. A fourth."
        XCTAssertEqual(TextNumber.settle(found: nil, place: here, knownPlace: nil, atPlace: (number, last), text: "One thing. Another thing. New."), number)
        XCTAssertNotEqual(TextNumber.settle(found: nil, place: here, knownPlace: nil, atPlace: (number, last), text: "One thing. Quite another text."), number)
        XCTAssertNotEqual(TextNumber.settle(found: nil, place: here, knownPlace: nil, atPlace: (number, nil), text: "One thing."), number)
        XCTAssertNotEqual(TextNumber.settle(found: nil, place: here, knownPlace: nil, atPlace: nil, text: "One thing."), number)
    }

    #if canImport(Darwin)
    func testTheNumberLiesOnTheFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "number-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md"), moved = folder.appending(path: "b.md"), copy = folder.appending(path: "c.md")
        try Data("text".utf8).write(to: file)
        XCTAssertNil(TextNumber.read(at: file))
        XCTAssertTrue(TextNumber.write(number, at: file))
        try FileManager.default.moveItem(at: file, to: moved)
        XCTAssertEqual(TextNumber.read(at: moved), number)
        try FileManager.default.copyItem(at: moved, to: copy)
        XCTAssertEqual(TextNumber.read(at: copy), number)
        XCTAssertEqual(try Data(contentsOf: moved), Data("text".utf8))
    }
    #endif
}

final class VersionMomentsTests: XCTestCase {
    func testMoments() {
        var moments = VersionMoments()
        XCTAssertNil(moments.restDue)
        XCTAssertEqual(moments.changes(at: 10, size: 1), .begin)
        XCTAssertNil(moments.changes(at: 11, size: 200))
        XCTAssertEqual(moments.changes(at: 12, size: 201), .big)
        XCTAssertEqual(moments.restDue, 132)
        moments.rested()
        XCTAssertNil(moments.restDue)
        XCTAssertNil(moments.changes(at: 1_811, size: 1))
        XCTAssertEqual(moments.changes(at: 3_611, size: 900), .begin, "half an hour later")
        XCTAssertTrue(moments.leavesSentence(at: 1)); XCTAssertFalse(moments.leavesSentence(at: 20)); XCTAssertTrue(moments.leavesSentence(at: 21))
    }
}
