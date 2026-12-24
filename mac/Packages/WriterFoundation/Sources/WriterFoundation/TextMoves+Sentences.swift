/// The sentence as a thing one can hold: choosing it, moving it, and leaving no
/// hole where it was.
extension TextMoves {
    public enum Unit: Sendable { case word, sentence, paragraph }

    /// What a click takes at a place.
    public func unit(_ unit: Unit, at place: Int) -> Range<Int> {
        let line = lines[index(at: min(max(0, place), text.count))]
        switch unit {
        case .word: return word(at: place) ?? place..<place
        case .paragraph: return line.start..<line.end
        case .sentence:
            guard !line.isCode else { return line.start..<line.end }
            let pieces = pieces(line)
            return (pieces.last { $0.lowerBound <= place } ?? pieces.first) ?? line.start..<line.end
        }
    }

    /// The selection of a click that is dragged on, in the same unit.
    public func dragged(_ unit: Unit, from start: Range<Int>, to place: Int) -> Range<Int> {
        let here = self.unit(unit, at: place)
        return min(start.lowerBound, here.lowerBound)..<max(start.upperBound, here.upperBound)
    }

    /// The sentence, then its paragraph, then everything.
    public var more: Range<Int> {
        let sentence = unit(.sentence, at: selection.lowerBound), paragraph = unit(.paragraph, at: selection.lowerBound)
        func holds(_ outer: Range<Int>) -> Bool { outer.lowerBound <= selection.lowerBound && selection.upperBound <= outer.upperBound && outer != selection }
        return holds(sentence) ? sentence : holds(paragraph) ? paragraph : 0..<text.count
    }

    /// The sentences of a line without the spaces behind them.
    func pieces(_ line: Line) -> [Range<Int>] {
        Sentences.ranges(in: letters(line), from: words(line) - line.start).map { withoutSpaces(($0.lowerBound + line.start)..<($0.upperBound + line.start)) }.filter { !$0.isEmpty }
    }

    // MARK: Moving a sentence

    /// - Parameter step: 1 moves on, −1 back.
    public func moveSentence(_ step: Int) -> TextMove? {
        let touched = touched, index = touched.lowerBound, line = lines[index], name = "Move Sentence"
        guard touched.count == 1, !line.isCode else { return nil }
        let pieces = pieces(line)
        guard let first = pieces.lastIndex(where: { $0.lowerBound <= selection.lowerBound }) ?? pieces.indices.first else { return nil }
        let last = max(first, pieces.lastIndex { $0.lowerBound < selection.upperBound } ?? first)
        let held = pieces[first].lowerBound..<pieces[last].upperBound, words = Letters(text[held])
        let other = step > 0 ? last + 1 : first - 1
        if pieces.indices.contains(other) {
            let its = pieces[other], (left, right) = step > 0 ? (held, its) : (its, held)
            var gap = Letters(text[left.upperBound..<right.lowerBound])
            if gap.isEmpty, !isWide(right) { gap = [32] }
            let start = step > 0 ? left.lowerBound + right.count + gap.count : left.lowerBound
            // What follows needs its space, too, if it had none.
            let behind: Letters = right.upperBound < line.end && !Self.isSpace(text[right.upperBound]) && !isWide(left) ? [32] : []
            return move(left.lowerBound..<right.upperBound, to: text[right] + gap + text[left] + behind, select: start..<(start + words.count), name, .moving)
        }
        guard line.isWords, let target = nextWords(from: index, step) else { return nil }
        let into = lines[target], itsPieces = self.pieces(into)
        guard let edge = step > 0 ? itsPieces.first : itsPieces.last else { return nil }

        var gone: Range<Int>
        if first == 0, last == pieces.count - 1 {
            // The paragraph goes with its last sentence, and its empty line too.
            var next = index + 1
            while isEmpty(next) { next += 1 }
            if next < lines.count { gone = line.start..<lines[next].start } else {
                var before = index - 1
                while isEmpty(before) { before -= 1 }
                gone = (before >= 0 ? lines[before].end : 0)..<line.end
            }
        } else if step > 0 { gone = pieces[first - 1].upperBound..<held.upperBound } else { gone = held.lowerBound..<pieces[last + 1].lowerBound }

        let come = step > 0 ? Edit(range: edge.lowerBound..<edge.lowerBound, words: words + (isWide(held) ? [] : [32]))
            : Edit(range: edge.upperBound..<edge.upperBound, words: (isWide(edge) ? [] : [32]) + words)
        // Gone before it comes: everything between moves up.
        let start = step > 0 ? edge.lowerBound - gone.count : edge.upperBound + come.words.count - words.count
        return move([come, Edit(range: gone, words: [])], select: start..<(start + words.count), name, .moving)
    }

    private func isWide(_ piece: Range<Int>) -> Bool { [0x3002, 0xFF01, 0xFF1F].contains(text[piece.upperBound - 1]) }

    private func nextWords(from index: Int, _ step: Int) -> Int? {
        var at = index + step
        while lines.indices.contains(at) { if lines[at].isWords, !isEmpty(at) { return at }; at += step }
        return nil
    }

    // MARK: Moving a paragraph

    public func moveParagraph(_ step: Int) -> TextMove? {
        let index = touched.lowerBound
        guard !isEmpty(index) else { return nil }
        if lines[index].isList || isUnderItem(index) { return moveItem(index, step) }
        if case .heading(let level) = lines[index].mark.kind { return moveSection(index, level, step) }
        let block = block(at: index)
        var at = step > 0 ? block.upperBound + 1 : block.lowerBound - 1
        while isEmpty(at) { at += step }
        guard lines.indices.contains(at) else { return nil }
        return swap(block, self.block(at: at), "Move Paragraph")
    }

    /// The lines that belong together: a paragraph, a list, a quotation, a block of code.
    private func block(at index: Int) -> ClosedRange<Int> {
        let line = lines[index]
        if line.isList || isUnderItem(index) {
            let list = list(around: index)
            // What stands indented above the first item belongs to the words before it.
            return (list.first { lines[$0].isList } ?? index)...list.upperBound
        }
        if case .heading = line.mark.kind { return index...index }
        func belongs(_ other: Int) -> Bool {
            guard lines.indices.contains(other), !isEmpty(other), !isUnderItem(other) else { return false }
            return line.isCode ? lines[other].isCode : !lines[other].isCode && lines[other].mark.kind == line.mark.kind
        }
        var from = index, to = index
        if line.isCode, let fences = fences(around: index) { return fences }
        while belongs(from - 1) { from -= 1 }
        while belongs(to + 1) { to += 1 }
        return from...to
    }

    /// An indented line that goes on an item above it.
    private func isUnderItem(_ index: Int) -> Bool {
        guard !lines[index].isCode, !lines[index].isList, !isEmpty(index), Self.depth(letters(lines[index])) > 0 else { return false }
        // Upwards through indented lines, over one empty line at a time.
        var at = index - 1
        while at >= 0 {
            if lines[at].isList { return true }
            if isEmpty(at) { guard at > 0, !isEmpty(at - 1) else { return false } } else if Self.depth(letters(lines[at])) == 0 { return false }
            if index - at > 60 { return false }
            at -= 1
        }
        return false
    }

    /// Two blocks of code may stand directly behind each other.
    private func fences(around index: Int) -> ClosedRange<Int>? {
        var start = index
        while start > 0, lines[start - 1].isCode { start -= 1 }
        while start <= index {
            let row = letters(lines[start]).drop { $0 == 32 }, sign = row.first ?? 0
            var end = start + 1
            while end < lines.count, lines[end].isCode {
                let its = letters(lines[end]).drop { $0 == 32 }
                if its.count >= 3, its.prefix(3).allSatisfy({ $0 == sign }) { break }
                end += 1
            }
            end = min(end, lines.count - 1)
            if !lines[end].isCode { end -= 1 }
            if end >= index { return start...end }
            start = end + 1
        }
        return nil
    }

    private func level(_ index: Int) -> Int? {
        if !lines[index].isCode, case .heading(let level) = lines[index].mark.kind { return level }
        return nil
    }

    /// A heading takes along what stands under it.
    private func moveSection(_ index: Int, _ level: Int, _ step: Int) -> TextMove? {
        func end(_ from: Int) -> Int { var at = from + 1; while at < lines.count, (self.level(at) ?? 9) > level { at += 1 }; return at }
        func filled(_ from: Int, _ to: Int) -> ClosedRange<Int> { var last = to - 1; while last > from, isEmpty(last) { last -= 1 }; return from...last }
        let next = end(index)
        if step > 0 {
            guard next < lines.count else { return nil }
            return swap(filled(index, next), filled(next, end(next)), "Move Section")
        }
        var before = index - 1
        while before >= 0, (self.level(before) ?? 9) > level { before -= 1 }
        guard before >= 0 else { return nil }
        return swap(filled(index, next), filled(before, index), "Move Section")
    }

    private func moveItem(_ index: Int, _ step: Int) -> TextMove? {
        let list = list(around: index)
        var start = index
        while start > list.lowerBound, !lines[start].isList { start -= 1 }
        guard lines[start].isList else { return nil }
        let depth = Self.depth(letters(lines[start]))
        func last(_ from: Int) -> Int {
            var at = from
            while at < list.upperBound, isEmpty(at + 1) || Self.depth(letters(lines[at + 1])) > depth { at += 1 }
            while at > from, isEmpty(at) { at -= 1 }
            return at
        }
        let mine = start...last(start)
        var at = step > 0 ? mine.upperBound + 1 : start - 1
        while isEmpty(at) { at += step }
        if step < 0 { while at > list.lowerBound, isEmpty(at) || Self.depth(letters(lines[at])) > depth { at -= 1 } }
        guard list.contains(at), lines[at].isList, Self.depth(letters(lines[at])) == depth else { return nil }
        let its = at...last(at), (upper, lower) = step > 0 ? (mine, its) : (its, mine)
        guard var one = Item(letters(lines[upper.lowerBound])), var two = Item(letters(lines[lower.lowerBound])) else { return nil }
        var all = rows(list)
        let from = upper.lowerBound - list.lowerBound, middle = upper.upperBound + 1 - list.lowerBound, next = lower.lowerBound - list.lowerBound, end = lower.upperBound + 1 - list.lowerBound
        // The numbers stay where they are, the items change places.
        if one.number != nil, two.number != nil {
            let (old, its) = (one.letters.count, two.letters.count)
            Swift.swap(&one.sign, &two.sign)
            all.rewrite(from, first: old, with: one.letters); all.rewrite(next, first: its, with: two.letters)
        }
        func moved(_ row: Int) -> Int {
            if (from..<middle).contains(row) { return row - from + end - (middle - from) }
            if (next..<end).contains(row) { return row - next + from }
            return row
        }
        let (a, b) = (moved(all.from.row), moved(all.to.row))
        all.rows = Array(all.rows[..<from]) + all.rows[next..<end] + all.rows[middle..<next] + all.rows[from..<middle] + all.rows[end...]
        all.from.row = a; all.to.row = b
        // A selection that began in one item and ended in another can turn round.
        if b < a { Swift.swap(&all.from, &all.to) }
        count(&all, from: from)
        return move(all, over: list, "Move Item", .moving)
    }

    /// Two stretches of lines change places; what lies between them stays.
    private func swap(_ held: ClosedRange<Int>, _ other: ClosedRange<Int>, _ name: String) -> TextMove? {
        let (upper, lower) = held.lowerBound < other.lowerBound ? (held, other) : (other, held)
        // Blocks of code that never end reach into each other.
        guard upper.upperBound < lower.lowerBound else { return nil }
        // The head of a file stays its head.
        if lines[upper.lowerBound].isCode, upper.lowerBound == 0, letters(lines[0]) == [45, 45, 45] { return nil }
        func text(_ range: ClosedRange<Int>) -> Letters { Letters(self.text[lines[range.lowerBound].start..<lines[range.upperBound].end]) }
        func isWords(_ index: Int) -> Bool { lines.indices.contains(index) && lines[index].isWords && !isEmpty(index) }
        // Two paragraphs that were kept apart only by what stood between them.
        let before: Letters = isWords(upper.lowerBound - 1) && isWords(lower.lowerBound) ? ending : []
        let after: Letters = isWords(upper.upperBound) && isWords(lower.upperBound + 1) ? ending : []
        let start = lines[upper.lowerBound].start, gap = Letters(self.text[lines[upper.upperBound].end..<lines[lower.lowerBound].start])
        let new = before + text(lower) + gap + text(upper) + after
        let shift = held == upper ? before.count + text(lower).count + gap.count : before.count - (lines[lower.lowerBound].start - start)
        let end = lines[held.upperBound].end
        return move(start..<lines[lower.upperBound].end, to: new, select: (min(selection.lowerBound, end) + shift)..<(min(selection.upperBound, end) + shift), name, .moving)
    }

    // MARK: Taking out

    /// What goes when words are cut or deleted: with them one of the two spaces
    /// around them, and the space before a point.
    public func hole(_ range: Range<Int>) -> Range<Int> {
        guard !range.isEmpty, range.upperBound <= text.count else { return range }
        let line = lines[index(at: range.lowerBound)], last = lines[index(at: range.upperBound)]
        guard !line.isCode, line.start == last.start else { return range }
        // Only whole words leave a hole.
        guard !(Self.isWordLetter(text, range.lowerBound) && Self.isWordLetter(text, range.lowerBound - 1)),
              !(Self.isWordLetter(text, range.upperBound - 1) && Self.isWordLetter(text, range.upperBound)),
              text[range].contains(where: { !Self.isSpace($0) }) else { return range }
        let from = words(line)
        func isGap(_ place: Int) -> Bool { place >= from && place < line.end && Self.isSpace(text[place]) }
        let isFirst = range.lowerBound <= from, isLast = range.upperBound >= line.end
        if (isFirst || isGap(range.lowerBound - 1)), isGap(range.upperBound), range.lowerBound >= from {
            var end = range.upperBound
            while isGap(end) { end += 1 }
            return range.lowerBound..<end
        }
        let stops: Set<UInt16> = [0x2E, 0x2C, 0x3B, 0x3A, 0x21, 0x3F, 0x29, 0x5D, 0x201D, 0x2019, 0x2026]
        if !isFirst, isGap(range.lowerBound - 1), isLast && !Self.isSpace(text[range.upperBound - 1]) || !isLast && stops.contains(text[range.upperBound]) {
            var start = range.lowerBound
            while isGap(start - 1) { start -= 1 }
            return start..<range.upperBound
        }
        return range
    }
}
