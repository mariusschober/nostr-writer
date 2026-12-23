import Foundation

/// The quotation marks of a language, as a printer of that country sets them.
public struct QuoteMarks: Equatable, Sendable {
    public let open: String, close: String, innerOpen: String, innerClose: String

    /// Typewriter marks, for everyone who wants the signs as typed.
    public static let plain = QuoteMarks(open: "\"", close: "\"", innerOpen: "'", innerClose: "'")

    public init(open: String, close: String, innerOpen: String, innerClose: String) {
        (self.open, self.close, self.innerOpen, self.innerClose) = (open, close, innerOpen, innerClose)
    }

    /// - Parameter language: such as "de" or "fr_CA"
    public init(language: String) {
        let locale = Locale(identifier: language)
        var marks = [locale.quotationBeginDelimiter ?? "“", locale.quotationEndDelimiter ?? "”",
                     locale.alternateQuotationBeginDelimiter ?? "‘", locale.alternateQuotationEndDelimiter ?? "’"]
        // French leaves room inside. The narrow space is missing in the four faces.
        if language.lowercased().hasPrefix("fr") {
            for (index, mark) in marks.enumerated() {
                if mark == "«" { marks[index] = "«\u{A0}" } else if mark == "»" { marks[index] = "\u{A0}»" }
            }
        }
        self.init(open: marks[0], close: marks[1], innerOpen: marks[2], innerClose: marks[3])
    }
}

extension TextMoves {
    /// Sets the sign that was just typed, which stands before the caret: quotes in
    /// the language of the text, dashes, three points. The plain sign is typed
    /// first and this comes as a step of its own, so that one undo brings it back.
    public func setSign(_ marks: QuoteMarks) -> TextMove? {
        guard selection.isEmpty, selection.lowerBound > 0 else { return nil }
        let caret = selection.lowerBound, line = lines[index(at: caret)], place = caret - 1
        guard !line.isCode, place >= line.start, !isInert(place, in: line) else { return nil }
        func at(_ other: Int) -> UInt16 { other >= line.start && other < line.end ? text[other] : 0 }
        func set(_ from: Int, _ new: String, _ name: String) -> TextMove? { insert(Letters(new.utf16), at: from..<caret, name, .writing) }
        switch text[place] {
        case 0x22: // "
            guard marks != .plain else { return nil }
            return set(place, isOpening(place, in: line, marks) ? marks.open : marks.close, "Set Quote")
        case 0x27: // '
            guard marks != .plain else { return nil }
            if place > line.start, Self.isLetter(text, before: place) { return set(place, "’", "Set Apostrophe") }
            return set(place, isOpening(place, in: line, marks) ? marks.innerOpen : marks.innerClose, "Set Quote")
        case 0x2D: // -
            // A rule, a table, or the beginning of hidden words.
            guard at(line.start) != 0x7C, text[line.start..<place].contains(where: { !Self.isSpace($0) && $0 != 0x2D && $0 != 0x2013 }) else { return nil }
            if at(place - 1) == 0x2013 { return set(place - 1, "—", "Set Dash") }
            guard at(place - 1) == 0x2D, at(place - 2) != 0x2D, at(place - 2) != 0x21 else { return nil }
            return set(place - 1, "–", "Set Dash")
        case 0x2E: // .
            guard at(place - 1) == 0x2E, at(place - 2) == 0x2E, at(place - 3) != 0x2E else { return nil }
            return set(place - 2, "…", "Set Points")
        case 0x30...0x39: // ’90s
            guard at(place - 1) == 0x2018, marks.innerOpen == "‘" else { return nil }
            return move((place - 1)..<place, to: Letters("’".utf16), select: caret..<caret, "Set Apostrophe", .writing)
        default: return nil
        }
    }

    private static func isLetter(_ text: Letters, before place: Int) -> Bool {
        let one = text[place - 1]
        return UTF16.isSurrogate(one) || Unicode.Scalar(one)?.properties.isAlphabetic == true
    }

    private func isOpening(_ place: Int, in line: Line, _ marks: QuoteMarks) -> Bool {
        var before = place - 1
        let from = words(line)
        // Slanted and bold words begin with a sign of their own.
        while before >= from, text[before] == 0x2A || text[before] == 0x5F { before -= 1 }
        if before < place - 1, before >= from, !Self.isSpace(text[before]) { before = place - 1 }
        guard before >= from else { return true }
        let one = text[before]
        if Self.isSpace(one) || [0x28, 0x5B, 0x7B, 0x2D, 0x2013, 0x2014, 0x2F].contains(one) { return true }
        return marks.open.utf16.first == one || marks.innerOpen.utf16.first == one
    }

    /// Whether a place lies in code within a line, in an address, or in hidden words.
    func isInert(_ place: Int, in line: Line) -> Bool { inert(line).contains { $0.lowerBound <= place && place < $0.upperBound } }

    func inert(_ line: Line) -> [Range<Int>] {
        var found: [Range<Int>] = [], at = words(line)
        func starts(_ sign: String, _ place: Int) -> Bool { let sign = Letters(sign.utf16); return place + sign.count <= line.end && text[place..<(place + sign.count)].elementsEqual(sign) }
        func end(of sign: String, from place: Int) -> Int? {
            var at = place
            while at < line.end { if starts(sign, at) { return at + sign.utf16.count }; at += 1 }
            return nil
        }
        while at < line.end {
            switch text[at] {
            case 0x60:
                var count = 1
                while at + count < line.end, text[at + count] == 0x60 { count += 1 }
                let sign = String(repeating: "`", count: count)
                let stop = end(of: sign, from: at + count) ?? line.end
                found.append(at..<stop); at = stop
            case 0x3C where starts("<!--", at):
                let stop = end(of: "-->", from: at + 4) ?? line.end
                found.append(at..<stop); at = stop
            case 0x5D where starts("](", at):
                var depth = 1, stop = at + 2
                while stop < line.end, depth > 0 { if text[stop] == 0x28 { depth += 1 } else if text[stop] == 0x29 { depth -= 1 }; stop += 1 }
                found.append((at + 1)..<stop); at = stop
            case 0x68 where starts("http://", at) || starts("https://", at), 0x6E where starts("nostr:", at), 0x6D where starts("mailto:", at):
                var stop = at
                while stop < line.end, !Self.isSpace(text[stop]), text[stop] != 0x29, text[stop] != 0x3E, text[stop] != 0x22 { stop += 1 }
                found.append(at..<stop); at = stop
            default: at += 1
            }
        }
        return found
    }
}
