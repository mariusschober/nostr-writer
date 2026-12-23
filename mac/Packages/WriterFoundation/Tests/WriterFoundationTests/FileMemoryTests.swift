import XCTest
@testable import WriterFoundation

final class FileMemoryTests: XCTestCase {
    struct Result { var histories = 0, writes = 0, lost = 0, returned = 0, twice = 0, kept = 0, differ = 0, restless = 0 }

    private static func parts(_ text: String) -> [String] { TextMerge.sentences(text).map { String(decoding: $0.bytes, as: UTF8.self) } }
    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func words(_ text: String) -> [String] { parts(text).map(trim).filter { !$0.isEmpty } }

    func testWhatAnotherProgramNeverSawItHasNotRemoved() {
        var memory = FileMemory(opened: "One. Two.")
        memory.saved("One. Two. Three. Four.")
        // It read the file when it was opened, removed "Two." and wrote "Five.".
        XCTAssertEqual(memory.takeIn("One. Five.", page: "One. Two. Three. Four. Six.").text, "One. Five. Three. Four. Six.")
        XCTAssertEqual(memory.takeIn("One. Five.", page: "One. Five. Three.\n\nFour. Six.\n\nSeven.").text, "One. Five. Three.\n\nFour. Six.\n\nSeven.")
    }

    func testWhatItSawItMayRemove() {
        var memory = FileMemory(opened: "One. Two.")
        memory.saved("One. Two. Three."); memory.saved("One. Two. Three. This is the fourth sentence.")
        XCTAssertEqual(memory.takeIn("One. Two. This is the fourth sentence.", page: "One. Two. Three. This is the fourth sentence. Five.").text, "One. Two. This is the fourth sentence. Five.")
    }

    func testACutStaysACutUntilItIsBroughtBackThreeTimes() {
        var memory = FileMemory(opened: "One. Two. Three.")
        memory.saved("One. Three.")
        for _ in 0..<3 { XCTAssertEqual(memory.takeIn("One. Two. Three.", page: "One. Three.").text, "One. Three.") }
        XCTAssertEqual(memory.takeIn("One. Two. Three.", page: "One. Three.").text, "One. Two. Three.")
    }

    func testTheSecondYesIsNotTheFirst() {
        var memory = FileMemory(opened: "Did he? Yes. Really?")
        memory.saved("Did he? Yes. Really? Yes.")
        XCTAssertEqual(memory.takeIn("Did he? Yes. Really? Who knows.", page: "Did he? Yes. Really? Yes.").text.components(separatedBy: "Yes.").count - 1, 2)
    }

    /// One page and one other program that saves whatever it holds, however old.
    private func editor(seed: UInt64, remembers: Bool, into all: inout Result) {
        var random = Seeded(state: seed), number = 0, written: Set<String> = [], removed: Set<String> = []
        func change(_ text: String, by name: String) -> String { Self.change(text, by: name, &random, &number, &written, &removed) }
        var page = change("", by: "page"), saved = page, memory = FileMemory(opened: page), held: String?
        for _ in 0..<40 {
            switch Int.random(in: 0..<10, using: &random) {
            case 0: held = held ?? saved
            case 1, 2:
                guard let text = held else { continue }
                let theirs = change(text, by: "editor"); held = Bool.random(using: &random) ? theirs : nil; all.writes += 1
                page = remembers ? memory.takeIn(theirs, page: page).text : TextMerge.merge(base: saved, page, theirs).text
                saved = page; memory.saved(page)
            default: page = change(page, by: "page"); if Bool.random(using: &random) { saved = page; memory.saved(page) }
            }
        }
        count(page, written, removed, into: &all)
    }

    /// Two or three Macs whose folder a cloud drive keeps in step. If two of them
    /// wrote, the drive takes one version and the other goes aside.
    private func drive(seed: UInt64, remembers: Bool, into all: inout Result) {
        var random = Seeded(state: seed), number = 0, written: Set<String> = [], removed: Set<String> = []
        func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &random) == 0 }
        struct Mac { var page: String, saved: String, memory: FileMemory, seen = 1, isDirty = false }
        var cloud = Self.change("", by: "start", &random, &number, &written, &removed), version = 1
        var macs = (0..<2 + Int(seed % 2)).map { _ in Mac(page: cloud, saved: cloud, memory: FileMemory(opened: cloud)) }
        func save(_ m: Int) { if macs[m].saved != macs[m].page { macs[m].saved = macs[m].page; macs[m].memory.saved(macs[m].page); macs[m].isDirty = true } }
        func carry(_ m: Int) {
            if macs[m].seen < version {
                macs[m].seen = version; macs[m].isDirty = false; all.writes += 1
                let page = remembers ? macs[m].memory.takeIn(cloud, page: macs[m].page).text : TextMerge.merge(base: macs[m].saved, macs[m].page, cloud).text
                macs[m].page = page; macs[m].saved = page; macs[m].memory.saved(page); macs[m].isDirty = page != cloud
            } else if macs[m].isDirty { cloud = macs[m].saved; version += 1; macs[m].seen = version; macs[m].isDirty = false }
        }
        for _ in 0..<50 {
            let m = Int.random(in: macs.indices, using: &random)
            macs[m].page = Self.change(macs[m].page, by: "mac\(m)", &random, &number, &written, &removed); save(m)
            for m in macs.indices where chance(4) { carry(m) }
        }
        for _ in 0..<16 { for m in macs.indices { carry(m) } }
        let before = version; for _ in 0..<4 { for m in macs.indices { carry(m) } }
        if version != before { all.restless += 1 }
        if Set(macs.map(\.page)).count > 1 { all.differ += 1 }
        count(macs[0].page, written, removed, into: &all)
    }

    private static func change(_ text: String, by name: String, _ random: inout Seeded, _ number: inout Int, _ written: inout Set<String>, _ removed: inout Set<String>) -> String {
        var now = parts(text)
        for _ in 0..<Int.random(in: 1...3, using: &random) {
            let visible = now.indices.filter { now[$0] != "\n" }
            if Int.random(in: 0..<10, using: &random) < 7 || visible.isEmpty {
                number += 1; written.insert("Sentence \(number) by \(name).")
                let at = Bool.random(using: &random) ? now.count : Int.random(in: 0...now.count, using: &random)
                if at > 0, !now[at - 1].hasSuffix(" "), now[at - 1] != "\n" { now[at - 1] += " " }
                now.insert("Sentence \(number) by \(name). ", at: at)
                if Int.random(in: 0..<4, using: &random) == 0 { now.insert(contentsOf: ["\n", "\n"], at: at) }
            } else if let i = visible.randomElement(using: &random) { removed.insert(trim(now[i])); now.remove(at: i) }
        }
        return now.joined()
    }

    private func count(_ text: String, _ written: Set<String>, _ removed: Set<String>, into all: inout Result) {
        let end = Self.words(text), present = Set(end)
        all.histories += 1; all.lost += written.subtracting(removed).subtracting(present).count; all.kept += present.count
        all.returned += present.intersection(removed).count; all.twice += end.count - present.count
    }

    /// `HISTORIES=20000 swift test -c release` runs more of them.
    func testOthersNeverTakeAwayWhatTheyHaveNotSeen() {
        #if DEBUG
        let usual: UInt64 = 150
        #else
        let usual: UInt64 = 1_000
        #endif
        let histories = UInt64(ProcessInfo.processInfo.environment["HISTORIES"] ?? "") ?? usual
        for remembers in [false, true] {
            var one = Result(), two = Result()
            for seed in 1...histories { editor(seed: seed, remembers: remembers, into: &one); drive(seed: seed, remembers: remembers, into: &two) }
            for (name, r) in [("another program", one), ("a cloud drive", two)] {
                print("\(name), \(remembers ? "with FileMemory" : "base = last saved text"): \(r.histories) histories, \(r.writes) writes from outside; \(r.lost) sentences gone that nobody removed, \(r.returned) removed ones back, \(r.twice) twice, \(r.kept) at the end; Macs differ in \(r.differ), never quiet in \(r.restless)")
                if remembers { XCTAssertEqual(r.lost, 0); XCTAssertEqual(r.twice, 0); XCTAssertEqual(r.differ, 0); XCTAssertEqual(r.restless, 0) }
            }
        }
    }
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
