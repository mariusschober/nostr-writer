import Foundation

/// What the app wants to know about a text while it is typed: how many words, which
/// headings, where a byte lies. Counted once per paragraph and kept, so a key costs
/// the paragraph it was pressed in and not the book around it.
///
/// Positions are UTF-16, as in the text view. A paragraph ends after "\n", "\r\n" or "\r".
public struct TextFacts: Sendable {
    public struct Paragraph: Equatable, Sendable {
        public var utf16 = 0, utf8 = 0, words = 0
        /// 1 to 6 for a heading, 0 for everything else.
        public var level = 0
        /// The sign that opens or closes a block of code here, "`" or "~", or 0.
        public var fence: UInt8 = 0
        /// 1 or 2 if the line is one of "===" or "---", which makes the line above it a heading.
        public var underline = 0
        /// Whether the line has no characters but its end.
        public var isEmpty = true
        /// The same for the same characters. Names an earlier state of the text without reading all of it.
        public var hash: UInt64 = 0
        public var isFence: Bool { fence != 0 }
    }
    /// Where a heading begins, in UTF-16 and in bytes. `length` is that of its line, with the end of it.
    public struct Heading: Equatable, Sendable { public let paragraph: Int, location: Int, byte: Int, length: Int, level: Int }

    public private(set) var paragraphs: [Paragraph] = []
    public private(set) var utf16 = 0, utf8 = 0

    public init() { replaceAll([]) }
    public init(_ text: some Collection<UInt16>) { replaceAll(text) }
    /// For a text that isn't on a page.
    public init(utf8: Data) { replaceAll(Array(String(decoding: utf8, as: UTF8.self).utf16)) }

    public mutating func replaceAll(_ text: some Collection<UInt16>) {
        paragraphs = Self.split(Array(text)); total()
    }

    /// The edit as the text storage reports it: `new` is the edited range after the
    /// change and `delta` the change in length. `read` hands out characters of the
    /// text as it is now.
    ///
    /// Returns the numbers of the paragraphs that were counted again.
    @discardableResult
    public mutating func edited(_ new: Range<Int>, delta: Int, read: (Range<Int>) -> [UInt16]) -> Range<Int> {
        // The paragraph before is looked at again if the edit begins at its end: a "\n"
        // typed after "\r" joins the two into one line ending.
        let old = new.lowerBound..<(new.upperBound - delta)
        let (first, start) = place(max(0, old.lowerBound - 1))
        var last = first, end = start + paragraphs[first].utf16
        // One further, for the same reason and because a deleted line ending joins two.
        while last + 1 < paragraphs.count, end <= old.upperBound { last += 1; end += paragraphs[last].utf16 }
        let fresh = Self.split(read(start..<(end + delta)), closes: last + 1 == paragraphs.count)
        for one in paragraphs[first...last] { utf16 -= one.utf16; utf8 -= one.utf8 }
        for one in fresh { utf16 += one.utf16; utf8 += one.utf8 }
        paragraphs.replaceSubrange(first...last, with: fresh)
        return first..<(first + fresh.count)
    }

    /// The paragraph that holds a position, and where it begins.
    public func place(_ position: Int) -> (paragraph: Int, start: Int) {
        var start = 0
        for (number, one) in paragraphs.enumerated() {
            if position < start + one.utf16 || number == paragraphs.count - 1 { return (number, start) }
            start += one.utf16
        }
        return (0, 0)
    }

    /// Words of the text, without the ones in blocks of code.
    public var words: Int {
        var sum = 0
        walk { _, one, _, inCode in if !inCode, !one.isFence { sum += one.words } }
        return sum
    }

    /// One number for the whole text as it stands.
    public var name: UInt64 { paragraphs.reduce(14_695_981_039_346_656_037) { (($0 << 5 | $0 >> 59) ^ $1.hash) &* 1_099_511_628_211 } }

    /// A paragraph to look at: where it lies, in UTF-16, and the byte it begins at.
    public struct Part: Equatable, Sendable { public let range: Range<Int>, byte: Int }
    /// The paragraphs outside of code that hold any of the given bytes.
    /// The byte ranges are sorted and separate.
    public func parts(holding bytes: [Range<Int>]) -> [Part] {
        var out: [Part] = [], byte = 0, index = 0
        guard !bytes.isEmpty else { return out }
        walk { _, one, start, inCode in
            defer { byte += one.utf8 }
            while index < bytes.count, bytes[index].upperBound <= byte { index += 1 }
            guard index < bytes.count, bytes[index].lowerBound < byte + one.utf8, one.words > 0, !inCode, !one.isFence else { return }
            out.append(Part(range: start..<(start + one.utf16), byte: byte))
        }
        return out
    }
    /// The bytes of every word in one paragraph, by the rule that `words` counts with.
    public static func wordRanges(in line: [UInt16], at byte: Int = 0) -> [Range<Int>] {
        var out: [Range<Int>] = []
        _ = count(line[...]) { out.append((byte + $0.lowerBound)..<(byte + $0.upperBound)) }
        return out
    }

    /// The byte every word begins at, of just the words that `words` counts.
    public static func wordStarts(in text: [UInt16]) -> [Int] {
        var out: [Int] = [], byte = 0
        TextFacts(text).walk { _, one, start, inCode in
            if !inCode, !one.isFence, one.words > 0 { _ = count(text[start..<(start + one.utf16)]) { out.append(byte + $0.lowerBound) } }
            byte += one.utf8
        }
        return out
    }

    public var headings: [Heading] {
        var out: [Heading] = [], byte = 0
        walk { number, one, start, inCode in
            defer { byte += one.utf8 }
            guard !inCode, !one.isFence else { return }
            let below = number + 1 < paragraphs.count && !one.isEmpty ? paragraphs[number + 1].underline : 0
            let level = one.level > 0 ? one.level : below
            if level > 0 { out.append(Heading(paragraph: number, location: start, byte: byte, length: one.utf16, level: level)) }
        }
        return out
    }

    /// Words of a part of the text, such as a selection.
    public func words(in range: Range<Int>, read: (Range<Int>) -> [UInt16]) -> Int {
        var sum = 0
        walk { _, one, start, inCode in
            let part = max(start, range.lowerBound)..<max(start, range.lowerBound, min(start + one.utf16, range.upperBound))
            guard !inCode, !one.isFence, !part.isEmpty else { return }
            sum += part.count == one.utf16 ? one.words : Self.count(read(part)[...]).words
        }
        return sum
    }

    /// The byte that belongs to a position, or nil outside the text and inside a pair.
    public func byte(at position: Int, read: (Range<Int>) -> [UInt16]) -> Int? {
        guard position >= 0, position <= utf16 else { return nil }
        if position == utf16 { return utf8 }
        var start = 0, byte = 0
        for one in paragraphs {
            guard position >= start + one.utf16 else {
                guard position > start else { return byte }
                // A paragraph of plain letters has a byte for each.
                if one.utf8 == one.utf16 { return byte + position - start }
                let line = read(start..<min(position + 1, start + one.utf16)), before = position - start
                if before < line.count, UTF16.isTrailSurrogate(line[before]), UTF16.isLeadSurrogate(line[before - 1]) { return nil }
                return byte + Self.utf8(line[..<before])
            }
            start += one.utf16; byte += one.utf8
        }
        return byte
    }

    /// The position that belongs to a byte, or nil outside the text and inside a character.
    public func position(atByte target: Int, read: (Range<Int>) -> [UInt16]) -> Int? {
        guard target >= 0, target <= utf8 else { return nil }
        if target == utf8 { return utf16 }
        var start = 0, byte = 0
        for one in paragraphs {
            guard target >= byte + one.utf8 else {
                guard target > byte else { return start }
                if one.utf8 == one.utf16 { return start + target - byte }
                var place = start
                for scalar in String(decoding: read(start..<(start + one.utf16)), as: UTF16.self).unicodeScalars {
                    if byte >= target { break }
                    byte += UTF8.width(scalar); place += UTF16.width(scalar)
                }
                return byte == target ? place : nil
            }
            start += one.utf16; byte += one.utf8
        }
        return start
    }

    private static func utf8(_ text: ArraySlice<UInt16>) -> Int {
        var iterator = text.makeIterator(), decoder = UTF16(), sum = 0
        while true {
            switch decoder.decode(&iterator) {
            case .emptyInput: return sum
            case .error: sum += 3
            case .scalarValue(let one): sum += UTF8.width(one)
            }
        }
    }

    private func walk(_ body: (Int, Paragraph, Int, Bool) -> Void) {
        var start = 0, open: UInt8 = 0
        for (number, one) in paragraphs.enumerated() {
            body(number, one, start, open != 0)
            // Only the sign that opened a block closes it.
            if one.isFence { open = open == 0 ? one.fence : open == one.fence ? 0 : open }
            start += one.utf16
        }
    }

    private mutating func total() { utf16 = paragraphs.reduce(0) { $0 + $1.utf16 }; utf8 = paragraphs.reduce(0) { $0 + $1.utf8 } }

    /// `closes` says that the text ends here, so an empty last line counts as one.
    private static func split(_ text: [UInt16], closes: Bool = true) -> [Paragraph] {
        var out: [Paragraph] = [], from = 0, at = 0
        while at < text.count {
            let unit = text[at]; at += 1
            guard unit == 10 || unit == 13 else { continue }
            if unit == 13, at < text.count, text[at] == 10 { at += 1 }
            out.append(count(text[from..<at])); from = at
        }
        if from < text.count || (closes && (out.isEmpty || from == text.count)) { out.append(count(text[from...])) }
        return out
    }

    /// A word is a run of letters and digits, with ’ ' and - inside it. So "#", "-" and "**"
    /// are none, and neither is the address of a link. Scripts without spaces count by sign.
    private static func count(_ line: ArraySlice<UInt16>, onWord: ((Range<Int>) -> Void)? = nil) -> Paragraph {
        var out = Paragraph(utf16: line.count)
        out.hash = line.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        // The word being read. It ends with its last letter, before a sign that only might join.
        var word: Range<Int>?
        func finish() { if let word { onWord?(word) }; word = nil }
        var inWord = false, joins = false, before: Unicode.Scalar = " ", inAddress = false
        var iterator = line.makeIterator(), decoder = UTF16()
        reading: while true {
            let scalar: Unicode.Scalar
            switch decoder.decode(&iterator) {
            case .emptyInput: break reading
            // Half a pair can stand here for a moment, while two keys make one sign.
            case .error: scalar = "\u{FFFD}"
            case .scalarValue(let one): scalar = one
            }
            defer { before = scalar }
            out.utf8 += UTF8.width(scalar)
            if inAddress { inAddress = scalar != ")"; continue }
            let from = out.utf8 - UTF8.width(scalar)
            if scalar == "(", before == "]" { finish(); inAddress = true; inWord = false; joins = false; continue }
            if !scalar.isASCII, scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value) { finish(); out.words += 1; onWord?(from..<out.utf8); inWord = false; joins = false; continue }
            if isWord(scalar) {
                if !inWord && !joins { finish(); out.words += 1; word = from..<out.utf8 } else if let begun = word { word = begun.lowerBound..<out.utf8 }
                inWord = true; joins = false
            }
            else if inWord, scalar == "'" || scalar == "’" || scalar == "-" { inWord = false; joins = true }
            else { finish(); inWord = false; joins = false }
        }
        finish()
        let start = line.drop { $0 == 32 }
        let hashes = line.prefix { $0 == 35 }.count
        if (1...6).contains(hashes), let next = line.dropFirst(hashes).first, next == 32 || next == 9 { out.level = hashes }
        out.fence = start.starts(with: [96, 96, 96]) ? 96 : start.starts(with: [126, 126, 126]) ? 126 : 0
        out.isEmpty = line.allSatisfy { $0 == 10 || $0 == 13 }
        let sign = start.first
        if sign == 61 || sign == 45 {
            let rest = start.drop { $0 == sign }
            if rest.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) { out.underline = sign == 61 ? 1 : 2 }
        }
        return out
    }
    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 48...57, 65...90, 97...122: true
        case ..<128: false
        default: scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar.properties.generalCategory == .nonspacingMark
        }
    }
}
