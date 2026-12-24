import Foundation
import WriterFoundation

/// How much of each Mac's writing has been taken in. `[a: 7, b: 2]` holds
/// everything written on `a` up to its number 7 and on `b` up to its number 2.
public struct SyncClock: Hashable, Sendable, Codable {
    public private(set) var counts: [String: UInt64]
    public init(_ counts: [String: UInt64] = [:]) { self.counts = counts }
    public init(from decoder: any Decoder) throws { counts = try decoder.singleValueContainer().decode([String: UInt64].self) }
    public func encode(to encoder: any Encoder) throws { var one = encoder.singleValueContainer(); try one.encode(counts) }
    public func includes(_ other: SyncClock) -> Bool { other.counts.allSatisfy { counts[$0.key, default: 0] >= $0.value } }
    public func joined(with other: SyncClock) -> SyncClock { SyncClock(counts.merging(other.counts, uniquingKeysWith: max)) }
    public func adding(_ number: UInt64, of name: String) -> SyncClock { var next = self; next.counts[name] = number; return next }
    public var isEmpty: Bool { counts.isEmpty }
    /// A relay's numbers are not trusted, so this can't overflow.
    public var total: UInt64 { counts.values.reduce(0) { $0.addingReportingOverflow($1).overflow ? .max : $0 + $1 } }
}

/// The name under which this Mac numbers what is written on it.
///
/// Two different versions with the same number would hide each other, and words
/// would be lost. That happens when a Mac is put back to a backup or copied to a
/// new one. So the name and the last number it gave are kept together in a file
/// of their own that no backup contains, and the number is on disk before it is used.
public struct SyncWriter: Sendable, Codable, Equatable {
    public let name: String, machine: String
    public private(set) var last: UInt64 = 0
    public init(name: String = Hex.encode(SecureRandom.bytes(8)), machine: String) { self.name = name; self.machine = machine }

    /// `known` is the highest number the texts on this Mac have from this name.
    public func isStillValid(on machine: String, known: UInt64) -> Bool { self.machine == machine && known >= last }
    mutating func next() -> UInt64 { last += 1; return last }
}

/// A text at one moment.
public struct SyncedVersion: Hashable, Sendable, Codable {
    public var clock = SyncClock()
    /// Where the file lies in the library, such as "Essays/On light.md".
    public var name: String
    public var text: String
    public var places: [TextMerge.Place] = []
    public var isInTrash = false
    /// Thirty days in the Trash are over. Nothing is left but this word.
    public var isGone = false
    public var side = TextSide()

    public init(clock: SyncClock = SyncClock(), name: String, text: String, side: TextSide = TextSide()) { self.clock = clock; self.name = name; self.text = text; self.side = side }

    /// The same for the author. Where the caret stands isn't worth a message.
    public func says(the other: SyncedVersion) -> Bool {
        name == other.name && text == other.text && isInTrash == other.isInTrash && isGone == other.isGone && places == other.places && side.isSame(as: other.side)
    }

    /// Tells two versions apart without keeping their words.
    public var digest: String {
        var one = self
        one.side.caret = nil
        let coder = JSONEncoder(); coder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Hex.encode(Digests.sha256((try? coder.encode(one)) ?? Data()).prefix(16))
    }

    /// Brings two versions together. A merge is a result and not a new version:
    /// it takes no number of its own, so devices that have the same versions have
    /// the same text and nothing to tell each other. (Counting merges as versions
    /// makes devices answer each other's merges for ever. The simulation showed it.)
    func joined(with other: SyncedVersion, base: SyncedVersion?) -> SyncedVersion {
        if clock == other.clock {
            var better = isBetter(than: other) ? self : other
            better.side = side.joined(with: other.side).fitting(better.text)
            return better
        }
        if clock.includes(other.clock) { return self }
        if other.clock.includes(clock) { return other }
        // Writing beats deleting: only a text that both sides threw away stays away.
        if isGone != other.isGone { var rest = isGone ? other : self; rest.clock = clock.joined(with: other.clock); return rest }
        let merged = TextMerge.merge(base: base?.text, text, other.text)
        var result = SyncedVersion(clock: clock.joined(with: other.clock),
                                   name: name == other.name || other.name == base?.name ? name : name == base?.name ? other.name : max(name, other.name),
                                   text: merged.text)
        result.places = Set(places + other.places + merged.places).filter { $0.isOpen(in: merged.text) }.sorted { ($0.first, $0.second) < ($1.first, $1.second) }
        result.isInTrash = isInTrash && other.isInTrash
        result.isGone = isGone && other.isGone
        result.side = side.joined(with: other.side).fitting(merged.text)
        return result
    }

    /// Two Macs can merge the same versions from different bases. Neither text lacks
    /// anything, so the shorter one is the better merge: less came back, less is twice.
    private func isBetter(than other: SyncedVersion) -> Bool {
        let mine = text.utf8.count, theirs = other.text.utf8.count
        return mine != theirs ? mine < theirs : (text, name, places.count, isInTrash ? 1 : 0, isGone ? 1 : 0) < (other.text, other.name, other.places.count, other.isInTrash ? 1 : 0, other.isGone ? 1 : 0)
    }

    /// The versions that no other one here has already taken in, in a fixed order.
    static func newest(_ all: [SyncedVersion]) -> [SyncedVersion] {
        var out: [SyncedVersion] = []
        for one in all {
            if let same = out.firstIndex(where: { $0.clock == one.clock }) { out[same] = out[same].joined(with: one, base: nil); continue }
            if out.contains(where: { $0.clock.includes(one.clock) }) { continue }
            out.removeAll { one.clock.includes($0.clock) }
            out.append(one)
        }
        return out.sorted { ($0.text, $0.name) < ($1.text, $1.name) }
    }
}

/// Earlier versions, where a merge finds what both sides began with.
public protocol SyncAncestors: Sendable {
    func keep(_ version: SyncedVersion) async
    /// The newest version that both clocks have taken in.
    func base(of one: SyncClock, _ other: SyncClock) async -> SyncedVersion?
}

/// One text on one device. The words are in the plain file; this is what has to
/// be remembered besides.
public struct SyncedText: Sendable {
    public enum Change: Equatable, Sendable { case nothing, replaced, merged }

    public internal(set) var version: SyncedVersion
    private var isEdited = false

    public init(_ version: SyncedVersion, isEdited: Bool = false) { self.version = version; self.isEdited = isEdited }

    /// The author's change, or another app's change to the file on this device.
    public mutating func edit(_ change: (inout SyncedVersion) -> Void) {
        let before = version
        change(&version)
        guard !version.says(the: before) else { return }
        version.places.removeAll { !$0.isOpen(in: version.text) }; isEdited = true
    }

    /// The version to share. Numbers are given here and not per key.
    public mutating func current(_ writer: inout SyncWriter, _ ancestors: any SyncAncestors) async -> SyncedVersion {
        if isEdited { isEdited = false; version.clock = version.clock.adding(writer.next(), of: writer.name); await ancestors.keep(version) }
        return version
    }

    /// Takes in everything a look at the relays has shown, all of it at once. Call it
    /// while the author rests. The page applies the difference as small edits, so
    /// caret, scroll position and undo stay where they are.
    @discardableResult
    public mutating func take(_ found: [SyncedVersion], _ writer: inout SyncWriter, _ ancestors: any SyncAncestors) async -> Change {
        let mine = await current(&writer, ancestors), newest = SyncedVersion.newest([mine] + found)
        for one in newest where one != mine { await ancestors.keep(one) }
        var next = newest[0]
        for one in newest.dropFirst() { next = next.joined(with: one, base: await ancestors.base(of: next.clock, one.clock)) }
        if next == mine { return .nothing }
        let isOnlySide = next.text == mine.text && next.name == mine.name && next.isInTrash == mine.isInTrash && next.isGone == mine.isGone
        version = next; await ancestors.keep(next)
        return newest.count > 1 ? .merged : isOnlySide && next.clock == mine.clock ? .nothing : .replaced
    }
}
