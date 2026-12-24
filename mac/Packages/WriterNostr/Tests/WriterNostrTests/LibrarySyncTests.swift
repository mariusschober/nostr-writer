import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class LibrarySyncTests: XCTestCase {
    private let key = LibraryKey.make()
    private var folders: [URL] = []
    override func tearDown() { for one in folders { try? FileManager.default.removeItem(at: one) }; folders = [] }

    private func folder() throws -> DurableFolder {
        let url = FileManager.default.temporaryDirectory.appending(path: "Sync " + UUID().uuidString)
        folders.append(url)
        return try DurableFolder(url)
    }

    private struct TestMac { let library: TestLibrary, sync: LibrarySync, folder: DurableFolder }

    private func mac(_ relays: HomeRelays, _ library: TestLibrary = TestLibrary(), key: LibraryKey? = nil, in folder: DurableFolder? = nil, machine: String = UUID().uuidString, login: SyncRelay.Login = .none,
                     change: (inout LibrarySync.Timing) -> Void = { _ in }, now: @escaping @Sendable () -> Date = { Date() }, name: NameLogin? = nil) async throws -> TestMac {
        var timing = LibrarySync.Timing(), session = RelayTiming.fast
        session.idle = .seconds(5); session.query = .milliseconds(1_500); session.acknowledgement = .milliseconds(1_500)
        timing.pause = .milliseconds(20); timing.latest = .milliseconds(200); timing.others = .milliseconds(300); timing.readBack = .milliseconds(30)
        timing.retries = [.milliseconds(60), .milliseconds(120)]; timing.burst = 5_000
        change(&timing)
        let folder = try folder ?? self.folder(), key = key ?? self.key
        let sync = try LibrarySync(key: key, folder: folder, library: library, connections: LibraryConnections(key: key, transport: relays, timing: session, name: name), asking: relays, machine: machine, timing: timing, now: now)
        await sync.use(relays.relays.map { SyncRelay(address: $0.address, login: login) })
        return TestMac(library: library, sync: sync, folder: folder)
    }

    private func wait(_ what: String, _ isTrue: () async -> Bool, line: UInt = #line) async throws {
        for _ in 0..<400 { if await isTrue() { return }; try await Task.sleep(for: .milliseconds(20)) }
        XCTFail("Waited for \(what)", line: line)
    }

    func testASecondMacAndAnEmptyOneHaveEverything() async throws {
        let relays = HomeRelays("one", "two"), a = try await mac(relays), long = (0..<9_000).map { "Sentence \($0) of a long text. " }.joined()
        await a.library.write(id(1), "A short one.", name: "Essays/Short.md"); await a.library.write(id(2), long, name: "Long.md")
        await a.sync.exchange()
        let b = try await mac(relays)
        await b.sync.exchange()
        let there = await b.library.texts, here = await a.library.texts
        XCTAssertEqual(there, here)
        // Quiet: nobody answers anybody.
        let before = await relays["one"].published
        await a.sync.exchange(); await b.sync.exchange(); await a.sync.exchange()
        let after = await relays["one"].published
        XCTAssertLessThanOrEqual(after - before, 1, "Only the card of the second Mac")
        // Kept counts what was read back.
        var status = await b.sync.current
        XCTAssertEqual(status.relays.map(\.missing), [0, 0])
        await b.sync.readBack()
        status = await b.sync.current
        XCTAssertEqual(status.relays.map(\.kept), [2, 2]); XCTAssertEqual(status.twice, 2); XCTAssertEqual(status.macs.first?.called, "Test’s MacBook")
        // One changed sentence is a small message.
        await relays["one"].set { $0.forget { _ in false } }
        let sent = await relays["one"].traffic.count
        await a.library.write(id(2), long.replacingOccurrences(of: "Sentence 4000 of", with: "Sentence 4000 in"))
        await a.sync.textChanged(id(2)); await a.sync.exchange()
        let bytes = await relays["one"].traffic.dropFirst(sent).filter { $0.hasPrefix("[\"EVENT\"") }.reduce(0) { $0 + $1.utf8.count }
        XCTAssertLessThan(bytes, 60_000); XCTAssertGreaterThan(bytes, 1_000)
    }

    func testBothWriteWhileApart() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays), b = try await mac(relays)
        await a.library.write(id(1), "One. Two. Three."); await a.sync.exchange(); await b.sync.exchange()
        await a.library.write(id(1), "One. Two from A. Three."); await b.library.write(id(1), "One. Two. Three. Four from B.")
        await a.sync.textChanged(id(1)); await b.sync.textChanged(id(1))
        await a.sync.exchange(); await b.sync.exchange(); await a.sync.exchange(); await b.sync.exchange()
        let one = await a.library.texts, two = await b.library.texts
        XCTAssertEqual(one, two); XCTAssertEqual(one[id(1)]?.text, "One. Two from A. Three. Four from B.")
        // The same sentence on both: both stay, and the place is known on both.
        await a.library.write(id(1), "One. Two from A again. Three. Four from B."); await b.library.write(id(1), "One. Two from B again. Three. Four from B.")
        await a.sync.textChanged(id(1)); await b.sync.textChanged(id(1))
        for one in [a, b, a, b] { await one.sync.exchange() }
        let text = await a.library.texts[id(1)]!.text, other = await b.library.texts[id(1)]!.text, places = await a.sync.places(of: id(1))
        XCTAssertEqual(text, other); XCTAssertTrue(text.contains("A again") && text.contains("B again")); XCTAssertEqual(places.count, 1)
    }

    func testNothingComesInWhileTheAuthorWrites() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays), b = try await mac(relays)
        await a.library.write(id(1), "One."); await a.sync.exchange(); await b.sync.exchange()
        await a.library.write(id(1), "One. More."); await a.sync.textChanged(id(1)); await a.sync.exchange()
        await b.library.set { $0.isWriting = true }
        await b.sync.exchange()
        var text = await b.library.texts[id(1)]?.text
        XCTAssertEqual(text, "One.")
        await b.library.set { $0.isWriting = false }
        await b.sync.stepForward(); await b.sync.rested()
        try await wait("the words") { await b.library.texts[id(1)]?.text == "One. More." }
        text = await b.library.texts[id(1)]?.text
        XCTAssertEqual(text, "One. More.")
        await b.sync.stop()
    }

    func testAnOpenConnectionHearsTheOtherMacAtOnce() async throws {
        let relays = HomeRelays("one", "two"), a = try await mac(relays), b = try await mac(relays)
        await a.sync.stepForward(); await b.sync.stepForward()
        await a.library.write(id(1), "One."); await a.sync.textChanged(id(1))
        try await wait("the text") { await b.library.texts[id(1)]?.text == "One." }
        await b.library.write(id(1), "One. Two."); await b.sync.textChanged(id(1))
        try await wait("the answer") { await a.library.texts[id(1)]?.text == "One. Two." }
        // The connection breaks and comes back by itself.
        await relays["one"].hangUp(); await relays["two"].hangUp()
        await a.library.write(id(1), "One. Two. Three."); await a.sync.textChanged(id(1))
        try await wait("the way back") { await b.library.texts[id(1)]?.text == "One. Two. Three." }
        // At rest nobody says anything.
        try await Task.sleep(for: .milliseconds(500))
        let before = await relays["one"].published + relays["two"].published
        try await Task.sleep(for: .seconds(1))
        let after = await relays["one"].published + relays["two"].published
        XCTAssertEqual(before, after)
        await a.sync.stop(); await b.sync.stop()
    }

    func testAMissingFileIsNotADeletedText() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays), b = try await mac(relays)
        for number in 1...4 { await a.library.write(id(number), "Text \(number).", name: "\(number).md") }
        await a.sync.exchange(); await b.sync.exchange()
        await a.library.set { $0.isPulledOut = true }
        await a.sync.exchange()
        var status = await a.sync.current
        XCTAssertEqual(status.lost.count, 4)
        await b.sync.exchange()
        var there = await b.library.texts
        XCTAssertEqual(there.count, 4); XCTAssertTrue(there.values.allSatisfy { !$0.isInTrash })
        await a.library.set { $0.isPulledOut = false }
        await a.sync.exchange()
        status = await a.sync.current
        XCTAssertEqual(status.lost, [])
        // A single file is gone; nothing is sent until the author says so.
        await a.library.set { $0.texts[id(1)] = nil; $0.texts[id(2)] = nil }
        await a.sync.exchange(); await b.sync.exchange()
        there = await b.library.texts
        XCTAssertEqual(there.values.filter(\.isInTrash).count, 0)
        await a.sync.bringBack(id(1))
        let back = await a.library.texts[id(1)]?.text
        XCTAssertEqual(back, "Text 1.")
        await a.sync.throwAway(id(2)); await a.sync.exchange(); await b.sync.exchange()
        there = await b.library.texts
        XCTAssertEqual(there[id(2)]?.isInTrash, true); XCTAssertEqual(there[id(2)]?.text, "Text 2.")
    }

    func testThirtyDaysInTheTrashAndThenOver() async throws {
        let relays = HomeRelays("one"), time = Ticking(), long = (0..<3_000).map { "Sentence \($0) of a text. " }.joined()
        let a = try await mac(relays, now: { time.now }), b = try await mac(relays, now: { time.now })
        await a.library.write(id(1), long); await a.sync.exchange(); await b.sync.exchange()
        await a.library.set { $0.texts[id(1)]!.isInTrash = true }; await a.sync.textChanged(id(1)); await a.sync.exchange(); await b.sync.exchange()
        var there = await b.library.texts[id(1)]
        XCTAssertEqual(there?.isInTrash, true)
        time.pass(31 * 86_400)
        await a.library.set { $0.texts[id(1)] = nil }
        await a.sync.exchange()
        let left = await relays["one"].stored.values.compactMap { try? LibraryItem($0, key) }
        XCTAssertFalse(left.contains { if case .piece(_, let mac, _, _) = $0 { mac == "" } else { false } })
        XCTAssertTrue(left.contains { if case .head(_, _, let head, _) = $0 { head.version.isGone } else { false } })
        // An old Mac that wrote nothing doesn't bring it back; a new one doesn't get it.
        await b.sync.exchange(); await a.sync.exchange()
        let c = try await mac(relays, now: { time.now }); await c.sync.exchange()
        there = await c.library.texts[id(1)]
        XCTAssertNil(there)
    }

    func testRelaysThatForgetRefuseLieOrBreakOff() async throws {
        let relays = HomeRelays("one", "two"), a = try await mac(relays), long = (0..<9_000).map { "Sentence \($0) of a long text. " }.joined()
        // The connection is cut between two pieces: what was there stays whole.
        await a.library.write(id(1), long); await a.sync.exchange()
        await relays["one"].set { $0.cutsAfter = 2 }
        await a.library.write(id(1), "New beginning. " + long.replacingOccurrences(of: "long text", with: "longer text")); await a.sync.textChanged(id(1)); await a.sync.exchange()
        let b = try await mac(HomeRelays(copying: relays, only: "one")); await b.sync.exchange()
        let old = await b.library.texts[id(1)]?.text
        XCTAssertEqual(old, long)
        try await Task.sleep(for: .milliseconds(200))
        await a.sync.exchange(); await b.sync.exchange()
        let new = await b.library.texts[id(1)]?.text, mine = await a.library.texts[id(1)]?.text
        XCTAssertEqual(new, mine)
        // It lost everything. Reading back finds out, and it gets it again.
        await relays["one"].set { $0.forget { _ in true } }
        await a.sync.readBack(all: true)
        try await wait("everything again") { await relays["one"].stored.count > 5 }
        // It says yes and keeps nothing: that is no copy.
        await relays["two"].set { $0.forget { _ in true }; $0.mood = .takesButKeepsNothing }
        await a.sync.checkEverything()
        try await wait("one copy") { await a.sync.readBack(); return await a.sync.current.relays.map(\.kept) == [1, 0] }
        // It isn't sent the same again and again.
        try await wait("a word about it") {
            await a.sync.exchange(); await a.sync.readBack()
            if case .failing(let why) = await a.sync.current.relays[1].state { return why.hasPrefix("It takes texts") }
            return false
        }
        let status = await a.sync.current
        XCTAssertEqual(status.relays[0].kept, 1)
        await a.sync.stop()
    }

    func testSmallRelaysGetSmallPiecesAndSlowOnesHoldNobodyUp() async throws {
        let relays = HomeRelays("one", "two"), a = try await mac(relays), long = (0..<4_000).map { "Sentence \($0) of a long text. " }.joined()
        await relays["one"].set { $0.contentLimit = 24_000 }
        await relays["two"].set { $0.mood = .silent }
        await a.library.write(id(1), long)
        let began = ContinuousClock.now
        await a.sync.exchange()
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(4))
        let b = try await mac(HomeRelays(copying: relays, only: "one")); await b.sync.exchange()
        let text = await b.library.texts[id(1)]?.text
        XCTAssertEqual(text, long)
    }

    func testOutOfTheTrashAndIntoAFolderThatOnlySends() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays), b = try await mac(relays)
        await a.library.write(id(1), "One.", name: "One.md"); await a.library.write(id(2), "Two.", name: "Two.md"); await a.sync.exchange(); await b.sync.exchange()
        // Thrown away with a last word that was never sent.
        await a.library.set { $0.texts[Self.number(1)] = nil }
        await a.sync.throwAway(id(1), words: "One. And more."); await a.sync.exchange(); await b.sync.exchange()
        let gone = await b.library.texts[id(1)]
        XCTAssertEqual(gone?.isInTrash, true); XCTAssertEqual(gone?.text, "One. And more.")
        let trash = await b.sync.current.trash
        XCTAssertEqual(trash, [id(1): "One.md"])
        await b.sync.bringBack(id(1)); await a.sync.exchange()
        let here = await a.library.texts[id(1)]
        XCTAssertEqual(here?.isInTrash, false); XCTAssertEqual(here?.text, "One. And more.")
        // A cloud drive takes nothing in, unless the author asks.
        let c = try await mac(relays)
        await c.library.set { $0.isOneWay = true }
        await c.library.write(id(2), "Two, as the drive has it.", name: "Two.md"); await c.sync.exchange()
        var names = await c.library.texts.keys.sorted()
        XCTAssertEqual(names, [id(2)])
        await c.sync.bringBackMissing()
        names = await c.library.texts.keys.sorted()
        let two = await c.library.texts[id(2)]?.text
        XCTAssertEqual(names, [id(1), id(2)]); XCTAssertEqual(two, "Two, as the drive has it.")
        for one in [a, b, c] { await one.sync.stop() }
    }
    private static func number(_ number: Int) -> String { String(format: "00000000-0000-0000-0000-%012d", number) }

    func testAWrongClockSendsNothing() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays)
        await relays["one"].set { $0.ahead = -3 * 86_400 }
        await a.library.write(id(1), "One."); await a.sync.exchange()
        let published = await relays["one"].published, status = await a.sync.current
        XCTAssertEqual(published, 0)
        guard case .wrongClock(let seconds) = status.relays[0].state else { return XCTFail() }
        XCTAssertEqual(seconds, 3 * 86_400, accuracy: 5)
        // Five minutes are no reason to stop, but nothing is dated after the relay's own time.
        await relays["one"].set { $0.ahead = -300 }
        await a.sync.lookAgain(); await a.sync.exchange()
        let latest = await relays["one"].stored.values.map(\.createdAt).max() ?? 0
        XCTAssertGreaterThan(latest, 0); XCTAssertLessThanOrEqual(latest, Int64(Date().timeIntervalSince1970) - 290)
    }

    func testAFolderInACloudDriveOnlySends() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays), b = try await mac(relays)
        await b.library.set { $0.isOneWay = true }
        await a.library.write(id(1), "From A."); await b.library.write(id(2), "From B.")
        for one in [a, b, a, b] { await one.sync.exchange() }
        let atA = await a.library.texts.count, atB = await b.library.texts.count, drives = await a.sync.current.macs.compactMap(\.drive)
        XCTAssertEqual(atA, 2); XCTAssertEqual(atB, 1); XCTAssertEqual(drives, ["iCloud Drive"])
    }

    func testARestoredMacNeverGivesANumberTwice() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays, machine: "A")
        await a.library.write(id(1), "One."); await a.sync.exchange()
        let copy = try folder()
        for name in try FileManager.default.contentsOfDirectory(atPath: a.folder.url.path) where name != "Mac.json" && !name.hasPrefix(".") { try copy.write(Data(contentsOf: a.folder.url.appending(path: name)), to: name) }
        await a.library.write(id(1), "One. After the backup."); await a.sync.textChanged(id(1)); await a.sync.exchange(); await a.sync.stop()
        let b = TestLibrary(); await b.write(id(1), "One. After the restore.")
        let again = try await mac(relays, b, in: copy, machine: "A")
        await again.sync.exchange()
        let text = await b.texts[id(1)]?.text ?? ""
        XCTAssertTrue(text.contains("After the backup.") && text.contains("After the restore."), text)
    }

    func testNothingReadableIsOnTheWire() async throws {
        let relays = HomeRelays("one"), a = try await mac(relays)
        await a.library.write(id(1), "Unmistakable words.", name: "Secret folder/Hidden title.md"); await a.sync.exchange(); await a.sync.readBack()
        let all = await relays["one"].traffic.joined()
        for word in ["Unmistakable", "Secret", "Hidden", "MacBook", id(1), key.code] { XCTAssertFalse(all.contains(word), word) }
        XCTAssertFalse(all.contains("\"k\"") || all.contains("client"))
    }

    func testTakingOffTouchesNothingElse() async throws {
        let relays = HomeRelays("one", "two"), a = try await mac(relays), b = try await mac(relays)
        for number in 1...3 { await a.library.write(id(number), "Text \(number).") }
        await a.sync.exchange(); await b.sync.exchange()
        let isOff = await a.sync.takeEverythingOff("wss://one.example"), left = await relays["one"].stored.count, other = await relays["two"].stored.count
        XCTAssertTrue(isOff); XCTAssertEqual(left, 0); XCTAssertGreaterThan(other, 0)
        let atA = await a.library.texts.count, atB = await b.library.texts.values.filter { !$0.isInTrash }.count
        XCTAssertEqual(atA, 3); XCTAssertEqual(atB, 3)
    }

    // MARK: Trying a relay

    func testATrialFindsTheWayIn() async throws {
        let relays = HomeRelays("one"), relay = relays["one"], name = NostrSecretKey.generate(), key = key
        var session = RelayTiming.fast; session.query = .milliseconds(800)
        let connections = LibraryConnections(key: key, transport: relays, timing: session, name: { relay, challenge in try? RelayLists.authentication(author: name.publicKey, relay: relay, challenge: challenge, now: Clock.now()).signed(with: name) })
        func attempt(_ mayUseName: Bool = false) async -> RelayTrial.Outcome { await RelayTrial.run("wss://one.example", connections, asking: relays, mayUseName: mayUseName).0 }
        var outcome = await attempt()
        XCTAssertEqual(outcome, .works(SyncRelay(address: "wss://one.example")))
        let left = await relay.stored.count
        XCTAssertEqual(left, 0, "The trial takes its own event away")
        await relay.set { $0.guests = [key.publicKey.hex] }
        outcome = await attempt(); XCTAssertEqual(outcome, .works(SyncRelay(address: "wss://one.example", login: .library)))
        await relay.set { $0.guests = [name.publicKey.hex] }
        outcome = await attempt(); XCTAssertEqual(outcome, .wantsName)
        outcome = await attempt(true); XCTAssertEqual(outcome, .works(SyncRelay(address: "wss://one.example", login: .name)))
        await relay.set { $0.guests = []; $0.contentLimit = 20_000 }
        outcome = await attempt()
        guard case .works(let small) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(small.size.most, 8_192)
        await relay.set { $0.mood = .takesButKeepsNothing }
        outcome = await attempt(); XCTAssertEqual(outcome, .givesNothingBack)
        await relay.set { $0.mood = .down }
        outcome = await attempt(); guard case .unreachable = outcome else { return XCTFail("\(outcome)") }
    }

    func testFactsOfARelay() {
        let facts = RelayFacts(Data(#"{"name":"A relay","limitation":{"max_message_length":20000,"max_limit":100,"auth_required":true}}"#.utf8), date: Date(timeIntervalSinceNow: 100))
        XCTAssertEqual(facts.name, "A relay"); XCTAssertEqual(facts.size?.most, 8_192); XCTAssertTrue(facts.needsLogin); XCTAssertEqual(facts.ahead ?? 0, 100, accuracy: 1)
    }
}

private final class Ticking: @unchecked Sendable {
    private let lock = NSLock()
    private var extra = 0.0
    var now: Date { lock.withLock { Date(timeIntervalSinceNow: extra - 60 * 86_400) } }
    func pass(_ seconds: Double) { lock.withLock { extra += seconds } }
}

extension HomeRelays {
    init(copying other: HomeRelays, only name: String) { all = other.all.filter { $0.key == "wss://\(name).example" } }
}

private func id(_ number: Int) -> String { String(format: "00000000-0000-0000-0000-%012d", number) }
