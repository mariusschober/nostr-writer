/// How long the sentences are, and which of them ask for breath.
public struct Rhythm: Equatable, Sendable {
    public struct Sentence: Equatable, Sendable {
        /// UTF-16, without the spaces behind it.
        public let range: Range<Int>
        public let words: Int
        /// Which part of the text it belongs to; a heading begins a new one.
        public let section: Int
        public var isLong: Bool { words >= Rhythm.long }
    }

    public struct Mark: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// The place among the long ones of its section, 0 for the longest, and what the others have on average.
            case long(rank: Int, others: Int)
            case alike(from: Int, to: Int)
            /// Nothing to point at.
            case calm
        }
        public let kind: Kind
        /// Which sentences, by their place in `sentences`.
        public let sentences: Range<Int>
        public let title: String, note: String
    }

    /// Nobody reads more in one breath.
    public static let long = 36
    public let sentences: [Sentence]
    public private(set) var marks: [Mark] = []

    /// - Parameter isLeftOut: code and hidden words, which nobody hears.
    public init(_ text: [UInt16], isLeftOut: (Range<Int>) -> Bool = { _ in false }) {
        var found: [Sentence] = [], section = 0, inFence = false
        for unit in TextUnit.all(in: text) {
            let row = Array(text[unit.words])
            if row.starts(with: [96, 96, 96]) || row.starts(with: [126, 126, 126]) { inFence.toggle(); continue }
            if case .heading = LineMark(row).kind { section += 1; continue }
            guard !inFence, !isLeftOut(unit.words) else { continue }
            let start = unit.words.lowerBound + LineMark(row).length, words = WordRow.words(in: Array(text[start..<max(start, unit.words.upperBound)])).count
            if words > 0 { found.append(Sentence(range: start..<unit.words.upperBound, words: words, section: section)) }
        }
        sentences = found
        marks = Self.marks(for: found)
    }

    private static func marks(for all: [Sentence]) -> [Mark] {
        guard !all.isEmpty else { return [] }
        var marks: [Mark] = []
        for (_, places) in Dictionary(grouping: all.indices, by: { all[$0].section }) {
            let ranked = places.filter { all[$0].isLong }.sorted { (all[$1].words, $0) < (all[$0].words, $1) }
            let rest = places.filter { !all[$0].isLong }, others = rest.isEmpty ? 0 : Int((Double(rest.reduce(0) { $0 + all[$1].words }) / Double(rest.count)).rounded())
            for (rank, place) in ranked.enumerated() {
                var note = "Read it aloud, and trust your breath."
                if others > 0 { note = "The others have \(others) on average. " + note }
                if rank == 0, places.count > 1 { note = "The longest sentence here. " + note }
                marks.append(Mark(kind: .long(rank: rank, others: others), sentences: place..<(place + 1), title: "\(all[place].words) words", note: note))
            }
        }
        var start = 0
        while start < all.count {
            var end = start + 1
            while end < all.count, all[end].section == all[start].section, abs(all[end].words - all[start].words) <= 1 { end += 1 }
            let row = all[start..<end].map(\.words)
            if end - start >= 5, row.min()! > 4 {
                let count = SentenceDiff.inWords(end - start), (low, high) = (row.min()!, row.max()!)
                let Count = count.prefix(1).uppercased() + count.dropFirst()
                marks.append(Mark(kind: .alike(from: low, to: high), sentences: start..<end, title: "\(Count) alike",
                                  note: "\(Count) sentences in a row have \(low == high ? "\(low)" : "\(low) to \(high)") words. If it sounds like marching, break step."))
                start = end
            } else { start += 1 }
        }
        marks.sort { ($0.sentences.lowerBound, $0.sentences.count) < ($1.sentences.lowerBound, $1.sentences.count) }
        if marks.isEmpty, let place = all.indices.max(by: { (all[$0].words, $1) < (all[$1].words, $0) }) {
            marks = [Mark(kind: .calm, sentences: place..<(place + 1), title: all[place].words == 1 ? "1 word" : "\(all[place].words) words", note: "The longest sentence here. Nothing runs out of breath.")]
        }
        return marks
    }
}
