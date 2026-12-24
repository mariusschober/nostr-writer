import Foundation

/// Which bytes of the text were typed directly since a focus session began.
///
/// Only typing adds to it. Pasting, restoring or duplicating never does, and
/// undo brings back exactly the marks an earlier state had, so deleting and
/// restoring a word can't count it twice. This counts progress towards a goal
/// the author chose; it says nothing about who wrote the text.
public struct FreshWords: Sendable, Equatable {
    /// Sorted, separate byte ranges.
    public private(set) var ranges: [Range<Int>] = []
    private var states: [UInt64: [Range<Int>]] = [:]
    private var order: [UInt64] = []
    private static let rememberedStates = 4_000

    /// The text as it stands when the session begins: nothing in it is fresh.
    /// `name` is that of `TextFacts`.
    public init(startingAt name: UInt64) { remember(name) }

    public mutating func apply(_ receipt: MutationReceipt, resultingIn name: UInt64) {
        let category = receipt.command.origin.category
        apply(range: receipt.command.range.lowerBound..<receipt.command.range.upperBound, deleted: receipt.deleted, inserted: receipt.inserted,
              isTyped: category == .directNativeInput || category == .nativeIMECommit,
              isReversal: category == .undo || category == .redo, resultingIn: name)
    }

    public mutating func apply(range: Range<Int>, deleted: Data, inserted: Data, isTyped: Bool, isReversal: Bool, resultingIn name: UInt64) {
        if isReversal, let earlier = states[name] { ranges = earlier; return }
        // An input method can report the whole text as replaced; only what
        // really differs counts as new.
        let old = [UInt8](deleted), new = [UInt8](inserted), shorter = min(old.count, new.count)
        var head = 0
        while head < shorter, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let from = range.lowerBound + head, to = range.upperBound - tail
        let added = new.count - head - tail, shift = added - (to - from)
        var next: [Range<Int>] = []
        func add(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            if let last = next.last, last.upperBound == range.lowerBound { next[next.count - 1] = last.lowerBound..<range.upperBound } else { next.append(range) }
        }
        for range in ranges where range.lowerBound < from { add(range.lowerBound..<min(range.upperBound, from)) }
        if isTyped { add(from..<(from + added)) }
        for range in ranges where range.upperBound > to { add((max(range.lowerBound, to) + shift)..<(range.upperBound + shift)) }
        ranges = next
        remember(name)
    }

    private mutating func remember(_ name: UInt64) {
        if states.updateValue(ranges, forKey: name) == nil { order.append(name) }
        if order.count > Self.rememberedStates {
            for old in order.prefix(Self.rememberedStates / 4) { states[old] = nil }
            order.removeFirst(Self.rememberedStates / 4)
        }
    }

    /// The same number as for all words of the text, from only the paragraphs in
    /// which something was typed.
    public func count(in facts: TextFacts, read: (Range<Int>) -> [UInt16]) -> Int { Self.count(ranges, in: lines(of: facts, read: read)) }

    /// What `count` needs, taken from the page in one moment, so that the counting can happen elsewhere.
    public func lines(of facts: TextFacts, read: (Range<Int>) -> [UInt16]) -> [Line] { facts.parts(holding: ranges).map { Line(byte: $0.byte, text: read($0.range)) } }
    public struct Line: Sendable { let byte: Int, text: [UInt16] }
    public static func count(_ ranges: [Range<Int>], in lines: [Line]) -> Int { count(ranges, of: lines.flatMap { TextFacts.wordRanges(in: $0.text, at: $0.byte) }) }

    /// How many of the given words, as byte ranges in reading order, were typed whole.
    public func count(of words: [Range<Int>]) -> Int { Self.count(ranges, of: words) }
    private static func count(_ ranges: [Range<Int>], of words: [Range<Int>]) -> Int {
        var index = 0, total = 0
        for word in words where !word.isEmpty {
            while index < ranges.count, ranges[index].upperBound <= word.lowerBound { index += 1 }
            guard index < ranges.count else { break }
            if ranges[index].lowerBound <= word.lowerBound, ranges[index].upperBound >= word.upperBound { total += 1 }
        }
        return total
    }
}
