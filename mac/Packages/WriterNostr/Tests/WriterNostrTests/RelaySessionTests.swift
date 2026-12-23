import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class RelaySessionTests: XCTestCase {
    private let url = RelayURL.test("one")
    private let key = NostrSecretKey.generate()

    private func session(_ relay: FakeRelay, authenticator: RelayAuthenticator? = nil) -> RelaySession {
        RelaySession(relay: url, transport: FakeTransport(relays: [url: relay]), timing: .fast, authenticator: authenticator)
    }

    func testAcceptedRejectedAndTemporaryRefusal() async throws {
        let relay = FakeRelay()
        await relay.set { $0.answers = [.accept, .reject("blocked: no\u{202E}\nway"), .reject("rate-limited: slow down")] }
        let session = session(relay)
        let first = await session.publish(try note("a", key))
        XCTAssertEqual(first, .accepted(""))
        let second = await session.publish(try note("b", key))
        XCTAssertEqual(second, .rejected("blocked: noway", retryable: false))
        let third = await session.publish(try note("c", key))
        XCTAssertEqual(third, .rejected("rate-limited: slow down", retryable: true))
        let connections = await relay.connections
        XCTAssertEqual(connections, 1)
    }

    func testTheSameEventAtTheSameTimeIsSentOnceAndAnswersEveryone() async throws {
        let relay = FakeRelay()
        await relay.set { $0.answers = [.acceptAfter(.milliseconds(80))] }
        let session = session(relay), event = try note("a", key)
        let outcomes = await withTaskGroup(of: RelayOutcome.self) { group in
            for _ in 0..<20 { group.addTask { await session.publish(event) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(outcomes, Array(repeating: .accepted(""), count: 20))
        let sent = await relay.eventsReceived
        XCTAssertEqual(sent.count, 1)
    }

    func testSilenceTimesOutAndALateAnswerIsHarmless() async throws {
        let relay = FakeRelay()
        await relay.set { $0.answers = [.acceptAfter(.milliseconds(450)), .accept] }
        let session = session(relay)
        let first = await session.publish(try note("a", key))
        XCTAssertEqual(first, .timedOut)
        let second = await session.publish(try note("b", key))
        XCTAssertEqual(second, .accepted(""))
        try await Task.sleep(for: .milliseconds(200))
    }

    func testCancellationResolvesOnlyItsOwnWaiter() async throws {
        let relay = FakeRelay()
        await relay.set { $0.answers = [.acceptAfter(.milliseconds(120))] }
        let session = session(relay), event = try note("a", key)
        let cancelled = Task { await session.publish(event) }
        let kept = Task { await session.publish(event) }
        try await eventually("event sent") { await relay.eventsReceived.count == 1 }
        cancelled.cancel()
        let one = await cancelled.value, two = await kept.value
        XCTAssertEqual(one, .cancelled)
        XCTAssertEqual(two, .accepted(""))
        let next = try note("b", key)
        let before = Task { await session.publish(next) }
        before.cancel()
        _ = await before.value // Either answer is fine; hanging is not.
    }

    func testALostSocketFailsItsWaitersAndANewOneStartsClean() async throws {
        let relay = FakeRelay()
        await relay.set { $0.answers = [.drop, .acceptAfter(.milliseconds(60))] }
        let session = session(relay)
        guard case .unreachable = await session.publish(try note("a", key)) else { return XCTFail("expected a lost connection") }
        let second = await session.publish(try note("b", key))
        XCTAssertEqual(second, .accepted(""))
        let connections = await relay.connections
        XCTAssertEqual(connections, 2)
    }

    func testARelayThatAlreadyHasTheEventAcceptedIt() async throws {
        let relay = FakeRelay()
        await relay.set { $0.answers = [.reject("duplicate: already have this event")] }
        let outcome = await session(relay).publish(try note("a", key))
        XCTAssertEqual(outcome, .accepted("duplicate: already have this event"))
    }

    func testRefusedConnectionAndShutdown() async throws {
        let relay = FakeRelay()
        await relay.set { $0.refusesConnections = true }
        let session = session(relay)
        guard case .unreachable = await session.publish(try note("a", key)) else { return XCTFail() }
        await relay.set { $0.refusesConnections = false; $0.fallback = .silence }
        let next = try note("b", key)
        let waiting = Task { await session.publish(next) }
        try await eventually("event sent") { await relay.eventsReceived.count == 1 }
        await session.shutDown()
        let outcome = await waiting.value
        XCTAssertEqual(outcome, .cancelled)
        let after = await session.publish(try note("c", key))
        XCTAssertEqual(after, .cancelled)
    }

    func testIdleSocketsClose() async throws {
        let relay = FakeRelay(), session = session(relay)
        _ = await session.publish(try note("a", key))
        try await Task.sleep(for: .milliseconds(350))
        _ = await session.publish(try note("b", key))
        let connections = await relay.connections
        XCTAssertEqual(connections, 2)
    }

    func testFetchKeepsOnlyAuthenticMatchingEvents() async throws {
        let relay = FakeRelay(), other = NostrSecretKey.generate()
        let mine = try note("mine", key), theirs = try note("theirs", other), wrongKind = try note("kind", key, kind: 7)
        await relay.store(mine)
        let forged = try note("x", key).json.replacingOccurrences(of: "\"x\"", with: "\"y\"")
        await relay.set { $0.injected = [forged, theirs.json, wrongKind.json, mine.json, "{}", "1"] }
        let session = session(relay)
        let result = await session.fetch(.init(authors: [key.publicKey], kinds: [1], limit: 10))
        XCTAssertEqual(result.events, [mine])
        XCTAssertTrue(result.isComplete)
        try await eventually("CLOSE sent") { await relay.received.contains { $0.hasPrefix("[\"CLOSE\"") } }
    }

    func testFetchIsBoundedAndTimesOutWithWhatArrived() async throws {
        let relay = FakeRelay()
        for index in 0..<5 { await relay.store(try note("\(index)", key)) }
        let session = session(relay)
        let bounded = await session.fetch(.init(kinds: [1], limit: 3))
        XCTAssertEqual(bounded.events.count, 3)
        await relay.set { $0.ignoresEndOfStored = true }
        let partial = await session.fetch(.init(kinds: [1], limit: 100))
        XCTAssertEqual(partial.events.count, 5)
        XCTAssertFalse(partial.isComplete)
        XCTAssertNotNil(partial.problem)
    }

    func testLoginHappensOnlyWithApprovalAndOnlyOncePerSocket() async throws {
        let relay = FakeRelay(), key = key
        await relay.set { $0.requiresLogin = true }
        let refused = await session(relay).publish(try note("a", key))
        XCTAssertEqual(refused, .authenticationRequired("auth-required: log in"))
        let declined = await session(relay) { _, _ in nil }.publish(try note("a", key))
        XCTAssertEqual(declined, .authenticationRequired("auth-required: log in"))
        let attempts = await relay.received.filter { $0.hasPrefix("[\"AUTH\"") }
        XCTAssertTrue(attempts.isEmpty)

        let approved = session(relay) { relay, challenge in
            try? RelayLists.authentication(author: key.publicKey, relay: relay, challenge: challenge, now: 1_700_000_000).signed(with: key)
        }
        async let one = approved.publish(try note("b", key))
        async let two = approved.publish(try note("c", key))
        async let three = approved.fetch(.init(kinds: [1], limit: 10))
        let results = try await (one, two, three)
        XCTAssertEqual(results.0, .accepted(""))
        XCTAssertEqual(results.1, .accepted(""))
        XCTAssertTrue(results.2.isComplete)
        let logins = await relay.received.filter { $0.hasPrefix("[\"AUTH\"") }
        XCTAssertEqual(logins.count, 1)
    }

    func testNothingButALoginCanBeSentAsALogin() async throws {
        let relay = FakeRelay(), key = key
        await relay.set { $0.requiresLogin = true }
        let outcome = await session(relay) { _, _ in try? note("private words", key) }.publish(try note("a", key))
        XCTAssertEqual(outcome, .authenticationRequired("auth-required: log in"))
        let leaked = await relay.received.contains { $0.contains("private words") }
        XCTAssertFalse(leaked)
    }
}
