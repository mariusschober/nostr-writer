import Foundation
import WriterFoundation

/// What one Mac keeps on one relay for one text: a head, and numbered pieces
/// if the text is long. Each is one addressable event, so writing a number again
/// replaces it and nothing piles up. A Mac only ever writes its own shelf, so no
/// Mac and no wrong clock can erase what another one wrote.
public struct Shelf: Sendable {
    public struct Piece: Hashable, Sendable, Codable {
        public let number: Int, digest: String
        init(number: Int, digest: String) { self.number = number; self.digest = digest }
        public init(from decoder: any Decoder) throws {
            var one = try decoder.unkeyedContainer()
            number = try one.decode(Int.self); digest = try one.decode(String.self)
            guard (1...100_000).contains(number), digest.utf8.count == 64 else { throw DecodingError.dataCorruptedError(in: one, debugDescription: "a piece without a name") }
        }
        public func encode(to encoder: any Encoder) throws { var one = encoder.unkeyedContainer(); try one.encode(number); try one.encode(digest) }
    }
    public struct Head: Hashable, Sendable, Codable {
        /// Holds the text itself, or nothing where the text lies in `pieces`.
        public var version: SyncedVersion
        public var pieces: [Piece] = []
        /// What stands beside the text, where it is too long for the head.
        public var side: [Piece] = []
    }
    public struct Delivery: Sendable { public let pieces: [(piece: Piece, text: String)], head: Head }

    /// Counted as the words stand in JSON. Whatever goes out stays below 40,960
    /// bytes with everything around it: more than that a whole family of relays
    /// can't keep, and doesn't say so.
    public struct Size: Sendable, Equatable, Codable {
        public static let limit = 40_960
        public let least: Int, most: Int
        public init(least: Int = 8_192, most: Int = 32_768) { self.least = least; self.most = most }
        /// For a relay that refuses larger ones.
        public var smaller: Size? { most > 8_192 ? Size(least: least / 2, most: most / 2) : nil }
    }

    private let size: Size
    /// What lies under each number, as far as the relay confirmed it.
    private(set) var stored: [Int: String] = [:]
    /// Numbers a head on the relay may still point to.
    private(set) var used: Set<Int> = []
    public init(size: Size = Size(), stored: [Int: String] = [:], used: Set<Int> = []) { self.size = size; self.stored = stored; self.used = used }

    /// New pieces first and under numbers no head points to, the head last. So
    /// whatever gets lost on the way, the relay holds one whole version.
    public func delivery(of version: SyncedVersion) -> Delivery {
        var head = Head(version: version), parts: [String] = [], beside: [String] = []
        if Self.weight(version.text.utf8) + Self.weight(of: head, without: true) > size.most {
            parts = Self.cut(version.text, size); head.version.text = ""
        }
        // The list of pieces needs its room too.
        if Self.weight(of: head, without: true) + parts.count * 80 > size.most, let side = try? Self.coder.encode(Beside(version)) {
            beside = Self.chunks(Array(side), size); head.version.side = TextSide(); head.version.places = []
        }
        guard !parts.isEmpty || !beside.isEmpty else { return Delivery(pieces: [], head: head) }

        let cuts = (parts + beside).map { (digest: Self.digest($0), text: $0) }
        var numbers: [String: Int] = [:], new: [(Piece, String)] = []
        let wanted = Set(cuts.map(\.digest))
        for (number, digest) in stored where wanted.contains(digest) { numbers[digest] = max(number, numbers[digest] ?? 0) }
        // Only now, when every piece that stays has its number, do new ones get theirs.
        var busy = used.union(numbers.values), next = 1
        for cut in cuts where numbers[cut.digest] == nil {
            while busy.contains(next) { next += 1 }
            busy.insert(next); numbers[cut.digest] = next
            new.append((Piece(number: next, digest: cut.digest), cut.text))
        }
        let all = cuts.map { Piece(number: numbers[$0.digest]!, digest: $0.digest) }
        head.pieces = Array(all.prefix(parts.count)); head.side = Array(all.dropFirst(parts.count))
        return Delivery(pieces: new, head: head)
    }

    /// Call it before a head goes out: the answer may get lost, the head may not.
    public mutating func willSend(_ head: Head) { used.formUnion(head.numbers) }
    public mutating func willSend(_ piece: Piece) { stored[piece.number] = nil }
    public mutating func confirm(_ piece: Piece) { stored[piece.number] = piece.digest }
    public mutating func confirm(_ head: Head) { used = head.numbers }

    /// The version a relay holds, or nil while a piece is missing.
    public static func read(_ head: Head, piece: (Int) -> String?) -> SyncedVersion? {
        func whole(_ parts: [Piece]) -> String? {
            var out = ""
            for part in parts {
                guard let text = piece(part.number), digest(text) == part.digest else { return nil }
                out += text
            }
            return out
        }
        var version = head.version
        if !head.pieces.isEmpty { guard let text = whole(head.pieces) else { return nil }; version.text = text }
        if !head.side.isEmpty {
            guard let text = whole(head.side), let beside = try? JSONDecoder().decode(Beside.self, from: Data(text.utf8)) else { return nil }
            version.side = beside.side; version.places = beside.places
        }
        return version
    }

    private struct Beside: Codable {
        var side: TextSide, places: [TextMerge.Place]
        init(_ version: SyncedVersion) { side = version.side; places = version.places }
    }

    // MARK: Cutting

    /// Cuts where the words themselves say so, not at fixed lengths. A changed
    /// sentence changes its own piece and leaves the others as they are.
    static func cut(_ text: String, _ size: Size) -> [String] {
        var out: [String] = [], piece: [UInt8] = [], heavy = 0
        func close() { if !piece.isEmpty { out.append(String(decoding: piece, as: UTF8.self)); piece = []; heavy = 0 } }
        for sentence in TextMerge.sentenceBytes(text) {
            let weight = weight(sentence)
            if heavy + weight > size.most { close() }
            if weight > size.most {
                let parts = chunks(sentence, size)
                out += parts.dropLast(); piece = Array((parts.last ?? "").utf8); heavy = Self.weight(piece)
            } else { piece += sentence; heavy += weight }
            if heavy >= size.least, Digests.sha256(sentence)[0] % 64 == 0 { close() }
        }
        close()
        return out
    }

    /// Pieces of the largest size, never through the middle of a character.
    private static func chunks(_ bytes: [UInt8], _ size: Size) -> [String] {
        var out: [String] = [], start = 0
        while start < bytes.count {
            var end = start, heavy = 0
            while end < bytes.count { heavy += weight(bytes[end]); if heavy > size.most { break }; end += 1 }
            if end < bytes.count { while bytes[end] & 0xC0 == 0x80 { end -= 1 } }
            out.append(String(decoding: bytes[start..<end], as: UTF8.self)); start = end
        }
        return out
    }

    private static func weight(_ byte: UInt8) -> Int { switch byte { case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D: 2; case 0..<0x20, 0x7F: 6; default: 1 } }
    static func weight(_ bytes: some Sequence<UInt8>) -> Int { bytes.reduce(0) { $0 + weight($1) } }
    private static func weight(of head: Head, without text: Bool) -> Int {
        var head = head
        if text { head.version.text = "" }
        return ((try? coder.encode(head).count) ?? Int.max / 2) + 200
    }

    static let coder: JSONEncoder = { let one = JSONEncoder(); one.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return one }()
    static func digest(_ text: String) -> String { Hex.encode(Digests.sha256(Data(text.utf8))) }
}

extension Shelf.Head { var numbers: Set<Int> { Set((pieces + side).map(\.number)) } }
