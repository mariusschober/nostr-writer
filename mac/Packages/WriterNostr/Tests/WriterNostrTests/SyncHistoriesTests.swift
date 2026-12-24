import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

/// Xcode has a type of this name too.
typealias LibraryItem = WriterNostr.LibraryItem

/// Deterministic, so a failing history can be replayed: `FIRST=812 HISTORIES=1`.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}

/// Keeps the newest event per address, as relays do. Number 0 is the head.
private final class Mailbox {
    /// The sealed event, as a relay has it, and what opens out of it.
    struct Event { let time: Int, head: Shelf.Head?, piece: String? }
    static let key = try! LibraryKey(bytes: Array(repeating: 7, count: 32)), text = "00000000-0000-0000-0000-000000000001"
    static func event(_ item: LibraryItem, at time: Int, isSealed: Bool) -> (Event, Int) {
        let bytes: LibraryItem
        if isSealed { bytes = try! LibraryItem(NostrEvent(verifying: item.event(key, at: Int64(time)).json), key) } else { bytes = item }
        switch bytes {
        case .head(_, _, let head, _): return (Event(time: time, head: head, piece: nil), 0)
        case .piece(_, _, let number, let words): return (Event(time: time, head: nil, piece: words), number)
        default: fatalError()
        }
    }
    var events: [String: [Int: Event]] = [:]
    var isDown = false
    func store(_ event: Event, from device: String, at number: Int) -> Bool {
        if let old = events[device]?[number], old.time >= event.time { return false }
        events[device, default: [:]][number] = event; return true
    }
    func version(of device: String) -> SyncedVersion? { events[device]?[0]?.head.flatMap { Shelf.read($0) { self.events[device]?[$0]?.piece } } }
    var versions: [SyncedVersion] { events.keys.sorted().compactMap(version) }
}

/// Earlier versions, as many as this Mac keeps.
actor Ancestors: SyncAncestors {
    private var all: [SyncedVersion] = []
    private let keeps: Int
    init(_ keeps: Int, _ all: [SyncedVersion] = []) { self.keeps = keeps; self.all = all }
    func keep(_ version: SyncedVersion) { if all.last != version { all.append(version) }; if all.count > keeps { all.removeFirst(all.count - keeps) } }
    func base(of one: SyncClock, _ other: SyncClock) -> SyncedVersion? { all.filter { one.includes($0.clock) && other.includes($0.clock) }.max { $0.clock.total < $1.clock.total } }
    func copy() -> Ancestors { Ancestors(keeps, all) }
}

private struct Mac {
    var text: SyncedText, shelves: [Shelf], clock: Int, earlier: Ancestors, times: [String: Int] = [:], isOnline = true
    func copy() async -> Mac { var one = self; one.earlier = await earlier.copy(); return one }
    /// Each drawer on a relay only ever gets later events, also when the clock was set back.
    mutating func time(_ relay: Int, _ number: Int) -> Int { let key = "\(relay).\(number)", next = max(clock, (times[key] ?? .min / 2) + 1); times[key] = next; return next }
}


final class SyncHistoriesTests: XCTestCase {
    struct Outcome { var merges = 0, choices = 0, events = 0, sentences = 0, twice = 0, returned = 0, looks = 0 }

    /// Several Macs write one text over unreliable relays: offline for a while,
    /// events lost, answers lost, killed between two events, clocks that are wrong
    /// or set back, relays that lose everything, files changed by other apps, Macs
    /// put back to a backup, and in some histories hardly any earlier versions.
    private static func run(seed: UInt64, isSealed: Bool) async -> Outcome {
        var random = Seeded(state: seed), outcome = Outcome()
        func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &random) == 0 }
        let hasMemory = seed % 4 != 0, size = Shelf.Size(least: 60, most: 200)
        let relays = (0..<1 + Int(seed % 3)).map { _ in Mailbox() }
        var macs = (0..<2 + Int(seed / 3 % 3)).map { _ in Mac(text: SyncedText(SyncedVersion(name: "Text.md", text: "")), shelves: relays.map { _ in Shelf(size: size) }, clock: Int.random(in: 1_000_000...2_000_000, using: &random), earlier: Ancestors(hasMemory ? 300 : 2)) }
        // Kept outside the state that a backup holds.
        var writers = macs.indices.map { SyncWriter(name: "mac\($0)", machine: "machine \($0)") }, backups: [Int: Mac] = [:]
        /// The newest version each relay is known to have held for each device.
        var held: [String: SyncClock] = [:]
        var written: Set<String> = [], removed: Set<String> = [], number = 0, names = 0

        func parts(_ text: String) -> [String] { TextMerge.sentenceBytes(text).map { String(decoding: $0, as: UTF8.self) } }
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        func words(_ text: String) -> Set<String> { Set(parts(text).map(trim)) }
        func changed(_ text: String, by name: String) -> String {
            var now = parts(text)
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                let visible = now.indices.filter { now[$0] != "\n" }
                switch Int.random(in: 0..<10, using: &random) {
                case 0..<6:
                    number += 1; written.insert("S\(number) from \(name).")
                    let at = Bool.random(using: &random) ? now.count : Int.random(in: 0...now.count, using: &random)
                    if at > 0, !now[at - 1].hasSuffix(" "), now[at - 1] != "\n" { now[at - 1] += " " }
                    now.insert("S\(number) from \(name). ", at: at)
                    if chance(4) { now.insert(contentsOf: ["\n", "\n"], at: at) }
                case 6..<8:
                    guard let i = visible.randomElement(using: &random) else { continue }
                    removed.insert(trim(now[i])); now.remove(at: i)
                default:
                    guard let i = visible.randomElement(using: &random) else { continue }
                    number += 1; written.insert("S\(number) again by \(name)."); removed.insert(trim(now[i])); now[i] = "S\(number) again by \(name). "
                }
            }
            return now.joined()
        }
        /// At every single moment the relay holds a whole version of what it once had.
        func check(_ m: Int, _ r: Int) {
            let name = writers[m].name
            guard let least = held["\(name).\(r)"] else { return }
            guard let there = relays[r].version(of: name) else { return XCTFail("seed \(seed): \(name)'s version is in pieces on relay \(r)") }
            XCTAssertTrue(there.clock.includes(least), "seed \(seed): relay \(r) went back")
        }
        /// Reads all relays and takes in what they show, in one go.
        func look(_ m: Int, _ reached: [Int], reliable: Bool) async {
            var found: [SyncedVersion] = []
            for r in reached {
                let own = relays[r].events[writers[m].name] ?? [:]
                macs[m].shelves[r] = Shelf(size: size, stored: own.compactMapValues(\.piece).mapValues(Shelf.digest), used: own[0]?.head?.numbers ?? [])
                for (number, event) in own { macs[m].times["\(r).\(number)"] = max(event.time, macs[m].times["\(r).\(number)"] ?? event.time) }
                found += relays[r].versions.filter { _ in reliable || !chance(8) }
            }
            let open = macs[m].text.version.places.count
            if await macs[m].text.take(found, &writers[m], macs[m].earlier) == .merged { outcome.merges += 1; outcome.choices += max(0, macs[m].text.version.places.count - open) }
        }
        /// Returns early where the app is killed or the network fails.
        func send(_ m: Int, _ r: Int, reliable: Bool) async {
            let version = await macs[m].text.current(&writers[m], macs[m].earlier), name = writers[m].name, relay = relays[r]
            // A version that already lies there, from whichever device, isn't sent again.
            if version.clock.isEmpty || relay.versions.contains(version) { return }
            let out = macs[m].shelves[r].delivery(of: version)
            func arrives() -> Bool { reliable || !chance(12) }
            for (piece, text) in out.pieces {
                macs[m].shelves[r].willSend(piece); macs[m].clock += 1; outcome.events += 1
                let event = Mailbox.event(.piece(text: Mailbox.text, mac: name, number: piece.number, words: text), at: macs[m].time(r, piece.number), isSealed: isSealed).0
                guard arrives(), relay.store(event, from: name, at: piece.number), arrives() else { return check(m, r) }
                macs[m].shelves[r].confirm(piece); check(m, r)
            }
            macs[m].shelves[r].willSend(out.head); macs[m].clock += 1; outcome.events += 1
            let event = Mailbox.event(.head(text: Mailbox.text, mac: name, out.head, saved: 0), at: macs[m].time(r, 0), isSealed: isSealed).0
            guard arrives(), relay.store(event, from: name, at: 0) else { return check(m, r) }
            held["\(name).\(r)"] = version.clock; check(m, r)
            if arrives() { macs[m].shelves[r].confirm(out.head) }
        }
        /// Everything is read before anything is sent.
        func exchange(_ m: Int, reliable: Bool = false) async {
            let reached = relays.indices.filter { reliable || (macs[m].isOnline && !relays[$0].isDown) }
            await look(m, reached, reliable: reliable)
            for r in reached { await send(m, r, reliable: reliable) }
        }

        /// What only existed where a disk or a relay is wiped is gone, as with any backup.
        func destroying(_ event: () -> Void) {
            func everywhere() -> Set<String> { (macs.map(\.text.version.text) + relays.flatMap(\.versions).map(\.text)).reduce(into: []) { $0.formUnion(words($1)) } }
            let before = everywhere(); event(); removed.formUnion(before.subtracting(everywhere()))
        }

        for _ in 0..<60 {
            let m = Int.random(in: macs.indices, using: &random)
            if chance(12) { macs[m].isOnline.toggle() }
            if chance(40) { relays.randomElement(using: &random)!.isDown.toggle() }
            if chance(20) { macs[m].clock -= Int.random(in: 0...50, using: &random) }
            if chance(80) {                                                                          // a relay loses everything
                let r = Int.random(in: relays.indices, using: &random)
                destroying { relays[r].events = [:]; held = held.filter { !$0.key.hasSuffix(".\(r)") } }
            }
            if chance(25) { backups[m] = await macs[m].copy() }
            /// The app starts on a state that may be older than the last number it gave, or on another machine.
            func start(_ m: Int, on machine: String) {
                let known = macs[m].text.version.clock.counts[writers[m].name] ?? 0
                if !writers[m].isStillValid(on: machine, known: known) { names += 1; writers[m] = SyncWriter(name: "\(machine) as \(names)", machine: machine); macs[m].shelves = relays.map { _ in Shelf(size: size) } }
            }
            if chance(80), macs.count < 6 {                                                          // copied to a new Mac, both go on
                macs.append(await macs[m].copy()); writers.append(writers[m]); start(macs.count - 1, on: "machine \(macs.count - 1)")
            }
            if chance(40), let backup = backups[m] { let again = await backup.copy(); destroying { macs[m] = again }; start(m, on: "machine \(m)") }
            let name = writers[m].name, now = macs[m].text.version.text
            if chance(15) { let disk = changed(now, by: "another app"), mine = changed(now, by: name), merged = TextMerge.merge(base: now, mine, disk); macs[m].text.edit { $0.text = mine }; macs[m].text.edit { $0.text = merged.text; $0.places += merged.places } }
            else { let next = changed(now, by: name); macs[m].text.edit { $0.text = next } }
            // What stands beside the text goes along.
            if chance(6) { let one = names * 1_000 + number; macs[m].text.edit { $0.side.aside.insert(.init(id: "\(name) \(one)", text: "Aside", when: Double(one), how: "cut", after: nil), at: 0) } }
            if chance(9), let one = macs[m].text.version.side.aside.first { macs[m].text.edit { $0.side.aside.removeFirst(); $0.side.asideGone[one.id] = 1 } }
            if chance(9) { macs[m].text.edit { $0.side.next = .init(at: Double(number), .init(words: name, place: 0)) } }
            if Bool.random(using: &random) { await exchange(m) }
        }
        // Everyone is back online: one after the other, or all at the same moment, where two Macs merge the same versions without knowing of each other.
        func everyone() async {
            if seed % 2 == 0 { for m in macs.indices { await exchange(m, reliable: true) }; return }
            for m in macs.indices { await look(m, Array(relays.indices), reliable: true) }
            for m in macs.indices { for r in relays.indices { await send(m, r, reliable: true) } }
        }
        while outcome.looks < 6 { outcome.looks += 1; await everyone(); if Set(macs.map(\.text.version)).count == 1 { break } }
        XCTAssertEqual(Set(macs.map(\.text.version)).count, 1, "seed \(seed): the devices disagree")
        await everyone(); await everyone()
        let before = outcome.events
        await everyone(); await everyone()
        XCTAssertEqual(outcome.events, before, "seed \(seed): the devices keep talking")
        // A new Mac that has only the key gets everything from any one relay.
        for relay in relays { var fresh = SyncedText(SyncedVersion(name: "", text: "")), writer = SyncWriter(name: "new", machine: "new"); await fresh.take(relay.versions, &writer, Ancestors(2)); XCTAssertTrue(fresh.version == macs[0].text.version, "seed \(seed): a new Mac differs") }

        let end = parts(macs[0].text.version.text).map(trim).filter { !$0.isEmpty }, present = Set(end)
        for sentence in written.subtracting(removed) { XCTAssertTrue(present.contains(sentence), "seed \(seed): lost \(sentence)") }
        outcome.sentences = end.count; outcome.twice = end.count - present.count; outcome.returned = present.intersection(removed).count
        return outcome
    }

    /// `HISTORIES=20000 swift test -c release` runs more of them.
    func testNothingIsLostAndEveryoneAgrees() async {
        var all = Outcome(), most = 0
        let first = Int(ProcessInfo.processInfo.environment["FIRST"] ?? "") ?? 1, count = Int(ProcessInfo.processInfo.environment["HISTORIES"] ?? "") ?? 1000
        // One in ten goes through real events: signed, sealed, checked and opened.
        let share = Int(ProcessInfo.processInfo.environment["SEALED"] ?? "") ?? 10
        let outcomes = await withTaskGroup(of: [Outcome].self) { group in
            let lanes = max(1, ProcessInfo.processInfo.activeProcessorCount)
            for lane in 0..<lanes { group.addTask { var mine: [Outcome] = []; for seed in stride(from: first + lane, to: first + count, by: lanes) { mine.append(await Self.run(seed: UInt64(seed), isSealed: seed % share == 0)) }; return mine } }
            return await group.reduce(into: []) { $0 += $1 }
        }
        for o in outcomes {
            all.merges += o.merges; all.choices += o.choices; all.events += o.events; all.sentences += o.sentences; all.twice += o.twice; all.returned += o.returned; most = max(most, o.looks)
        }
        print("\(count) histories, \(count * 60) turns of writing, \(all.events) events, \(all.merges) merges, \(all.choices) places both wrote at; at the end \(all.sentences) sentences, \(all.twice) of them twice, \(all.returned) that someone had removed; agreement after at most \(most) looks each")
    }

    func testTrashingATextNeverBeatsWritingInIt() async {
        var onA = SyncWriter(name: "a", machine: "A"), onB = SyncWriter(name: "b", machine: "B")
        let ofA = Ancestors(300), ofB = Ancestors(300)
        var a = SyncedText(SyncedVersion(name: "Text.md", text: "")), b = SyncedText(SyncedVersion(name: "", text: ""))
        a.edit { $0.text = "One." }; await b.take([a.current(&onA, ofA)], &onB, ofB)
        a.edit { $0.isInTrash = true }; b.edit { $0.text += " Two." }
        let fromA = await a.current(&onA, ofA), fromB = await b.current(&onB, ofB); await a.take([fromB], &onA, ofA); await b.take([fromA], &onB, ofB)
        XCTAssertEqual(a.version, b.version); XCTAssertFalse(a.version.isInTrash); XCTAssertEqual(a.version.text, "One. Two.")
        a.edit { $0.isInTrash = true }; await b.take([a.current(&onA, ofA)], &onB, ofB); XCTAssertTrue(b.version.isInTrash)
        b.edit { $0.name = "Other.md"; $0.isInTrash = false }; await a.take([b.current(&onB, ofB)], &onA, ofA); XCTAssertEqual(a.version.name, "Other.md")
        // After thirty days the text is over, but whoever wrote meanwhile keeps it.
        a.edit { $0.isGone = true; $0.text = "" }; b.edit { $0.text += " Three." }
        let gone = await a.current(&onA, ofA), kept = await b.current(&onB, ofB); await a.take([kept], &onA, ofA); await b.take([gone], &onB, ofB)
        XCTAssertEqual(a.version, b.version); XCTAssertEqual(a.version.text, "One. Two. Three."); XCTAssertFalse(a.version.isGone)
    }

    func testARestoredOrCopiedMacTakesANewName() async {
        var writer = SyncWriter(name: "a", machine: "A"), a = SyncedText(SyncedVersion(name: "Text.md", text: ""))
        let earlier = Ancestors(300)
        a.edit { $0.text = "One." }; _ = await a.current(&writer, earlier)
        let backup = a
        a.edit { $0.text = "One. Written after the backup." }; let onRelay = await a.current(&writer, earlier)
        a = backup
        XCTAssertFalse(writer.isStillValid(on: "A", known: a.version.clock.counts["a"]!)); XCTAssertFalse(writer.isStillValid(on: "B", known: 2)); XCTAssertTrue(writer.isStillValid(on: "A", known: 2))
        writer = SyncWriter(name: "a again", machine: "A")
        a.edit { $0.text = "One. Written after the restore." }; await a.take([onRelay], &writer, earlier)
        XCTAssertEqual(a.version.text, "One. Written after the backup. Written after the restore.")
    }
}
