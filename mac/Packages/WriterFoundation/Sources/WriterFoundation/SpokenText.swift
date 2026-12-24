/// What is read aloud: the sentences, without signs, addresses, code and hidden passages.
public enum SpokenText {
    public struct Sentence: Equatable, Sendable {
        /// In the text, without the spaces behind it.
        public let range: Range<Int>
        public let words: String, paragraph: String
        public let isHeading: Bool, isLast: Bool
    }

    public static func sentences(of text: [UInt16], in range: Range<Int>) -> [Sentence] {
        let moves = TextMoves(text, selection: 0..<0)
        var out: [Sentence] = []
        for line in moves.lines where !line.isCode && !line.isEmpty && line.end > range.lowerBound && line.start < range.upperBound {
            let row = Array(text[line.start..<line.end]), from = moves.words(line) - line.start
            let silent = moves.inert(line)
            func said(_ part: Range<Int>) -> String {
                var words: [UInt16] = [], place = part.lowerBound
                while place < part.upperBound {
                    if let off = silent.first(where: { $0.contains(place) }) { place = min(off.upperBound, part.upperBound); continue }
                    // The signs of emphasis and links.
                    if ![42, 95, 96, 126, 91, 93, 92].contains(text[place]) { words.append(text[place]) } else if text[place] == 95, words.last.map(WordRow.isLetter) == true, place + 1 < part.upperBound, WordRow.isLetter(text[place + 1]) { words.append(95) }
                    place += 1
                }
                return String(decoding: words, as: UTF16.self)
            }
            var isHeading = false
            if case .heading = line.mark.kind { isHeading = true }
            let paragraph = said(moves.words(line)..<line.end)
            let first = out.count
            for one in Sentences.ranges(in: row, from: from) {
                var part = (one.lowerBound + line.start)..<(one.upperBound + line.start)
                if range.count < text.count { part = part.clamped(to: range) }
                while !part.isEmpty, TextUnit.isBlank(text[part.upperBound - 1]) { part = part.lowerBound..<(part.upperBound - 1) }
                let words = said(part)
                guard !part.isEmpty, words.utf16.contains(where: WordRow.isLetter) else { continue }
                out.append(Sentence(range: part, words: words, paragraph: paragraph, isHeading: isHeading, isLast: false))
            }
            if out.count > first { let last = out.removeLast(); out.append(Sentence(range: last.range, words: last.words, paragraph: last.paragraph, isHeading: isHeading, isLast: true)) }
        }
        return out
    }
}
