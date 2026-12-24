import Foundation
import WriterFoundation

/// Brings a library back with nothing but the code and a relay, without the app.
public enum LibraryRestore {
    public struct Found: Sendable { public var texts: [(id: String, version: SyncedVersion)] = [], problems: [String: String] = [:], damaged = 0 }

    public static func look(_ relays: [SyncRelay], _ connections: LibraryConnections) async -> Found {
        var found = Found(), versions: [String: [SyncedVersion]] = [:]
        for relay in relays {
            guard let url = relay.url else { found.problems[relay.address] = "This isn’t the address of a relay."; continue }
            let session = connections.session(url, relay.login)
            var until: Int64?, seen: Set<EventID> = [], newest: [String: NostrEvent] = [:]
            while true {
                let answer = await session.fetch(RelayFilter(authors: [connections.key.publicKey], kinds: [LibraryItem.kind], until: until, limit: 500))
                guard answer.isComplete else { found.problems[relay.address] = answer.problem ?? "It doesn’t answer."; break }
                let new = answer.events.filter { seen.insert($0.id).inserted }
                for event in new { if let address = event.unsigned.uniqueTag("d"), newest[address].map({ ($0.createdAt, event.id.hex) < (event.createdAt, $0.id.hex) }) ?? true { newest[address] = event } }
                guard let oldest = answer.events.map(\.createdAt).min() else { break }
                until = new.isEmpty ? oldest - 1 : oldest
            }
            await session.shutDown()
            var heads: [(String, String, Shelf.Head)] = [], pieces: [String: String] = [:]
            for (address, event) in newest {
                switch try? LibraryItem(event, connections.key) {
                case .head(let text, let mac, let head, _): heads.append((text, mac, head))
                case .piece(_, _, _, let words): pieces[address] = words
                case .card, .test: break
                case nil: found.damaged += 1
                }
            }
            for (text, mac, head) in heads {
                if let version = Shelf.read(head, piece: { pieces[LibraryItem.piece($0, of: text, mac, connections.key)] }) { versions[text, default: []].append(version) } else { found.damaged += 1 }
            }
        }
        for (id, all) in versions {
            var newest = SyncedVersion.newest(all), one = newest.removeFirst()
            for other in newest { one = one.joined(with: other, base: nil) }
            if !one.isGone { found.texts.append((id, one)) }
        }
        found.texts.sort { ($0.version.name, $0.id) < ($1.version.name, $1.id) }
        return found
    }

    /// Takes everything under this key off a relay. Only drawers are emptied: no
    /// other Mac reads that a text is over.
    public static func takeOff(_ relay: SyncRelay, _ connections: LibraryConnections) async -> Bool {
        guard let url = relay.url else { return false }
        let session = connections.session(url, relay.login)
        defer { Task { await session.shutDown() } }
        for _ in 0..<40 {
            let answer = await session.fetch(RelayFilter(authors: [connections.key.publicKey], kinds: [LibraryItem.kind], limit: 200))
            guard answer.isComplete else { return false }
            if answer.events.isEmpty { return true }
            let addresses = answer.events.compactMap { $0.unsigned.uniqueTag("d") }, latest = answer.events.map(\.createdAt).max() ?? 0
            guard let gone = try? LibraryDeletion.event(addresses, connections.key, at: max(Clock.now(), latest)), case .accepted = await session.publish(gone) else { return false }
        }
        return false
    }

    /// Writes everything into a folder that may not hold a file of the same name.
    public static func write(_ found: Found, into folder: URL) throws -> Int {
        var count = 0
        for (_, version) in found.texts {
            let place = folder.appending(path: version.isInTrash ? "Trash/" + version.name : version.name)
            let parent = place.deletingLastPathComponent(), stem = place.deletingPathExtension().lastPathComponent, ending = place.pathExtension
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            var target = place, number = 2
            while FileManager.default.fileExists(atPath: target.path) { target = parent.appending(path: "\(stem) \(number).\(ending)"); number += 1 }
            try Data(version.text.utf8).write(to: target, options: .withoutOverwriting)
            count += 1
        }
        return count
    }
}
