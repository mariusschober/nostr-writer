import AppKit
import NaturalLanguage
import WriterFoundation

/// One place a lens points at.
struct LensMark: Equatable {
    enum Kind: Equatable { case long, alike, calm, word(WordMark.Kind), source(SourceMark) }
    let kind: Kind
    var range: Range<Int>
    var others: [Range<Int>] = []
    let title: String, text: String
    var move: TextMove?
    var offer: String?
    /// Nil if it can't be let be.
    var meant: Meant?

    func isSame(as other: LensMark) -> Bool { range.lowerBound == other.range.lowerBound && title == other.title }

    /// After a change of the text. Nil if the change touched it.
    func moved(by span: EditSpan) -> LensMark? {
        guard range.upperBound <= span.start || range.lowerBound >= span.oldEnd, let new = span.moves(range) else { return nil }
        var one = self
        one.range = new; one.others = others.compactMap(span.moves)
        if let move {
            guard move.range.upperBound <= span.start || move.range.lowerBound >= span.oldEnd else { return nil }
            one.move = move.shifted(by: new.lowerBound - range.lowerBound)
        }
        return one
    }
}

/// Works out what a lens points at, away from the main thread.
enum LensWork {
    struct Found: Sendable { var rhythm: Rhythm?; var words: [WordMark] = [] }

    static let lists: [String: WordList] = {
        guard let folder = Bundle.main.resourceURL?.appending(path: "Words") else { return [:] }
        return read(folder)
    }()
    static func read(_ folder: URL) -> [String: WordList] {
        Dictionary(uniqueKeysWithValues: ["en", "de", "fr", "es"].compactMap { name in
            (try? JSONDecoder().decode(WordList.self, from: Data(contentsOf: folder.appending(path: "\(name).json")))).map { (name, $0) }
        })
    }

    static func rhythm(_ letters: [UInt16]) -> [LensMark] {
        let rhythm = Rhythm(letters)
        return rhythm.marks.map { mark in
            let first = rhythm.sentences[mark.sentences.lowerBound].range, last = rhythm.sentences[mark.sentences.upperBound - 1].range
            let kind: LensMark.Kind = switch mark.kind { case .long: .long; case .alike: .alike; case .calm: .calm }
            let range = first.lowerBound..<last.upperBound
            return LensMark(kind: kind, range: trimmed(range, letters), title: mark.title, text: mark.note, meant: kind == .calm ? nil : Meant(lens: "rhythm", sentence: letters[range]))
        }
    }

    static func trimmed(_ range: Range<Int>, _ letters: [UInt16]) -> Range<Int> {
        var end = range.upperBound
        while end > range.lowerBound, [32, 9, 10, 13, 0xA0].contains(letters[end - 1]) { end -= 1 }
        return range.lowerBound..<end
    }

    /// - Parameter offset: where these lines begin in the text
    static func words(_ letters: [UInt16], offset: Int, startsInCode: Bool, lists: [String: WordList], isQuotation: (Range<Int>) -> Bool) -> [LensMark] {
        let moves = TextMoves(letters, selection: 0..<0, startsInCode: startsInCode, isBeginning: offset == 0)
        func shifted(_ range: Range<Int>) -> Range<Int> { (range.lowerBound + offset)..<(range.upperBound + offset) }
        let found = moves.wordMarks(lists: lists, language: language, stems: stems) { isQuotation(shifted($0)) }
        return found.map { mark in
            let word = String(decoding: letters[mark.range], as: UTF16.self)
            return LensMark(kind: .word(mark.kind), range: shifted(mark.range), others: mark.others.map(shifted), title: word, text: mark.note, move: mark.move?.shifted(by: offset), offer: mark.offer,
                            meant: Meant(lens: "words", sentence: letters[mark.sentence], word: word.lowercased()))
        }
    }

    static func language(_ words: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words)
        guard let (found, share) = recognizer.languageHypotheses(withMaximum: 1).first, share > 0.5 else { return nil }
        return found.rawValue
    }

    /// Whether a word carries meaning, and the form it has in a dictionary.
    static func stems(_ words: [String], _ language: String?) -> [WordStem] {
        let text = words.joined(separator: " "), tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        tagger.string = text
        if let language { tagger.setLanguage(NLLanguage(language), range: text.startIndex..<text.endIndex) }
        var place = text.startIndex
        return words.map { word in
            defer { place = text.index(place, offsetBy: word.count + 1, limitedBy: text.endIndex) ?? text.endIndex }
            let kind = tagger.tag(at: place, unit: .word, scheme: .lexicalClass).0, lemma = tagger.tag(at: place, unit: .word, scheme: .lemma).0?.rawValue
            return WordStem(stem: lemma?.isEmpty == false ? lemma! : word.lowercased(), hasMeaning: [.noun, .verb, .adjective, .adverb].contains(kind))
        }
    }

    /// What the dictionary of this Mac doesn't know.
    @MainActor
    static func spelling(_ letters: [UInt16], offset: Int, startsInCode: Bool, isQuotation: (Range<Int>) -> Bool) -> [LensMark] {
        let checker = NSSpellChecker.shared, moves = TextMoves(letters, selection: 0..<0, startsInCode: startsInCode, isBeginning: offset == 0)
        var out: [LensMark] = []
        for unit in TextUnit.all(in: letters) {
            let sentence = String(decoding: letters[unit.words], as: UTF16.self), language = language(sentence).flatMap { code in checker.availableLanguages.first { $0 == code } ?? checker.availableLanguages.first { $0.hasPrefix(code) } }
            guard let language else { continue }
            var from = 0
            while from < sentence.utf16.count {
                let wrong = checker.checkSpelling(of: sentence, startingAt: from, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
                guard wrong.length > 0, wrong.location >= from else { break }
                from = NSMaxRange(wrong)
                let range = (wrong.location + unit.words.lowerBound)..<(NSMaxRange(wrong) + unit.words.lowerBound), there = (range.lowerBound + offset)..<(range.upperBound + offset)
                guard moves.isOpenToChecking(range), !isQuotation(there) else { continue }
                let guesses = checker.guesses(forWordRange: wrong, in: sentence, language: language, inSpellDocumentWithTag: 0) ?? []
                let kind = WordMark.Kind.spelling(Array(guesses.prefix(1))), word = String(decoding: letters[range], as: UTF16.self)
                out.append(LensMark(kind: .word(kind), range: there, title: word, text: WordMark(kind: kind, range: range, sentence: unit.words).note, meant: Meant(lens: "words", sentence: letters[unit.words], word: word.lowercased())))
            }
        }
        return out
    }
}
