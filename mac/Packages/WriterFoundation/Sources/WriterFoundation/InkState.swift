import Foundation

/// Which sentences are wet. What is being written is fresh ink; once the
/// sentence is finished or left behind, it dries. All times are seconds on one
/// rising clock, all places are UTF-16.
public struct InkState: Equatable, Sendable {
    public static let dries = 0.9, waits = 0.6

    public struct Drop: Equatable, Sendable { public var range: Range<Int>; public let since: Double }

    public private(set) var wet: Range<Int>?
    public private(set) var drying: [Drop] = []
    private var lastChange = 0.0, isFinished = false

    public init() {}

    /// The text changed: everything behind it moves along.
    public mutating func edited(_ span: EditSpan) {
        let delta = span.newEnd - span.oldEnd
        func moved(_ range: Range<Int>) -> Range<Int>? {
            if range.upperBound <= span.start { return range }
            if range.lowerBound >= span.oldEnd { return (range.lowerBound + delta)..<(range.upperBound + delta) }
            let lower = min(range.lowerBound, span.start), upper = max(range.upperBound, span.oldEnd) + delta
            return lower < upper ? lower..<upper : nil
        }
        wet = wet.flatMap(moved)
        drying = drying.compactMap { drop in moved(drop.range).map { Drop(range: $0, since: drop.since) } }
    }

    /// The author changed a sentence.
    /// - Parameter ending: whether it is finished, and whether a space follows.
    public mutating func changed(_ sentence: Range<Int>, ending: (isFinished: Bool, hasSpace: Bool), at now: Double) {
        if let wet, wet.lowerBound != sentence.lowerBound { dry(at: now) }
        drying.removeAll { $0.range.overlaps(sentence) }
        wet = sentence; lastChange = now; isFinished = ending.isFinished
        if ending.isFinished && ending.hasSpace { dry(at: now) }
    }

    /// The caret stands in this sentence now, or in none.
    public mutating func visits(_ sentence: Range<Int>?, at now: Double) {
        if let wet, wet.lowerBound != sentence?.lowerBound { dry(at: now) }
    }

    /// Everything that is over by now.
    public mutating func passes(at now: Double) {
        if wet != nil, isFinished, now >= lastChange + Self.waits { dry(at: now) }
        drying.removeAll { now >= $0.since + Self.dries }
    }

    /// Nothing is wet, as in a text that was just opened.
    public mutating func dryAtOnce() { wet = nil; drying = [] }

    private mutating func dry(at now: Double) {
        guard let range = wet else { return }
        wet = nil
        if !range.isEmpty { drying.append(Drop(range: range, since: now)) }
    }

    public var isDrying: Bool { !drying.isEmpty }
    /// When a finished sentence begins to dry although nothing more is typed.
    public var due: Double? { wet != nil && isFinished ? lastChange + Self.waits : nil }

    /// 1 is fresh ink, 0 is dry.
    public func wetness(at place: Int, now: Double) -> Double {
        if wet?.contains(place) == true { return 1 }
        guard let drop = drying.last(where: { $0.range.contains(place) }) else { return 0 }
        return 1 - Self.curve(min(1, max(0, (now - drop.since) / Self.dries)))
    }

    /// The timing curve (.3, 0, .4, 1).
    static func curve(_ x: Double) -> Double {
        guard x > 0, x < 1 else { return x <= 0 ? 0 : 1 }
        func at(_ t: Double, _ a: Double, _ b: Double) -> Double { let u = 1 - t; return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t }
        var low = 0.0, high = 1.0
        for _ in 0..<24 { let t = (low + high) / 2; if at(t, 0.3, 0.4) < x { low = t } else { high = t } }
        return at((low + high) / 2, 0, 1)
    }
}
