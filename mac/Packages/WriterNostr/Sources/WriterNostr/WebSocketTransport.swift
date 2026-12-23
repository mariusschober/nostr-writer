import Foundation
import WriterFoundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The system WebSocket with ordinary TLS checks and nothing written to disk.
public struct WebSocketTransport: RelayTransport {
    public static let maximumMessageBytes = 2 << 20

    public init() {}

    public func connect(to relay: RelayURL) async throws -> any RelayConnection {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 60
        let opening = SocketOpening()
        let session = URLSession(configuration: configuration, delegate: opening, delegateQueue: nil)
        let task = session.webSocketTask(with: try relay.asURL())
        task.maximumMessageSize = Self.maximumMessageBytes
        let socket = WebSocketConnection(session: session, task: task)
        do {
            try await withTaskCancellationHandler {
                try await opening.wait { task.resume() }
            } onCancel: { socket.close(); opening.finish(.failure(CancellationError())) }
        } catch { socket.close(); throw error }
        return socket
    }
}

/// Turns URLSession's delegate callbacks into one awaited result.
private final class SocketOpening: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var result: Result<Void, Error>?

    func wait(starting start: () -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let early = lock.withLock { () -> Result<Void, Error>? in
                if result == nil { self.continuation = continuation }
                return result
            }
            if let early { continuation.resume(with: early) } else { start() }
        }
    }

    func finish(_ outcome: Result<Void, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            guard result == nil else { return nil }
            result = outcome
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: outcome)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) { finish(.success(())) }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish(.failure(RelayTransportError.closed))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(.failure(error ?? RelayTransportError.closed))
    }
    /// A relay is contacted at the address the author approved, not where it points next.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

private final class WebSocketConnection: RelayConnection, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(session: URLSession, task: URLSessionWebSocketTask) { self.session = session; self.task = task }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        default: throw RelayTransportError.unsupportedMessage
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
