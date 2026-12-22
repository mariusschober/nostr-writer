import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr
#if canImport(Network)
import Network
#endif

final class InteroperabilityTests: XCTestCase {
    /// Writes events for `tools/nostr-interop` to check with a separate implementation.
    /// The key is disposable and made for this run.
    func testExportForIndependentDecoder() throws {
        guard let path = ProcessInfo.processInfo.environment["NW_INTEROP_OUT"] else {
            throw XCTSkip("Set NW_INTEROP_OUT to write events for the independent decoder.")
        }
        let key = NostrSecretKey.generate()
        let text = "# e\u{301} é\r\n\tcode \"x\" \\ \u{2028} 🌊\n" + String(repeating: "long ", count: 14_000)
        let article = try UnsignedEvent(author: key.publicKey, createdAt: 1_700_000_000, kind: 30023,
                                        tags: [["d", "0123456789abcdef0123456789abcdef"], ["title", "Tïtle"], ["published_at", "1700000000"]], content: text).signed(with: key)
        let draft = try DraftWrapper.event(author: key.publicKey, identifier: "abc", targetKind: 30023,
                                           encrypted: NIP44.encryptToSelf(article.unsigned.json, with: key), createdAt: 1_700_000_001).signed(with: key)
        let relay = "wss://relay.example/path?Q=1"
        let output: [String: String] = [
            "nsec": key.nsec, "npub": key.publicKey.npub, "content": text, "article": article.json, "draft": draft.json,
            "naddr": NIP19.naddr(identifier: "0123456789abcdef0123456789abcdef", author: key.publicKey, kind: 30023, relays: [relay]),
            "nevent": NIP19.nevent(article, relays: [relay]),
        ]
        try JSONEncoder().encode(output).write(to: URL(filePath: path))
    }

    #if canImport(Network)
    /// The real URLSession socket against a real local WebSocket server.
    func testSystemSocketPublishesToALoopbackRelay() async throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "loopback relay")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.serve(connection)
        }
        let (ports, port) = AsyncStream.makeStream(of: UInt16.self)
        listener.stateUpdateHandler = { [weak listener] state in
            if case .ready = state, let value = listener?.port?.rawValue { port.yield(value) }
            if case .failed = state { port.finish() }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        var iterator = ports.makeAsyncIterator()
        let bound = await iterator.next()
        let relay = try RelayURL(normalizing: "ws://127.0.0.1:\(XCTUnwrap(bound))", configuration: .developer)
        let session = RelaySession(relay: relay, transport: WebSocketTransport())
        let outcome = await session.publish(try note("hello", .generate()))
        XCTAssertEqual(outcome, .accepted("stored"))
        let result = await session.fetch(.init(kinds: [1], limit: 5))
        XCTAssertTrue(result.isComplete)
        await session.shutDown()
    }

    private static func serve(_ connection: NWConnection) {
        connection.receiveMessage { data, _, _, error in
            guard error == nil, let data else { return }
            var answer: String?
            if let message = try? StrictJSONParser.parse(data).array {
                if message[0].string == "EVENT", let id = message[1]["id"]?.string { answer = "[\"OK\",\"\(id)\",true,\"stored\"]" }
                if message[0].string == "REQ", let subscription = message[1].string { answer = "[\"EOSE\",\"\(subscription)\"]" }
            }
            if let answer {
                let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                connection.send(content: Data(answer.utf8), contentContext: context, completion: .contentProcessed { _ in })
            }
            serve(connection)
        }
    }

    func testUnreachableAddressFailsInsteadOfHanging() async throws {
        let relay = try RelayURL(normalizing: "ws://127.0.0.1:9", configuration: .developer)
        let session = RelaySession(relay: relay, transport: WebSocketTransport())
        guard case .unreachable = await session.publish(try note("hello", .generate())) else { return XCTFail() }
    }
    #endif
}
