import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WebRequest: Sendable {
    public var method = "GET"
    public var url: URL
    public var headers: [String: String] = [:]
    public var body: Data?
    /// More than this isn't read.
    public var limit = 1 << 20
    public init(_ url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, limit: Int = 1 << 20) {
        self.url = url; self.method = method; self.headers = headers; self.body = body; self.limit = limit
    }
}

public struct WebAnswer: Sendable {
    public var status: Int
    public var body: Data
    public init(status: Int, body: Data) { self.status = status; self.body = body }
}

public protocol WebFetching: Sendable { func send(_ request: WebRequest) async throws -> WebAnswer }

/// Plain HTTPS without cookies, cache or redirects: where an answer comes from
/// is part of the answer.
public final class WebRequests: NSObject, WebFetching, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!
    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCache = nil; configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 180
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }

    public func send(_ request: WebRequest) async throws -> WebAnswer {
        var plain = URLRequest(url: request.url)
        plain.httpMethod = request.method; plain.httpBody = request.body
        for (name, value) in request.headers { plain.setValue(value, forHTTPHeaderField: name) }
        #if os(Linux)
        let (body, response) = try await session.data(for: plain)
        guard body.count <= request.limit else { throw URLError(.dataLengthExceedsMaximum) }
        #else
        let (bytes, response) = try await session.bytes(for: plain)
        guard response.expectedContentLength <= Int64(request.limit) else { throw URLError(.dataLengthExceedsMaximum) }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            guard body.count <= request.limit else { throw URLError(.dataLengthExceedsMaximum) }
        }
        #endif
        guard let answer = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return WebAnswer(status: answer.statusCode, body: body)
    }
}
