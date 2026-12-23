/// Return and back, the tab key, and lists that count themselves.
extension TextMoves {
    // MARK: Return

    public func newParagraph() -> TextMove? { afterDeleting { $0.returned() } }

    private func returned() -> TextMove? {
        let caret = selection.lowerBound, index = index(at: caret), line = lines[index], column = caret - line.start
        let name = "Return"
        if line.isCode {
            let indent = letters(line).prefix { Self.isSpace($0) }.prefix(column)
            return insert(ending + indent, at: caret..<caret, name, .writing)
        }
        switch line.mark.kind {
        case .list where column >= line.mark.length || column > 0: return nextItem(index, at: max(caret, words(line)))
        case .quote where column > 0:
            if isBlank(words(line)..<line.end) { return endMark(index, name) }
            let cut = cut(at: max(caret, words(line)), from: words(line), to: line.end), mark = quoteMark(line)
            return insert(ending + mark, at: cut, name, .writing)
        default: break
        }
        if isEmpty(index) {
            guard index > 0, !isEmpty(index - 1) else { return nil }
            // Between two paragraphs, the new one gets its empty lines on both sides.
            let below = index + 1 < lines.count && !isEmpty(index + 1) ? ending : []
            return insert(ending + below, at: line.start..<line.end, caret: ending.count, name, .writing)
        }
        if column == 0 {
            if index >= 2, isEmpty(index - 1), isEmpty(index - 2) { return nil }
            return insert(ending + ending, at: caret..<caret, name, .writing)
        }
        let cut = cut(at: caret, from: line.start, to: line.end)
        if line.isWords, isBrokenSingly(index) { return insert(breakSign(before: index) + ending, at: cut, name, .writing) }
        let below = cut.upperBound == line.end && index + 1 < lines.count && !isEmpty(index + 1) ? ending : []
        return insert(ending + ending + below, at: cut, caret: 2 * ending.count, name, .writing)
    }

    /// Breaks the line, not the paragraph.
    public func newLine() -> TextMove? {
        afterDeleting { it in
            let caret = it.selection.lowerBound, line = it.lines[it.index(at: caret)]
            if line.isCode { return it.returned() }
            guard caret >= it.words(line), !it.isBlank(it.words(line)..<line.end) else { return nil }
            let lead: Letters = switch line.mark.kind {
            case .list: Letters(repeating: 32, count: line.mark.length)
            case .quote: it.quoteMark(line)
            default: []
            }
            return it.insert([32, 32] + it.ending + lead, at: it.cut(at: caret, from: it.words(line), to: line.end), "Line Break", .writing)
        }
    }

    /// The place of a cut together with the spaces around it.
    private func cut(at place: Int, from: Int, to: Int) -> Range<Int> {
        var lower = max(place, from), upper = max(place, from)
        while lower > from, Self.isSpace(text[lower - 1]) { lower -= 1 }
        while upper < to, Self.isSpace(text[upper]) { upper += 1 }
        return lower..<upper
    }

    private func quoteMark(_ line: Line) -> Letters {
        var mark = Letters(text[line.start..<words(line)])
        if mark.last != 32 { mark.append(32) }
        return mark
    }

    /// A poem, an address, or a file whose lines are broken by hand.
    private func isBrokenSingly(_ index: Int) -> Bool {
        func isWords(_ other: Int) -> Bool { lines.indices.contains(other) && lines[other].isWords && !isEmpty(other) }
        return isWords(index - 1) || isWords(index + 1)
    }

    /// How the line before says that it is broken: two spaces, "\" or nothing.
    private func breakSign(before index: Int) -> Letters {
        for other in [index - 1, index] where lines.indices.contains(other) && lines[other].isWords && lines.indices.contains(other + 1) && lines[other + 1].isWords {
            let line = letters(lines[other])
            if line.suffix(2) == [32, 32] { return [32, 32] }
            if line.last == 92 { return [92] }
            return []
        }
        return []
    }

    /// An empty item or an empty line of a quotation: the mark goes and a paragraph begins.
    private func endMark(_ index: Int, _ name: String) -> TextMove? {
        let line = lines[index], above = index > 0 && !isEmpty(index - 1) ? ending : [], below = index + 1 < lines.count && !isEmpty(index + 1) ? ending : []
        return insert(above + below, at: line.start..<line.end, caret: above.count, name, .writing)
    }

    // MARK: Lists

    /// How far a line is moved in, in spaces.
    static func depth(_ row: Letters) -> Int {
        var depth = 0
        for one in row { if one == 32 { depth += 1 } else if one == 9 { depth += 2 } else { break } }
        return depth
    }

    /// The parts of an item: the spaces before the mark, "-" or "12", "." or ")", the spaces behind it, and the box.
    struct Item {
        var indent: Letters, sign: Letters, point: Letters, space: Letters, box: Letters
        var number: Int? { Int(TextMoves.string(sign)) }
        var letters: Letters { indent + sign + point + space + box }
        /// Where the words of the item begin, which is how far its children are moved in.
        var width: Int { TextMoves.depth(indent) + sign.count + point.count + 1 }

        init?(_ row: Letters) {
            let mark = LineMark(row)
            guard mark.kind == .list else { return nil }
            var rest = row[..<mark.length]
            func take(_ isPart: (UInt16) -> Bool) -> Letters { let part = rest.prefix(while: isPart); rest = rest.dropFirst(part.count); return Letters(part) }
            indent = take { $0 == 32 || $0 == 9 }
            let digits = take { (48...57).contains($0) }
            if digits.isEmpty { sign = Letters(rest.prefix(1)); rest = rest.dropFirst(); point = [] }
            else { sign = digits; point = Letters(rest.prefix(1)); rest = rest.dropFirst() }
            space = take { $0 == 32 || $0 == 9 }
            box = Letters(rest)
        }

        /// The mark the next item gets.
        var next: Item {
            var new = self
            if let number { new.sign = Letters(String(number + 1).utf16) }
            if !box.isEmpty { new.box = Letters("[ ] ".utf16) }
            return new
        }
    }

    private func nextItem(_ index: Int, at caret: Int) -> TextMove? {
        let line = lines[index]
        guard let item = Item(letters(line)) else { return nil }
        if isBlank(words(line)..<line.end) {
            // One level out, and on the first level out of the list.
            guard !item.indent.isEmpty, let outer = parent(of: index) else { return endMark(index, "Return") }
            let range = list(around: index)
            var rows = rows(range)
            var new = outer.next
            new.space = [32]
            rows.rewrite(index - range.lowerBound, first: rows.rows[index - range.lowerBound].count, with: new.letters)
            count(&rows, from: index - range.lowerBound)
            return move(rows, over: range, "Return", .writing)
        }
        let range = list(around: index), at = index - range.lowerBound, cut = cut(at: caret, from: words(line), to: line.end)
        var rows = rows(range)
        rows.rows[at] = Letters(text[line.start..<cut.lowerBound])
        rows.rows.insert(item.next.letters + text[cut.upperBound..<line.end], at: at + 1)
        rows.from = (at + 1, item.next.letters.count); rows.to = rows.from
        count(&rows, from: at + 1)
        // The region is the old lines, the rows are one more.
        return move(rows, over: range, "Return", .writing)
    }

    /// The nearest item above that is less moved in.
    private func parent(of index: Int) -> Item? {
        let depth = Self.depth(letters(lines[index]))
        for other in stride(from: index - 1, through: 0, by: -1) {
            if isEmpty(other) { continue }
            let row = letters(lines[other]), its = Self.depth(row)
            if its < depth, lines[other].isList { return Item(row) }
            if its == 0 { return nil }
        }
        return nil
    }

    /// All lines of the list around an item, with what belongs to its items.
    func list(around index: Int) -> ClosedRange<Int> {
        func belongs(_ other: Int) -> Bool {
            guard lines.indices.contains(other), !lines[other].isCode || Self.depth(letters(lines[other])) > 0 else { return false }
            return lines[other].isList || !isEmpty(other) && Self.depth(letters(lines[other])) > 0
        }
        var from = index, to = index
        while belongs(from - 1) || isEmpty(from - 1) && belongs(from - 2) { from -= belongs(from - 1) ? 1 : 2 }
        while belongs(to + 1) || isEmpty(to + 1) && belongs(to + 2) { to += belongs(to + 1) ? 1 : 2 }
        return from...to
    }

    /// Sets the numbers right from a row on. The first number of a list stays what the author wrote.
    func count(_ rows: inout Rows, from first: Int) {
        var numbers: [Int: (number: Int, point: Letters)] = [:]
        for index in rows.rows.indices {
            guard var item = Item(rows.rows[index]) else { continue }
            let depth = Self.depth(item.indent), old = item.letters.count
            numbers = numbers.filter { $0.key <= depth }
            guard let number = item.number else { numbers[depth] = nil; continue }
            if let before = numbers[depth], before.point == item.point, index >= first, number != before.number + 1 {
                item.sign = Letters(String(before.number + 1).utf16)
                rows.rewrite(index, first: old, with: item.letters)
            }
            numbers[depth] = (item.number ?? number, item.point)
        }
    }

    // MARK: Back

    /// Takes back what Return made, or nil where a letter goes as always.
    public func back() -> TextMove? {
        guard selection.isEmpty else { return nil }
        let caret = selection.lowerBound, index = index(at: caret), line = lines[index]
        guard !line.isCode else { return nil }
        if line.mark.length > 0, caret == words(line) {
            switch line.mark.kind {
            case .list:
                let range = list(around: index), at = index - range.lowerBound
                var rows = rows(range)
                rows.rewrite(at, first: line.mark.length, with: [])
                count(&rows, from: at)
                return move(rows, over: range, "Delete", .writing)
            case .quote:
                // The innermost of several.
                var from = caret
                while from > line.start, text[from - 1] == 32 { from -= 1 }
                return insert([], at: max(line.start, from - 1)..<caret, "Delete", .writing)
            default: return insert([], at: line.start..<caret, "Delete", .writing)
            }
        }
        guard caret == line.start, index >= 2, line.mark.kind == .none, isEmpty(index - 1), !isEmpty(index - 2), !lines[index - 2].isCode else { return nil }
        let above = lines[index - 2]
        var from = above.end
        while from > words(above), Self.isSpace(text[from - 1]) { from -= 1 }
        let isLast = isEmpty(index)
        return insert(isLast ? [] : [32], at: from..<(isLast ? line.end : caret), "Delete", .writing)
    }

    // MARK: Tab

    /// Moves items in or out, with their children. Nil where the key does nothing.
    public func tab(isOut: Bool) -> TextMove? {
        let touched = touched, line = lines[touched.lowerBound]
        if line.isCode {
            guard isOut else { return insert([32, 32], at: selection.isEmpty ? selection : selection.lowerBound..<selection.lowerBound, "Tab", .writing) }
            var rows = rows(touched)
            for row in rows.rows.indices { rows.rewrite(row, first: rows.rows[row].prefix { $0 == 32 }.prefix(2).count, with: []) }
            return move(rows, over: touched, "Tab", .writing)
        }
        guard line.isList else { return nil }
        let range = list(around: touched.lowerBound)
        var rows = rows(range)
        let first = touched.lowerBound - range.lowerBound, depth = Self.depth(rows.rows[first])
        // What lies deeper goes along.
        var last = min(touched.upperBound, range.upperBound) - range.lowerBound
        while last + 1 < rows.rows.count, Self.depth(rows.rows[last + 1]) > depth { last += 1 }

        var wanted = 0, startsAnew = true
        if isOut {
            guard depth > 0 else { return nil }
            for row in rows.rows[..<first].reversed() where Item(row) != nil && Self.depth(row) < depth { wanted = Self.depth(row); break }
        } else {
            // An item needs one above it to lie in.
            for index in stride(from: first - 1, through: 0, by: -1) {
                guard let item = Item(rows.rows[index]) else { continue }
                let its = Self.depth(rows.rows[index])
                if its < depth { break }
                if its == depth { wanted = item.width; break }
                startsAnew = false
            }
            guard wanted > depth, LineMark(Letters(repeating: 32, count: wanted) + [45, 32]).level < 4 || LineMark(rows.rows[first]).level < 4 else { return nil }
        }
        for index in first...last {
            let row = rows.rows[index], old = row.prefix { $0 == 32 || $0 == 9 }.count
            guard old < row.count else { continue }
            rows.rewrite(index, first: old, with: Letters(repeating: 32, count: max(0, Self.depth(row) + wanted - depth)))
        }
        if !isOut, startsAnew, var item = Item(rows.rows[first]), item.number != nil {
            let old = item.letters.count
            item.sign = [49]
            rows.rewrite(first, first: old, with: item.letters)
        }
        count(&rows, from: first)
        return move(rows, over: range, isOut ? "Move Item Out" : "Move Item In", .formatting)
    }
}
