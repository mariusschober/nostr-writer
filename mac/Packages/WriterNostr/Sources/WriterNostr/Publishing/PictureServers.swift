import Foundation
import WriterFoundation

/// Pictures go to servers that keep a file under its own fingerprint (Blossom,
/// BUD-01, 02 and 11), so nobody can pass off another one.
public struct PictureServers: Sendable {
    public enum Problem: Error, Equatable, Sendable {
        case noServer, unreachable, refused(Int), otherPicture, notSecure
    }

    let web: any WebFetching
    public init(web: any WebFetching = WebRequests()) { self.web = web }

    /// The author's own list, the first one first (kind 10063).
    public static func servers(in events: [NostrEvent]) -> [String] {
        guard let newest = ReplaceableOrdering.winner(of: events.filter { $0.kind == 10063 }.compactMap(\.replaceable)),
              let event = events.first(where: { $0.id == newest.eventID }) else { return [] }
        var seen: Set<String> = []
        return event.tags.filter { $0.first == "server" && $0.count > 1 }.compactMap { normalized($0[1]) }.filter { seen.insert($0).inserted }.prefix(10).map { $0 }
    }

    /// `https://host[:port]`; nil for anything else.
    public static func normalized(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), parts.scheme == "https", let host = parts.host, host.contains("."), parts.user == nil else { return nil }
        return "https://" + host + (parts.port.map { ":\($0)" } ?? "")
    }

    /// Good for five minutes, for this picture and these servers only.
    static func login(author: NostrPublicKey, digest: String, servers: [String], now: Int64) -> UnsignedEvent {
        UnsignedEvent(author: author, createdAt: now, kind: 24242,
                      tags: [["t", "upload"], ["x", digest], ["expiration", String(now + 300)]] + servers.compactMap { URLComponents(string: $0)?.host }.map { ["server", $0] },
                      content: "Upload a picture")
    }

    static func header(_ event: NostrEvent) -> String {
        "Nostr " + Data(event.json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Sends one picture. The first server that takes it gives the address,
    /// the others keep copies. It counts only once it has come back the same.
    /// - Returns: its address and the servers that have it.
    public func send(_ picture: Data, type: String, to servers: [String], author: NostrPublicKey, now: Int64? = nil,
                     sign: @Sendable (UnsignedEvent) async throws -> NostrEvent) async throws -> (address: String, digest: String, copies: Int) {
        let servers = servers.compactMap(Self.normalized)
        guard !servers.isEmpty else { throw Problem.noServer }
        let digest = Hex.encode(Digests.sha256(picture))
        let event = try await sign(Self.login(author: author, digest: digest, servers: servers, now: now ?? Clock.now()))
        let header = Self.header(event)
        var address: String?, copies = 0, problem: Problem?
        for server in servers {
            do {
                let found = try await put(picture, type: type, digest: digest, at: server, header: header)
                if address == nil {
                    guard let back = try? await web.send(WebRequest(found, limit: picture.count + 1)), back.status == 200, back.body == picture else { throw Problem.otherPicture }
                    address = found.absoluteString
                }
                copies += 1
            } catch let error as Problem { problem = problem ?? error }
        }
        guard let address else { throw problem ?? .unreachable }
        return (address, digest, copies)
    }

    private func put(_ picture: Data, type: String, digest: String, at server: String, header: String) async throws -> URL {
        let request = WebRequest(URL(string: server + "/upload")!, method: "PUT",
                                 headers: ["Content-Type": type, "Authorization": header, "X-SHA-256": digest], body: picture, limit: 64 << 10)
        guard let answer = try? await web.send(request) else { throw Problem.unreachable }
        guard answer.status == 200 || answer.status == 201 else { throw Problem.refused(answer.status) }
        guard let told = try? StrictJSONParser.parse(answer.body), told["sha256"]?.string?.lowercased() == digest else { throw Problem.otherPicture }
        guard let text = told["url"]?.string, let url = URL(string: text), url.scheme?.lowercased() == "https", url.host()?.isEmpty == false,
              !text.contains(where: { $0.isWhitespace || "()<>\"".contains($0) }) else { throw Problem.notSecure }
        return url
    }
}
