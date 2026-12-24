import Foundation
import WriterFoundation

/// One event of the library, open: a head, a piece, or the card of a Mac.
/// `mac/SYNC-FORMAT.md` describes it for everybody else.
public enum LibraryItem: Equatable, Sendable {
    public static let kind = 30078
    static let version = 1

    case head(text: String, mac: String, Shelf.Head, saved: Int64)
    case piece(text: String, mac: String, number: Int, words: String)
    case card(MacCard)
    /// Lies there only while a relay is tried.
    case test(mac: String, words: String)

    public struct MacCard: Codable, Hashable, Sendable {
        public var mac: String
        /// "Clara’s MacBook"
        public var called: String
        public var wrote: Int64
        public var texts: Int
        /// "iCloud Drive", if its folder travels by itself.
        public var drive: String?
        public init(mac: String, called: String, wrote: Int64, texts: Int, drive: String? = nil) { (self.mac, self.called, self.wrote, self.texts, self.drive) = (mac, called, wrote, texts, drive) }
    }

    public enum Problem: Error, Equatable, Sendable { case notOurs, newer, malformed(String) }

    // MARK: Writing

    private struct Wire: Codable {
        var v: Int, what: String, mac: String
        var id: String?, clock: SyncClock?, name: String?, trash: Bool?, gone: Bool?, saved: Int64?, side: TextSide?, places: [TextMerge.Place]?
        var text: String?, pieces: [Shelf.Piece]?, sides: [Shelf.Piece]?
        var n: Int?
        var called: String?, wrote: Int64?, texts: Int?, drive: String?
    }

    private var wire: Wire {
        switch self {
        case .head(let text, let mac, let head, let saved):
            let one = head.version
            if one.isGone { return Wire(v: Self.version, what: "text", mac: mac, id: text, clock: one.clock, name: one.name, gone: true, saved: saved) }
            return Wire(v: Self.version, what: "text", mac: mac, id: text, clock: one.clock, name: one.name, trash: one.isInTrash ? true : nil, saved: saved,
                        side: one.side == TextSide() ? nil : one.side, places: one.places.isEmpty ? nil : one.places,
                        text: head.pieces.isEmpty ? one.text : nil, pieces: head.pieces.isEmpty ? nil : head.pieces, sides: head.side.isEmpty ? nil : head.side)
        case .piece(let text, let mac, let number, let words): return Wire(v: Self.version, what: "piece", mac: mac, id: text, text: words, n: number)
        case .card(let card): return Wire(v: Self.version, what: "mac", mac: card.mac, called: card.called, wrote: card.wrote, texts: card.texts, drive: card.drive)
        case .test(let mac, let words): return Wire(v: Self.version, what: "test", mac: mac, text: words)
        }
    }

    public func address(_ key: LibraryKey) -> String {
        switch self {
        case .head(let text, let mac, _, _): Self.head(of: text, mac, key)
        case .piece(let text, let mac, let number, _): Self.piece(number, of: text, mac, key)
        case .card(let card): key.address("mac", "", card.mac, "card")
        case .test(let mac, _): key.address("test", "", mac, "1")
        }
    }
    public static func head(of text: String, _ mac: String, _ key: LibraryKey) -> String { key.address("text", text, mac, "head") }
    public static func piece(_ number: Int, of text: String, _ mac: String, _ key: LibraryKey) -> String { key.address("piece", text, mac, "\(number)") }

    public func event(_ key: LibraryKey, at time: Int64) throws -> NostrEvent {
        let bytes = try Shelf.coder.encode(wire)
        guard bytes.count <= Shelf.Size.limit else { throw Problem.malformed("too large") }
        return try UnsignedEvent(author: key.publicKey, createdAt: time, kind: Self.kind, tags: [["d", address(key)]], content: key.seal(Array(bytes))).signed(with: key.signer)
    }

    // MARK: Reading

    /// Whatever a relay sends is checked again: who signed it, whether it opens,
    /// and whether it lies where its own words say it belongs.
    public init(_ event: NostrEvent, _ key: LibraryKey) throws {
        guard event.kind == Self.kind, event.author == key.publicKey, let address = event.unsigned.uniqueTag("d") else { throw Problem.notOurs }
        let bytes: [UInt8]
        do { bytes = try key.open(event.content) } catch { throw Problem.notOurs }
        try self.init(bytes)
        guard self.address(key) == address else { throw Problem.notOurs }
    }

    init(_ bytes: [UInt8]) throws {
        guard let json = try? StrictJSONParser.parse(bytes, limits: StrictJSONLimits(bytes: 1 << 20, depth: 8, items: 50_000)) else { throw Problem.malformed("not JSON") }
        guard let version = json["v"]?.integer else { throw Problem.malformed("no version") }
        guard version <= Self.version else { throw Problem.newer }
        guard let one = try? JSONDecoder().decode(Wire.self, from: Data(bytes)) else { throw Problem.malformed("fields") }
        guard (1...64).contains(one.mac.utf8.count) else { throw Problem.malformed("mac") }
        func id() throws -> String { guard let id = one.id, UUID(uuidString: id)?.uuidString == id else { throw Problem.malformed("number") }; return id }
        switch one.what {
        case "text":
            guard let clock = one.clock, !clock.isEmpty, clock.counts.count <= 500, clock.counts.keys.allSatisfy({ (1...64).contains($0.utf8.count) }), let name = one.name else { throw Problem.malformed("text") }
            var version = SyncedVersion(clock: clock, name: name, text: one.text ?? "", side: one.side ?? TextSide())
            version.isInTrash = one.trash ?? false; version.isGone = one.gone ?? false; version.places = one.places ?? []
            guard version.isGone || LibraryName.isSafe(name), version.isGone || one.text != nil || one.pieces != nil else { throw Problem.malformed("text") }
            if version.isGone { version.text = "" }
            self = .head(text: try id(), mac: one.mac, Shelf.Head(version: version, pieces: one.pieces ?? [], side: one.sides ?? []), saved: one.saved ?? 0)
        case "piece":
            guard let number = one.n, (1...100_000).contains(number), let words = one.text else { throw Problem.malformed("piece") }
            self = .piece(text: try id(), mac: one.mac, number: number, words: words)
        case "mac":
            guard let called = one.called else { throw Problem.malformed("mac") }
            self = .card(MacCard(mac: one.mac, called: String(RelayText.sanitized(called).prefix(80)), wrote: one.wrote ?? 0, texts: max(0, one.texts ?? 0), drive: one.drive.map { String(RelayText.sanitized($0).prefix(40)) }))
        case "test": self = .test(mac: one.mac, words: one.text ?? "")
        default: throw Problem.newer
        }
    }
}

/// A place in the library, as it comes from another Mac.
public enum LibraryName {
    public static let endings: Set<String> = ["md", "markdown", "mdown", "txt", "text"]

    /// Never out of the folder, never hidden, never something the app doesn't write.
    public static func isSafe(_ name: String) -> Bool {
        guard (1...1_024).contains(name.utf8.count), !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0 == ":" || $0 == "\\" }) else { return false }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }) else { return false }
        guard let dot = parts.last?.lastIndex(of: ".") else { return false }
        return endings.contains(parts.last![dot...].dropFirst().lowercased())
    }
}
