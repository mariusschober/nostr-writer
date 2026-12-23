/// How one sentence read before, from version to version.
public struct SentencePast: Sendable {
    public struct Wording: Equatable, Sendable {
        public let words: [UInt16]
        /// When it first read like this.
        public var at: Double
    }
    public static let furthest = 400
    /// Newest first; the first one is the sentence as it reads now.
    public private(set) var wordings: [Wording]
    public private(set) var isFinished = false
    private var text: [UInt16], unit: Int, looked = 0

    /// Nil if no sentence stands at that place.
    public init?(of place: Int, in text: [UInt16], now: Double) {
        let units = TextUnit.all(in: text)
        guard let found = units.lastIndex(where: { $0.words.lowerBound <= place && place <= $0.end }) else { return nil }
        self.text = text; unit = found
        wordings = [Wording(words: Array(text[units[found].words]), at: now)]
    }

    /// Where the sentence stands in the text one began with.
    public static func range(of place: Int, in text: [UInt16]) -> Range<Int>? {
        TextUnit.all(in: text).last { $0.words.lowerBound <= place && place <= $0.end }?.words
    }

    /// One version further back. Says whether another wording was found.
    @discardableResult
    public mutating func look(at older: [UInt16], from time: Double) -> Bool {
        guard !isFinished else { return false }
        looked += 1
        defer { if looked >= Self.furthest { isFinished = true } }
        let diff = SentenceDiff(then: older, now: text)
        guard let item = diff.items.first(where: { $0.now == unit }), let then = item.then else { isFinished = true; return false }
        text = older; unit = then
        let words = Array(older[diff.unitsThen[then].words])
        if let known = wordings.firstIndex(where: { $0.words == words }) {
            // Known already: it reads like this since longer ago.
            if known > 0 { wordings[known].at = min(wordings[known].at, time) }
            return false
        }
        wordings.append(Wording(words: words, at: time))
        return true
    }
}
