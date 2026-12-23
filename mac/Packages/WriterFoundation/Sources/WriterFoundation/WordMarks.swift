import Foundation

/// The words worth weighing in one language. See `Resources/Words`.
public struct WordList: Decodable, Sendable {
    public struct Filler: Decodable, Sendable {
        public enum Place: String, Decodable, Sendable { case start, inside }
        public var word: String
        /// Neighbours with which the word carries meaning.
        public var unless_before: [String]?, unless_after: [String]?
        public var at: Place?
    }
    public let language: String
    public let fillers: [Filler]
    /// The long form and the short one, which may be empty.
    public let phrases: [[String]]
    /// Words too common to be called repeated.
    public let plain: [String]
}

/// A word or some words the author may want to weigh. The app points; what
/// becomes of it is the author's to say.
public struct WordMark: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case empty
        /// The short form, or nil if it only fits after a change the app won't make.
        case long(String), twice, again(Int), spelling([String])
    }
    public let kind: Kind
    /// UTF-16 in the text.
    public let range: Range<Int>
    /// The other places of a word that comes again and again.
    public var others: [Range<Int>] = []
    /// The sentence it stands in.
    public let sentence: Range<Int>
    /// What Return does. Without it, the caret goes behind the word.
    public let move: TextMove?

    public var note: String {
        switch kind {
        case .empty, .long(""): "The sentence stands without it."
        case .long(let short): "“\(short)” says the same."
        case .twice: "It stands here twice."
        case .again(let count):
            (count == 3 ? "Three times" : SentenceDiff.inWords(count).prefix(1).uppercased() + SentenceDiff.inWords(count).dropFirst() + " times") + " in four sentences."
        case .spelling(let guesses): "Not in the dictionary." + (guesses.first.map { " Perhaps “\($0)”." } ?? "")
        }
    }
    /// The button for Return, if it does something to the text.
    public var offer: String? {
        guard move != nil else { return nil }
        if case .long(let short) = kind, !short.isEmpty { return "Say “\(short)”" }
        return "Remove"
    }

    public init(kind: Kind, range: Range<Int>, others: [Range<Int>] = [], sentence: Range<Int>, move: TextMove? = nil) {
        (self.kind, self.range, self.others, self.sentence, self.move) = (kind, range, others, sentence, move)
    }
}

/// The stem of a word and whether it carries meaning: a noun, verb, adjective or adverb.
public struct WordStem: Sendable {
    public let stem: String, hasMeaning: Bool
    public init(stem: String, hasMeaning: Bool) { (self.stem, self.hasMeaning) = (stem, hasMeaning) }
}

extension TextMoves {
    private struct Token {
        let range: Range<Int>
        /// In small letters, with a straight apostrophe.
        let word: String
        let sentence: Int
        let isFirst: Bool
        /// In a quotation, in code, in an address: not the author's to weigh.
        let isLeftOut: Bool
        var isWord: Bool { word.unicodeScalars.first.map { $0.value > 127 ? $0.properties.isAlphabetic : CharacterSet.alphanumerics.contains($0) } ?? false }
    }

    /// Everything worth weighing, in the order of the text.
    /// - Parameters:
    ///   - lists: by language, such as "en"
    ///   - language: of one paragraph
    ///   - stems: for the words of one paragraph, in their order
    ///   - isLeftOut: passages that were marked as quotations
    public func wordMarks(lists: [String: WordList], language: (String) -> String?, stems: ([String], String?) -> [WordStem], isLeftOut: (Range<Int>) -> Bool = { _ in false }) -> [WordMark] {
        struct Heard { let stem: String, word: String, range: Range<Int>, sentence: Int, ofText: Range<Int> }
        var marks: [WordMark] = [], heard: [Heard] = [], sentences = 0
        func weigh() {
            marks += Self.repeated(heard.map { ($0.stem, $0.range, $0.sentence, $0.ofText) })
            heard = []
        }
        for line in lines {
            if case .heading = line.mark.kind { weigh(); continue }
            guard !line.isCode, line.mark.kind != .quote, !line.isEmpty else { continue }
            let row = letters(line), ranges = Sentences.ranges(in: row, from: words(line) - line.start).map { ($0.lowerBound + line.start)..<($0.upperBound + line.start) }
            let said = Self.string(row[(words(line) - line.start)...]), tongue = language(said), list = tongue.flatMap { lists[$0] }
            let tokens = tokens(of: line, in: ranges, from: sentences, isLeftOut)
            func sentence(_ token: Token) -> Range<Int> { ranges[token.sentence - sentences] }
            var taken = Set<Int>()

            for (place, token) in tokens.enumerated().dropFirst() where token.isWord && !token.isLeftOut && token.word == tokens[place - 1].word && isBlank(tokens[place - 1].range.upperBound..<token.range.lowerBound) {
                guard token.word.first?.isNumber != true, token.range.lowerBound > tokens[place - 1].range.upperBound else { continue }
                taken.insert(place)
                marks.append(WordMark(kind: .twice, range: token.range, sentence: sentence(token), move: TextMove(range: tokens[place - 1].range.upperBound..<token.range.upperBound, replacement: "",
                    selection: tokens[place - 1].range.upperBound..<tokens[place - 1].range.upperBound, name: "Remove Word", cause: .formatting)))
            }
            let found = tokens.contains { $0.isWord && !$0.isLeftOut } ? stems(tokens.filter(\.isWord).map { Self.string(text[$0.range]) }, tongue) : []
            var byToken: [Int: WordStem] = [:]
            for (stem, place) in zip(found, tokens.indices.filter { tokens[$0].isWord }) { byToken[place] = stem }

            if let list {
                for (first, end, kind) in Self.known(tokens, list, byToken) where !(first..<end).contains(where: taken.contains) {
                    taken.formUnion(first..<end)
                    let range = tokens[first].range.lowerBound..<tokens[end - 1].range.upperBound, isFirst = tokens[first].isFirst
                    var move: TextMove?
                    switch kind {
                    case .long(let short) where !short.isEmpty:
                        // A word that stands here in another form can't be exchanged by itself.
                        if end - first > 1 || list.phrases.contains(where: { $0.count == 2 && Self.plain($0[0]) == tokens[first].word }) { move = replacing(range, with: short) }
                    default: move = removing(range, isFirst: isFirst, previous: first > 0 ? tokens[first - 1] : nil, next: end < tokens.count ? tokens[end] : nil, isEnglish: tongue == "en")
                    }
                    marks.append(WordMark(kind: kind, range: range, sentence: sentence(tokens[first]), move: move))
                }
                let plain = Set(list.plain.map(Self.plain))
                for (place, stem) in byToken where stem.hasMeaning && !tokens[place].isLeftOut && !taken.contains(place) && tokens[place].range.count >= 4 && !plain.contains(tokens[place].word) && !plain.contains(Self.plain(stem.stem)) {
                    heard.append(Heard(stem: Self.plain(stem.stem), word: tokens[place].word, range: tokens[place].range, sentence: tokens[place].sentence, ofText: sentence(tokens[place])))
                }
            }
            sentences += ranges.count
        }
        weigh()
        return marks.sorted { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }
    }

    /// The words the checker of this Mac may look at: nothing from code, addresses or quotations.
    public func isOpenToChecking(_ range: Range<Int>) -> Bool {
        let line = lines[index(at: range.lowerBound)]
        return !line.isCode && line.mark.kind != .quote && range.lowerBound >= words(line) && !(inert(line) + quoted(line)).contains { $0.overlaps(range) }
    }

    // MARK: Reading

    private static func plain(_ word: String) -> String { word.lowercased().replacingOccurrences(of: "’", with: "'") }

    private func tokens(of line: Line, in ranges: [Range<Int>], from number: Int, _ isLeftOut: (Range<Int>) -> Bool) -> [Token] {
        let off = inert(line) + quoted(line)
        var out: [Token] = [], place = words(line)
        for (index, sentence) in ranges.enumerated() {
            var isFirst = true
            for piece in WordRow.pieces(in: Letters(text[max(place, sentence.lowerBound)..<sentence.upperBound])) {
                let range = place..<(place + piece.count)
                place = range.upperBound
                guard !Self.isSpace(piece.first!) else { continue }
                let isWord = WordRow.isLetter(piece.first!)
                out.append(Token(range: range, word: Self.plain(Self.string(piece)), sentence: number + index, isFirst: isFirst && isWord, isLeftOut: off.contains { $0.overlaps(range) } || isLeftOut(range)))
                if isWord { isFirst = false }
            }
        }
        return out
    }

    /// Words between quotation marks belong to somebody else.
    private func quoted(_ line: Line) -> [Range<Int>] {
        let ends: [UInt16: [UInt16]] = [0x201C: [0x201D], 0x201E: [0x201C, 0x201D], 0xAB: [0xBB], 0xBB: [0xAB], 0x22: [0x22]]
        var found: [Range<Int>] = [], at = words(line)
        while at < line.end {
            if let close = ends[text[at]], let end = text[(at + 1)..<line.end].firstIndex(where: close.contains) { found.append(at..<(end + 1)); at = end + 1 } else { at += 1 }
        }
        return found
    }

    /// Empty words and long ways round, the longest first.
    private static func known(_ tokens: [Token], _ list: WordList, _ stems: [Int: WordStem]) -> [(Int, Int, WordMark.Kind)] {
        struct Entry { let row: [String], kind: WordMark.Kind, filler: WordList.Filler? }
        func row(_ words: String) -> [String] { WordRow.pieces(in: Array(plain(words).utf16)).filter { !TextUnit.isBlank($0.first!) }.map { string($0) } }
        let entries = (list.phrases.compactMap { $0.count == 2 ? Entry(row: row($0[0]), kind: .long($0[1]), filler: nil) : nil }
            + list.fillers.map { Entry(row: row($0.word), kind: .empty, filler: $0) }).sorted { $0.row.count > $1.row.count }
        var byFirst: [String: [Entry]] = [:]
        for entry in entries { if let first = entry.row.first { byFirst[first, default: []].append(entry) } }
        var out: [(Int, Int, WordMark.Kind)] = [], place = 0
        while place < tokens.count {
            func fits(_ entry: Entry) -> Bool {
                let end = place + entry.row.count
                guard end <= tokens.count, !tokens[place..<end].contains(where: \.isLeftOut), tokens[end - 1].sentence == tokens[place].sentence else { return false }
                guard entry.row.count == 1 || zip(entry.row, tokens[place..<end]).allSatisfy({ $0 == $1.word }) else { return false }
                guard let filler = entry.filler else { return true }
                if filler.at == .start, !tokens[place].isFirst { return false }
                if filler.at == .inside, tokens[place].isFirst { return false }
                if end < tokens.count, filler.unless_before?.contains(where: { plain($0) == tokens[end].word }) == true { return false }
                if place > 0, tokens[place - 1].sentence == tokens[place].sentence, filler.unless_after?.contains(where: { plain($0) == tokens[place - 1].word }) == true { return false }
                return true
            }
            var found = byFirst[tokens[place].word]?.first(where: fits)
            if found == nil, let stem = stems[place].map({ plain($0.stem) }) { found = byFirst[stem]?.first { $0.row.count == 1 && $0.filler == nil && fits($0) } }
            if let found { out.append((place, place + found.row.count, found.kind)); place += found.row.count } else { place += 1 }
        }
        return out
    }

    /// Three times or more in four sentences in a row.
    private static func repeated(_ heard: [(stem: String, range: Range<Int>, sentence: Int, ofText: Range<Int>)]) -> [WordMark] {
        var marks: [WordMark] = []
        for (_, unsorted) in Dictionary(grouping: heard, by: \.stem) where unsorted.count >= 3 {
            let places = unsorted.sorted { $0.range.lowerBound < $1.range.lowerBound }
            var at = 0
            while at < places.count {
                var end = at
                while end < places.count, places[end].sentence - places[at].sentence < 4 { end += 1 }
                guard end - at >= 3 else { at += 1; continue }
                marks.append(WordMark(kind: .again(end - at), range: places[at].range, others: places[(at + 1)..<end].map(\.range), sentence: places[at].ofText))
                at = end
            }
        }
        return marks
    }

    // MARK: Taking out

    private func replacing(_ range: Range<Int>, with short: String) -> TextMove {
        let first = Self.string(text[range]).first
        let words = first?.isUppercase == true ? short.prefix(1).uppercased() + short.dropFirst() : short
        let end = range.lowerBound + words.utf16.count
        return TextMove(range: range, replacement: words, selection: end..<end, name: "Say It Shorter", cause: .formatting)
    }

    /// Without the word the sentence is still written cleanly.
    private func removing(_ range: Range<Int>, isFirst: Bool, previous: Token?, next: Token?, isEnglish: Bool) -> TextMove {
        let line = lines[index(at: range.lowerBound)]
        var start = range.lowerBound, end = range.upperBound, new = ""
        let isClosed = previous?.word == "," && previous!.range.upperBound <= start
        let ends: Set<String> = [".", "!", "?", "…", ":", ";", ")"]
        // Two commas around it, or one before the end of the sentence, were there for it.
        if isClosed, next.map({ $0.word == "," || ends.contains($0.word) }) ?? true {
            start = previous!.range.lowerBound
            if next?.word == "," { end = next!.range.upperBound }
        } else if isFirst, next?.word == "," { end = next!.range.upperBound }
        let hasSpaceBefore = start > words(line) && Self.isSpace(text[start - 1]), hasSpaceBehind = end < line.end && Self.isSpace(text[end])
        if hasSpaceBehind, hasSpaceBefore || isFirst { while end < line.end, Self.isSpace(text[end]) { end += 1 } }
        else if hasSpaceBefore, !hasSpaceBehind { while start > words(line), Self.isSpace(text[start - 1]) { start -= 1 } }
        if isFirst, end < line.end, let word = Self.string(text[end..<line.end]).first, word.isLowercase {
            new = word.uppercased(); end += String(word).utf16.count
        } else if isEnglish, let article = previous, article.word == "a" || article.word == "an", let next, next.isWord {
            // "an extremely big dog" is a big dog.
            let written = Self.string(text[article.range]), wanted = Self.isSpokenWithVowel(next.word) ? "an" : "a"
            if wanted != article.word { new = (written.first!.isUppercase ? "A" : "a") + wanted.dropFirst() + " "; start = article.range.lowerBound }
        }
        let caret = start + (isFirst ? 0 : new.utf16.count)
        return TextMove(range: start..<end, replacement: new, selection: caret..<caret, name: "Remove Word", cause: .formatting)
    }

    private static func isSpokenWithVowel(_ word: String) -> Bool {
        if ["hour", "honest", "honour", "honor", "heir"].contains(where: word.hasPrefix) { return true }
        if ["uni", "use", "usu", "eu", "one", "once", "ubiq", "uto"].contains(where: word.hasPrefix), !["unin", "unim"].contains(where: word.hasPrefix) { return false }
        return word.first.map { "aeiou".contains($0) } ?? false
    }
}
