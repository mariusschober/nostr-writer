import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

/// Against a relay on this computer, over real sockets:
/// `RELAY=ws://127.0.0.1:7447 GUEST=<hex secret of a key on its list>`.
final class RealRelayTests: XCTestCase {
    func testALibraryGoesThereAndComesBack() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["RELAY"], let guest = environment["GUEST"] else { throw XCTSkip("Only with a relay of one’s own") }
        let key = LibraryKey.make(), name = try NostrSecretKey.parse(guest)
        let connections = LibraryConnections(key: key, transport: PlainTransport(), name: { LibraryConnections.login(name, $0, $1) })
        let (asked, facts) = await RelayTrial.run(address, connections, mayUseName: false)
        XCTAssertEqual(asked, .wantsName); XCTAssertNotNil(facts?.ahead)
        let (outcome, _) = await RelayTrial.run(address, connections, mayUseName: true)
        guard case .works(let relay) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(relay.login, .name)

        let library = TestLibrary(), folder = FileManager.default.temporaryDirectory.appending(path: "Real " + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for number in 1...40 { await library.write(String(format: "00000000-0000-0000-0000-%012d", number), number == 1 ? (0..<9_000).map { "Sentence \($0) of a long text. " }.joined() : "Text \(number).\n", name: "Folder/\(number).md") }
        var timing = LibrarySync.Timing(); timing.perMinute = 3_000
        let sync = try LibrarySync(key: key, folder: DurableFolder(folder.appending(path: "Sync")), library: library, connections: connections, machine: "A", timing: timing)
        await sync.use([relay])
        let began = ContinuousClock.now
        await sync.exchange()
        for _ in 0..<20 { if await sync.current.relays[0].missing == 0 { break }; try await Task.sleep(for: .seconds(3)); await sync.lookAgain(); await sync.exchange() }
        await sync.readBack()
        let status = await sync.current
        print("40 texts there and read back in \(ContinuousClock.now - began)")
        XCTAssertEqual(status.relays[0].kept, 40)
        let found = await LibraryRestore.look([relay], connections), count = try LibraryRestore.write(found, into: folder.appending(path: "Back"))
        XCTAssertEqual(count, 40)
        for text in await library.texts.values { XCTAssertEqual(try String(contentsOf: folder.appending(path: "Back/" + text.name), encoding: .utf8), text.text) }
        await sync.stop()
    }
}
