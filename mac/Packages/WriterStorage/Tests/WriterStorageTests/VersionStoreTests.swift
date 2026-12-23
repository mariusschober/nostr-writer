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
}
