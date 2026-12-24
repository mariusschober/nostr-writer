/// One change of the text that a command makes, and what is selected afterwards.
/// Places are UTF-16.
public struct TextMove: Equatable, Sendable {
    public enum Cause: Sendable {
        /// What a key does.
        case writing
        case formatting
        /// The author's own words went to another place.
        case moving
    }
    public var range: Range<Int>
    public var replacement: String
    /// In the text after the change.
    public var selection: Range<Int>
    /// As it stands in the menu, behind "Undo".
    public let name: String
    public let cause: Cause

    public init(range: Range<Int>, replacement: String, selection: Range<Int>, name: String, cause: Cause) {
        (self.range, self.replacement, self.selection, self.name, self.cause) = (range, replacement, selection, name, cause)
    }

    /// For a move that was worked out on a part of the text.
    public func shifted(by offset: Int) -> TextMove {
        var new = self
        new.range = (range.lowerBound + offset)..<(range.upperBound + offset)
        new.selection = (selection.lowerBound + offset)..<(selection.upperBound + offset)
        return new
    }
}

/// What the keys and commands do with the text. Rules only: no window, no view,
/// so that every one of them can be tried with a line of text.
///
/// Every command answers with one move, or nil if there is nothing to do.
public struct TextMoves: Sendable {
    typealias Letters = [UInt16]

    struct Line: Sendable {
        /// Where it begins, where its letters end, and where the next line begins.
        let start: Int, end: Int, next: Int
        let mark: LineMark
        /// In a block of code, its fences, or the head of the file.
        let isCode: Bool
        var isEmpty: Bool { start == end }
        var isWords: Bool { !isCode && !isEmpty && mark.kind == .none }
        var isList: Bool { !isCode && mark.kind == .list }
    }

    let text: Letters
    /// The selection, or an empty range at the caret.
    public let selection: Range<Int>
    let lines: [Line]
    let ending: Letters

    /// - Parameters:
    ///   - text: the whole text, or some lines of it around the selection
    ///   - startsInCode: whether the first line lies in a block of code
    ///   - isBeginning: whether the first line is the first of the text
    public init(_ text: [UInt16], selection: Range<Int>, startsInCode: Bool = false, isBeginning: Bool = true) {
        self.text = text
        // Between the two signs of one line break there is no place to stand.
        func standing(_ place: Int) -> Int { place > 0 && place < text.count && text[place] == 10 && text[place - 1] == 13 ? place - 1 : place }
        let upper = standing(min(selection.upperBound, text.count))
        self.selection = standing(min(selection.lowerBound, upper))..<upper
        var lines: [Line] = [], start = 0, at = 0, ending: Letters?
        var fence: UInt16 = startsInCode ? 0x60 : 0, isHead = false
        func close(_ end: Int, _ next: Int) {
            let letters = Letters(text[start..<end]), sign = Self.fence(letters)
            var isCode = fence != 0 || isHead
            if isHead { if letters == [45, 45, 45], !lines.isEmpty { isHead = false } }
            else if isBeginning, lines.isEmpty, letters == [45, 45, 45], Self.hasHead(text, after: next) { isHead = true; isCode = true }
            else if fence != 0 { if sign == fence { fence = 0 } }
            else if sign != 0 { fence = sign; isCode = true }
            lines.append(Line(start: start, end: end, next: next, mark: isCode ? LineMark() : LineMark(letters), isCode: isCode))
            start = next
        }
        while at < text.count {
            let one = text[at]
            guard one == 10 || one == 13 else { at += 1; continue }
            let next = one == 13 && at + 1 < text.count && text[at + 1] == 10 ? at + 2 : at + 1
            if ending == nil { ending = Letters(text[at..<next]) }
            close(at, next)
            at = next
        }
        close(text.count, text.count)
        self.lines = lines
        self.ending = ending ?? [10]
    }

    public init(_ text: String, selection: Range<Int>) { self.init(Array(text.utf16), selection: selection) }

    private static func fence(_ letters: Letters) -> UInt16 {
        let rest = letters.drop { $0 == 32 }
        guard let sign = rest.first, sign == 0x60 || sign == 0x7E, rest.prefix(3).count == 3, rest.prefix(3).allSatisfy({ $0 == sign }) else { return 0 }
        return sign
    }

    /// A line "---" at the very beginning opens a head only if another one closes it soon.
    private static func hasHead(_ text: Letters, after place: Int) -> Bool {
        var count = 0, start = place
        for at in place...text.count where at == text.count || text[at] == 10 {
            let line = text[start..<at].filter { $0 != 13 }
            if line == [45, 45, 45] { return count > 0 }
            count += 1; start = at + 1
            // The head is a list of "name: value".
            if count > 60 || line.isEmpty { return false }
        }
        return false
    }

    // MARK: Looking around

    func index(at place: Int) -> Int {
        var low = 0, high = lines.count - 1
        while low < high { let middle = (low + high + 1) / 2; if lines[middle].start <= place { low = middle } else { high = middle - 1 } }
        return low
    }

    /// The lines the selection touches. A selection that ends at the beginning of a line doesn't touch it.
    var touched: ClosedRange<Int> {
        let first = index(at: selection.lowerBound), last = index(at: selection.upperBound)
        return first...(last > first && selection.upperBound == lines[last].start ? last - 1 : last)
    }

    func letters(_ line: Line) -> Letters { Letters(text[line.start..<line.end]) }
    /// Where the words of a line begin, behind its mark.
    func words(_ line: Line) -> Int { min(line.start + line.mark.length, line.end) }
    func isBlank(_ range: Range<Int>) -> Bool { text[range].allSatisfy(Self.isSpace) }
    func isEmpty(_ index: Int) -> Bool { lines.indices.contains(index) && !lines[index].isCode && isBlank(lines[index].start..<lines[index].end) }

    static func isSpace(_ one: UInt16) -> Bool { one == 32 || one == 9 || one == 0xA0 }
    static func string(_ letters: some Collection<UInt16>) -> String { String(decoding: Array(letters), as: UTF16.self) }

    /// A place without the spaces before or behind it.
    func withoutSpaces(_ range: Range<Int>) -> Range<Int> {
        var (from, to) = (range.lowerBound, range.upperBound)
        while from < to, Self.isSpace(text[from]) || text[from] == 10 || text[from] == 13 { from += 1 }
        while to > from, Self.isSpace(text[to - 1]) || text[to - 1] == 10 || text[to - 1] == 13 { to -= 1 }
        return from..<to
    }

    static func isWordLetter(_ text: Letters, _ place: Int) -> Bool {
        guard text.indices.contains(place) else { return false }
        let one = text[place]
        if UTF16.isSurrogate(one) { return true }
        guard let scalar = Unicode.Scalar(one) else { return false }
        if scalar.properties.isAlphabetic || scalar.properties.numericType != nil { return true }
        // Within a word: don't, don’t, co-worker, and a_name.
        guard one == 39 || one == 0x2019 || one == 45 || one == 95, place > 0, place + 1 < text.count else { return false }
        func isLetter(_ at: Int) -> Bool { Unicode.Scalar(text[at])?.properties.isAlphabetic ?? false }
        return isLetter(place - 1) && isLetter(place + 1)
    }

    /// The word a place lies in or at the edge of.
    func word(at place: Int) -> Range<Int>? {
        var from = place, to = place
        while from > 0, Self.isWordLetter(text, from - 1) { from -= 1 }
        while to < text.count, Self.isWordLetter(text, to) { to += 1 }
        return from < to ? from..<to : nil
    }

    // MARK: Making the move

    /// The smallest change that makes a part of the text into another.
    func move(_ region: Range<Int>, to new: Letters, select: Range<Int>, _ name: String, _ cause: TextMove.Cause) -> TextMove? {
        let old = text[region]
        var before = 0, behind = 0
        let least = min(old.count, new.count)
        while before < least, old[region.lowerBound + before] == new[before] { before += 1 }
        while behind < least - before, old[region.upperBound - 1 - behind] == new[new.count - 1 - behind] { behind += 1 }
        // No letter is cut in half.
        if before > 0, UTF16.isLeadSurrogate(new[before - 1]) { before -= 1 }
        if behind > 0, UTF16.isTrailSurrogate(new[new.count - behind]) { behind -= 1 }
        let range = (region.lowerBound + before)..<(region.upperBound - behind), words = new[before..<(new.count - behind)]
        guard !(range.isEmpty && words.isEmpty) || select != selection else { return nil }
        return TextMove(range: range, replacement: Self.string(words), selection: select, name: name, cause: cause)
    }

    func insert(_ words: Letters, at range: Range<Int>, caret: Int? = nil, _ name: String, _ cause: TextMove.Cause) -> TextMove? {
        let place = range.lowerBound + (caret ?? words.count)
        return move(range, to: words, select: place..<place, name, cause)
    }

    /// Lines taken out of the text to be worked on, with the selection as row and column.
    struct Rows {
        var rows: [Letters]
        /// The number of the first row in `lines`.
        let first: Int
        var from: (row: Int, column: Int), to: (row: Int, column: Int)

        /// Replaces the beginning of a row; the selection stays at its letters.
        mutating func rewrite(_ row: Int, first count: Int, with new: Letters) {
            rows[row].replaceSubrange(0..<count, with: new)
            func moved(_ point: (row: Int, column: Int)) -> (row: Int, column: Int) {
                guard point.row == row else { return point }
                return (row, point.column >= count ? point.column - count + new.count : min(point.column, new.count))
            }
            from = moved(from); to = moved(to)
        }
    }

    func rows(_ range: ClosedRange<Int>) -> Rows {
        func point(_ place: Int) -> (row: Int, column: Int) {
            let index = min(max(self.index(at: place), range.lowerBound), range.upperBound), line = lines[index]
            return (index - range.lowerBound, min(max(0, place - line.start), line.end - line.start))
        }
        return Rows(rows: lines[range].map(letters), first: range.lowerBound, from: point(selection.lowerBound), to: point(selection.upperBound))
    }

    func move(_ rows: Rows, over range: ClosedRange<Int>, _ name: String, _ cause: TextMove.Cause) -> TextMove? {
        let region = lines[range.lowerBound].start..<lines[range.upperBound].end
        var new = Letters(), starts: [Int] = []
        for (index, row) in rows.rows.enumerated() {
            if index > 0 { new += ending }
            starts.append(region.lowerBound + new.count)
            new += row
        }
        let from = starts[rows.from.row] + rows.from.column, to = starts[rows.to.row] + rows.to.column
        return move(region, to: new, select: from..<max(from, to), name, cause)
    }

    /// The same command after the selection is gone.
    func afterDeleting(_ command: (TextMoves) -> TextMove?) -> TextMove? {
        guard !selection.isEmpty else { return command(self) }
        var rest = text
        rest.removeSubrange(selection)
        let start = selection.lowerBound
        guard let next = command(TextMoves(rest, selection: start..<start, isBeginning: true)) else {
            return TextMove(range: selection, replacement: "", selection: start..<start, name: "Delete", cause: .writing)
        }
        let lower = min(start, next.range.lowerBound), upper = max(start, next.range.upperBound)
        let words = Self.string(rest[lower..<next.range.lowerBound]) + next.replacement + Self.string(rest[next.range.upperBound..<upper])
        return TextMove(range: lower..<(upper + selection.count), replacement: words, selection: next.selection, name: next.name, cause: next.cause)
    }
}
