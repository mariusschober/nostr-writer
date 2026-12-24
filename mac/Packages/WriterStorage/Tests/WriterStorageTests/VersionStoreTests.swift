import Foundation
import XCTest
@testable import WriterStorage
import WriterFoundation

final class PretendShelf: VersionKeyShelf, @unchecked Sendable {
    private let lock = NSLock()
    private var key: Data?
    private var isLocked = false
    init(_ key: Data? = nil) { self.key = key }
    func read() throws -> Data? { try lock.withLock { if isLocked { throw RecoveryKeyError.locked("later") }; return key } }
    func keep(_ key: Data) throws { lock.withLock { self.key = key } }
    func set(_ key: Data?, isLocked: Bool = false) { lock.withLock { self.key = key; self.isLocked = isLocked } }
}

final class VersionStoreTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; return z ^ (z >> 29) }
    }

    func testEveryVersionComesBackByteForByteAndTheDiskHoldsNoWord() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let shelf = PretendShelf(), number = UUID(), other = UUID()
        var store = try VersionStore.open(in: workspace.root, shelf: shelf).store
        var dice = Dice(state: 4), text = Array("A SECRETTOKEN stands at the beginning. Straße, 北京, 👩‍👩‍👧.".utf8)
        var kept: [Int64: Data] = [:]
        for round in 0..<1_000 {
            let at = Int.random(in: 0...text.count, using: &dice)
            if text.count > 60, Bool.random(using: &dice) { text.removeSubrange(at..<min(text.count, at + Int.random(in: 1...30, using: &dice))) }
            else { text.insert(contentsOf: Array("words \(round) ".utf8), at: at) }
            if round % 97 == 0 { text = Array("Wholly new \(round). ".utf8) + text.reversed() }
            let version = try await store.keep(Data(text), of: number, reason: round % 50 == 3 ? .published : .rest, at: Double(round))
            if let version { kept[version.id] = Data(text) }
            if round % 100 == 0 { try await store.keep(Data("Another text \(round)".utf8), of: other, reason: .rest, at: Double(round)) }
            if round == 500 { await store.close(); store = try VersionStore.open(in: workspace.root, shelf: shelf).store }
        }
        let versions = try await store.versions(of: number)
        XCTAssertEqual(Set(versions.map(\.id)), Set(kept.keys))
        for version in versions.shuffled(using: &dice).prefix(60) {
            let found = try await store.text(of: version.id, in: number)
            XCTAssertEqual(found, kept[version.id]); XCTAssertEqual(found?.count, version.size)
        }
        let last = try await store.lastText(of: number)
        XCTAssertEqual(last, Data(text))

        // Thinned a year later: what must stay is there, and still byte for byte.
        let staying = VersionStore.staying(versions, now: 86_400 * 365, calendar: .current)
        let gone = try await store.thin(now: 86_400 * 365)
        XCTAssertEqual(gone, versions.count - staying.count + 7, "of the other text, ten versions of one day, the first, the newest and one for the day stay")
        let left = try await store.versions(of: number)
        XCTAssertEqual(Set(left.map(\.id)), staying)
        XCTAssertEqual(left.filter { $0.reason == .published }.count, versions.filter { $0.reason == .published }.count)
        for version in left { let found = try await store.text(of: version.id, in: number); XCTAssertEqual(found, kept[version.id]) }
        try await store.keep(Data("And on it goes.".utf8), of: number, reason: .rest)
        let onwards = try await store.lastText(of: number)
        XCTAssertEqual(onwards, Data("And on it goes.".utf8))
        await store.close()
        for file in try FileManager.default.contentsOfDirectory(at: workspace.root.appending(path: "Versions"), includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: file)
            for word in ["SECRETTOKEN", "words ", "Another"] { XCTAssertNil(bytes.range(of: Data(word.utf8)), "\(word) in \(file.lastPathComponent)") }
        }
    }

    func testWhatMacsShareStandsApartAndGoesAfterNinetyDays() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let shelf = PretendShelf(), number = UUID(), day = 86_400.0
        var store = try VersionStore.open(in: workspace.root, shelf: shelf).store
        try await store.keep(Data("My own.".utf8), of: number, reason: .rest, at: 0)
        for round in 0..<120 { try await store.keepShared(Data("Sentence \(round / 2). And the rest of it.".utf8), about: Data("SECRETCLOCK \(round)".utf8), of: number, at: Double(round) * day) }
        await store.close(); store = try VersionStore.open(in: workspace.root, shelf: shelf).store
        let own = try await store.versions(of: number)
        XCTAssertEqual(own.count, 1)
        var all = try await store.shared(of: number)
        XCTAssertEqual(all.map(\.about), (0..<120).reversed().map { Data("SECRETCLOCK \($0)".utf8) })
        for (place, round) in (0..<120).reversed().enumerated() where round % 7 == 0 { let text = try await store.sharedText(all[place].id, of: number); XCTAssertEqual(text, Data("Sentence \(round / 2). And the rest of it.".utf8)) }
        try await store.thin(now: 120 * day)
        all = try await store.shared(of: number)
        XCTAssertEqual(all.count, 89)
        let oldest = try await store.sharedText(all[88].id, of: number)
        XCTAssertEqual(oldest, Data("Sentence 15. And the rest of it.".utf8))
        await store.close()
        let disk = try Data(contentsOf: workspace.root.appending(path: "Versions/versions.sqlite"))
        XCTAssertNil(disk.range(of: Data("SECRETCLOCK".utf8))); XCTAssertNil(disk.range(of: Data("Sentence".utf8)))
    }

    func testNoOtherKeyIsMadeWhileTheSheetCanOpenTheOldOne() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let shelf = PretendShelf(), number = UUID()
        let store = try VersionStore.open(in: workspace.root, shelf: shelf).store
        try await store.keep(Data("One.".utf8), of: number, reason: .rest); await store.close()
        let key = try shelf.read()
        try Data("sealed".utf8).write(to: workspace.root.appending(path: "Versions/\(VersionStore.sealedKey)"))
        shelf.set(nil)
        XCTAssertThrowsError(try VersionStore.open(in: workspace.root, shelf: shelf)) { XCTAssertEqual($0 as? RecoveryKeyError, .missing) }
        XCTAssertNil(try shelf.read())
        shelf.set(key)
        let text = try await VersionStore.open(in: workspace.root, shelf: shelf).store.lastText(of: number)
        XCTAssertEqual(text, Data("One.".utf8))
    }

    func testTheSameTextIsKeptOnceUnlessItWentOut() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let store = try VersionStore.open(in: workspace.root, shelf: PretendShelf()).store, number = UUID(), text = Data("One.".utf8)
        for reason in [TextVersion.Reason.rest, .sentence, .closed, .published, .published, .rest] { try await store.keep(text, of: number, reason: reason) }
        let reasons = try await store.versions(of: number).map(\.reason)
        XCTAssertEqual(reasons, [.rest, .published])
        try await store.keep(Data(), of: number, reason: .rest)
        let empty = try await store.lastText(of: number)
        XCTAssertEqual(empty, Data())
        await store.close()
    }

    func testThinningKeepsAWeekThenHoursThenDays() {
        let day = 86_400.0, now = 400 * day
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        // Every ten minutes for a hundred days.
        let versions: [TextVersion] = (0..<14_400).map { index in
            let madeAt = now - 100 * day + Double(index) * 600
            return TextVersion(id: Int64(index + 1), madeAt: madeAt, reason: index == 77 ? .elsewhere : .rest, size: 1)
        }
        let staying = VersionStore.staying(versions, now: now, calendar: calendar), left = versions.filter { staying.contains($0.id) }
        func count(_ from: Double, _ to: Double) -> Int {
            left.filter { version in
                let age = now - version.madeAt
                return age > from * day && age <= to * day
            }.count
        }
        XCTAssertEqual(count(0, 7), 1_008, accuracy: 1)
        XCTAssertEqual(count(7, 37), 720, accuracy: 2)
        XCTAssertEqual(count(37, 100), 65, accuracy: 2)
        XCTAssertTrue(left.contains { $0.id == 78 }); XCTAssertTrue(left.contains { $0.id == 1 })
    }

    func testALostKeyLocksOnlyWhatWasThere() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let shelf = PretendShelf(), number = UUID(), day = Date(timeIntervalSince1970: 1_798_027_200)
        let first = try VersionStore.open(in: workspace.root, shelf: shelf, today: day)
        XCTAssertNil(first.putAside)
        try await first.store.keep(Data("Old.".utf8), of: number, reason: .rest)
        await first.store.close()
        let key = try XCTUnwrap(try shelf.read())

        // A locked Keychain is no reason to touch anything.
        shelf.set(key, isLocked: true)
        XCTAssertThrowsError(try VersionStore.open(in: workspace.root, shelf: shelf, today: day))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: workspace.root.path), ["Versions"])

        for wrong in [nil, Data(repeating: 9, count: 32), Data([1])] {
            shelf.set(wrong)
            let next = try VersionStore.open(in: workspace.root, shelf: shelf, today: day)
            XCTAssertTrue(try XCTUnwrap(next.putAside).lastPathComponent.hasPrefix("Versions, locked on 23 December 2026"))
            let versions = try await next.store.versions(of: number)
            XCTAssertTrue(versions.isEmpty)
            try await next.store.keep(Data("New.".utf8), of: number, reason: .rest)
            await next.store.close()
        }
        // The first one still opens with its own key.
        let back = try TempWorkspace(); defer { back.remove() }
        try FileManager.default.copyItem(at: workspace.root.appending(path: "Versions, locked on 23 December 2026"), to: back.root.appending(path: "Versions"))
        let again = try VersionStore.open(in: back.root, shelf: PretendShelf(key)).store
        let text = try await again.lastText(of: number)
        XCTAssertEqual(text, Data("Old.".utf8))
        await again.close()
    }

    func testADamagedStoreIsPutAside() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let folder = workspace.root.appending(path: "Versions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 9_000).write(to: folder.appending(path: "versions.sqlite"))
        let opening = try VersionStore.open(in: workspace.root, shelf: PretendShelf())
        XCTAssertNotNil(opening.putAside)
        try await opening.store.keep(Data("New.".utf8), of: UUID(), reason: .rest)
        await opening.store.close()
    }

    func testOneDamagedEntryCostsOnlyWhatWasToldByIt() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let shelf = PretendShelf(), number = UUID()
        let store = try VersionStore.open(in: workspace.root, shelf: shelf).store
        var kept: [(TextVersion.ID, Data)] = []
        func keep(_ words: String, in store: VersionStore) async throws {
            let text = Data("The bees hum in the garden all day, \(words) of them.".utf8), version = try await store.keep(text, of: number, reason: .rest)
            kept.append((try XCTUnwrap(version).id, text))
        }
        for round in 0..<10 { try await keep("\(round)", in: store) }
        await store.close()
        let database = try SQLiteConnection(path: workspace.root.appending(path: "Versions/versions.sqlite").path, busyTimeoutMilliseconds: 1_000)
        try database.execute("UPDATE versions SET sealed = zeroblob(length(sealed)) WHERE id = \(kept[4].0)")
        database.close()

        let later = try VersionStore.open(in: workspace.root, shelf: shelf).store
        for round in 10..<13 { try await keep("\(round)", in: later) }
        let listed = try await later.versions(of: number).map(\.id), good = kept[..<4] + kept[10...]
        XCTAssertEqual(listed, good.map(\.0))
        for (id, text) in good { let found = try await later.text(of: id, in: number); XCTAssertEqual(found, text) }
        let gone = try await later.text(of: kept[7].0, in: number), last = try await later.lastText(of: number)
        XCTAssertNil(gone); XCTAssertEqual(last, kept[12].1)
        // Thinning walks past it too, and takes nothing that can't be read.
        try await later.thin(now: Date().timeIntervalSince1970 + 60 * 86_400)
        let after = try await later.lastText(of: number)
        XCTAssertEqual(after, kept[12].1)
        await later.close()
    }

    func testTwoStoresOnOneFileKeepEveryVersion() async throws {
        let workspace = try TempWorkspace(); defer { workspace.remove() }
        let shelf = PretendShelf(), number = UUID()
        let one = try VersionStore.open(in: workspace.root, shelf: shelf).store
        try await one.keep(Data("The bees hum, and nobody knows why.".utf8), of: number, reason: .begin)
        let two = try VersionStore.open(in: workspace.root, shelf: shelf).store
        _ = try await two.lastText(of: number)
        var kept: [(TextVersion.ID, Data)] = []
        for round in 0..<20 {
            for (store, words) in [(one, "One"), (two, "In the evening. Two")] {
                let text = Data("The bees hum, and nobody knows why. \(words) \(round).".utf8), version = try await store.keep(text, of: number, reason: .rest)
                kept.append((try XCTUnwrap(version).id, text))
            }
        }
        await one.close(); await two.close()
        let later = try VersionStore.open(in: workspace.root, shelf: shelf).store
        for (id, text) in kept { let found = try await later.text(of: id, in: number); XCTAssertEqual(found, text) }
        await later.close()
    }
}
