/// Marks around words and before lines: bold, italic, code, links, headings,
/// quotations, lists, and words hidden from readers.
extension TextMoves {
    /// One of several changes that make up a move.
    struct Edit {
        var range: Range<Int>
        var words: Letters
        /// Stands before the words it belongs to, so a place at it moves on.
        var isOpening = false
    }

    /// - Parameters:
    ///   - select: a place in the text after the move, or
    ///   - holding: what is selected before and stays so; otherwise the selection
    func move(_ edits: [Edit], select: Range<Int>? = nil, holding: Range<Int>? = nil, _ name: String, _ cause: TextMove.Cause = .formatting) -> TextMove? {
        let edits = edits.enumerated().sorted { ($0.element.range.lowerBound, $0.element.range.upperBound, $0.offset) < ($1.element.range.lowerBound, $1.element.range.upperBound, $1.offset) }.map(\.element)
        guard let first = edits.first, let end = edits.map(\.range.upperBound).max() else { return nil }
        var new = Letters(), at = first.range.lowerBound
        for edit in edits { new += text[at..<max(at, edit.range.lowerBound)]; new += edit.words; at = max(at, edit.range.upperBound) }
        func moved(_ place: Int) -> Int {
            var shift = 0
            for edit in edits {
                let range = edit.range
                if range.lowerBound > place || range.lowerBound == place && !(range.isEmpty ? edit.isOpening : false) { break }
                if range.upperBound <= place { shift += edit.words.count - range.count; continue }
                return range.lowerBound + shift + (edit.isOpening ? edit.words.count : min(place - range.lowerBound, edit.words.count))
            }
            return place + shift
        }
        let held = holding ?? selection, from = moved(held.lowerBound), to = held.isEmpty ? from : moved(held.upperBound)
        return move(first.range.lowerBound..<end, to: new, select: select ?? from..<max(from, to), name, cause)
    }

    // MARK: Typed around a selection

    /// What a mark does that is typed while words are selected. Nil where the
    /// letter simply takes their place.
    public func surround(with sign: Character, _ marks: QuoteMarks) -> TextMove? {
        guard !selection.isEmpty else { return nil }
        let pair: (String, String) = switch sign {
        case "\"": (marks.open, marks.close)
        case "'": (marks.innerOpen, marks.innerClose)
        case "(": ("(", ")")
        case "[": ("[", "]")
        case "*", "_", "`", "~": (String(sign), String(sign))
        default: ("", "")
        }
        guard !pair.0.isEmpty, !lines[touched].contains(where: \.isCode) else { return nil }
        let isEach = "*_`~".contains(sign)
        var parts = targets()
        if !isEach, let first = parts.first, let last = parts.last { parts = [first.lowerBound..<last.upperBound] }
        guard let first = parts.first, let last = parts.last else { return nil }
        let edits = parts.flatMap { [Edit(range: $0.lowerBound..<$0.lowerBound, words: Letters(pair.0.utf16), isOpening: true), Edit(range: $0.upperBound..<$0.upperBound, words: Letters(pair.1.utf16))] }
        let shift = pair.0.utf16.count, more = isEach ? (parts.count - 1) * 2 * shift : 0
        return move(edits, select: (first.lowerBound + shift)..<(last.upperBound + shift + more), sign == "\"" || sign == "'" ? "Quote" : "Mark")
    }

    /// The selected words of every line, without the marks before them and the spaces around them.
    func targets() -> [Range<Int>] {
        lines[touched].compactMap { line in
            guard !line.isCode else { return nil }
            let from = max(selection.lowerBound, words(line)), to = min(selection.upperBound, line.end)
            guard from < to else { return nil }
            let range = withoutSpaces(from..<to)
            return range.isEmpty ? nil : range
        }
    }

    // MARK: Bold and italic

    struct Span { let open: Range<Int>, close: Range<Int>; var inner: Range<Int> { open.upperBound..<close.lowerBound }; var isBold: Bool { open.count == 2 } }

    /// The bold and slanted passages of a line.
    func emphasis(_ line: Line) -> [Span] {
        struct Run { let sign: UInt16; var range: Range<Int>; let opens: Bool, closes: Bool }
        var open: [Run] = [], found: [Span] = [], at = words(line)
        let inert = inert(line)
        while at < line.end {
            let sign = text[at]
            if let skip = inert.first(where: { $0.contains(at) }) { at = skip.upperBound; continue }
            if sign == 0x5C { at += 2; continue }
            guard sign == 0x2A || sign == 0x5F else { at += 1; continue }
            var end = at
            while end < line.end, text[end] == sign { end += 1 }
            func isGap(_ place: Int) -> Bool { place < words(line) || place >= line.end || Self.isSpace(text[place]) }
            func isWord(_ place: Int) -> Bool { !isGap(place) && Self.isWordLetter(text, place) }
            var run = Run(sign: sign, range: at..<end, opens: !isGap(end) && (sign == 0x2A || !isWord(at - 1)), closes: !isGap(at - 1) && (sign == 0x2A || !isWord(end)))
            if run.closes {
                while !run.range.isEmpty, let index = open.lastIndex(where: { $0.sign == sign }) {
                    open.removeSubrange((index + 1)...)
                    let count = min(open[index].range.count, run.range.count) >= 2 ? 2 : 1, its = open[index].range
                    found.append(Span(open: (its.upperBound - count)..<its.upperBound, close: run.range.lowerBound..<(run.range.lowerBound + count)))
                    run.range = (run.range.lowerBound + count)..<run.range.upperBound
                    if its.count == count { open.removeLast() } else { open[index].range = its.lowerBound..<(its.upperBound - count) }
                }
            }
            if run.opens, !run.range.isEmpty { open.append(run) }
            at = end
        }
        return found
    }

    /// Puts the marks around the words, or takes them away.
    public func emphasise(isBold: Bool) -> TextMove? {
        let sign = Letters(repeating: 0x2A, count: isBold ? 2 : 1), name = isBold ? "Bold" : "Italic"
        func outside(_ range: Range<Int>, _ edits: inout [Edit]) {
            edits.append(Edit(range: range.lowerBound..<range.lowerBound, words: sign, isOpening: true))
            edits.append(Edit(range: range.upperBound..<range.upperBound, words: sign))
        }
        func taken(_ span: Span) -> [Edit] { [Edit(range: span.open, words: []), Edit(range: span.close, words: [])] }

        guard !selection.isEmpty else {
            let caret = selection.lowerBound, line = lines[index(at: caret)]
            guard !line.isCode, caret >= words(line), !isInert(caret, in: line) || caret == line.end else { return nil }
            if let span = emphasis(line).filter({ $0.isBold == isBold && $0.open.lowerBound <= caret && caret <= $0.close.upperBound }).min(by: { $0.inner.count < $1.inner.count }) {
                return move(taken(span), name)
            }
            if let word = word(at: caret) { var edits: [Edit] = []; outside(word, &edits); return move(edits, name) }
            // Nothing there yet: the marks wait for the words, and go again.
            let from = caret - sign.count, to = caret + sign.count
            func count(_ step: Int) -> Int { var at = step < 0 ? caret - 1 : caret, count = 0; while at >= line.start, at < line.end, text[at] == 0x2A { count += 1; at += step }; return count }
            let (left, right) = (count(-1), count(1))
            if left == right, isBold ? left >= 2 : left == 1 || left == 3 { return insert([], at: from..<to, name, .formatting) }
            return insert(sign + sign, at: caret..<caret, caret: sign.count, name, .formatting)
        }

        struct Part { var core: Range<Int>; let spans: [Span]; var around: Span? }
        let parts = targets().map { range -> Part in
            let spans = emphasis(lines[index(at: range.lowerBound)])
            var core = range
            // Marks that were selected with their words.
            while let span = spans.first(where: { [$0.open.lowerBound, $0.open.upperBound].contains(core.lowerBound) && [$0.close.lowerBound, $0.close.upperBound].contains(core.upperBound) && $0.inner != core }) {
                if span.isBold == isBold { return Part(core: span.inner, spans: spans, around: span) }
                core = span.inner
            }
            return Part(core: core, spans: spans, around: spans.first { $0.isBold == isBold && $0.inner.lowerBound <= core.lowerBound && core.upperBound <= $0.inner.upperBound })
        }
        guard let first = parts.first, let last = parts.last else { return nil }
        let isOff = parts.allSatisfy { $0.around != nil }
        var edits: [Edit] = []
        for part in parts {
            if isOff, let span = part.around {
                // The words before and after the chosen ones keep their marks.
                let before = withoutSpaces(span.inner.lowerBound..<part.core.lowerBound), after = withoutSpaces(part.core.upperBound..<span.inner.upperBound)
                func isOnlyMarks(_ range: Range<Int>) -> Bool { text[range].allSatisfy { $0 == 0x2A || $0 == 0x5F } }
                let mark = Letters(text[span.open])
                if isOnlyMarks(before) { edits.append(Edit(range: span.open, words: [])) } else { edits.append(Edit(range: before.upperBound..<before.upperBound, words: mark)) }
                if isOnlyMarks(after) { edits.append(Edit(range: span.close, words: [])) } else { edits.append(Edit(range: after.lowerBound..<after.lowerBound, words: mark, isOpening: true)) }
            } else if !isOff, part.around == nil {
                for span in part.spans where span.isBold == isBold && span.open.lowerBound >= part.core.lowerBound && span.close.upperBound <= part.core.upperBound { edits += taken(span) }
                outside(part.core, &edits)
            }
        }
        return move(edits, holding: first.core.lowerBound..<last.core.upperBound, name)
    }

    // MARK: Code

    public func code() -> TextMove? {
        let touched = touched, first = lines[touched.lowerBound], last = lines[touched.upperBound]
        if first.isCode {
            // The fences around the block go.
            var from = touched.lowerBound, to = touched.upperBound
            while from > 0, lines[from - 1].isCode { from -= 1 }
            while to + 1 < lines.count, lines[to + 1].isCode { to += 1 }
            func isFence(_ index: Int) -> Bool { let row = letters(lines[index]).drop { $0 == 32 }; return row.starts(with: [0x60, 0x60, 0x60]) || row.starts(with: [0x7E, 0x7E, 0x7E]) }
            guard to > from, isFence(from), isFence(to) else { return nil }
            let end = to - 1 > from ? lines[to - 1].end : lines[to].start
            return move([Edit(range: first.start == lines[from].start && from == to ? first.start..<first.start : lines[from].start..<lines[from].next, words: []), Edit(range: end..<lines[to].end, words: [])], "Code")
        }
        if touched.count > 1 || isEmpty(touched.lowerBound) {
            let fence: Letters = [0x60, 0x60, 0x60]
            return move([Edit(range: first.start..<first.start, words: fence + ending, isOpening: true), Edit(range: last.end..<last.end, words: ending + fence)],
                        select: isEmpty(touched.lowerBound) && touched.count == 1 ? (first.start + 3 + ending.count)..<(first.start + 3 + ending.count) : nil, "Code")
        }
        let caret = selection.lowerBound
        if let span = inert(first).first(where: { text[$0.lowerBound] == 0x60 && $0.lowerBound <= caret && selection.upperBound <= $0.upperBound && text[$0.upperBound - 1] == 0x60 && $0.count > 2 }) {
            let count = text[span].prefix { $0 == 0x60 }.count
            guard span.count > 2 * count else { return nil }
            return move([Edit(range: span.lowerBound..<(span.lowerBound + count), words: []), Edit(range: (span.upperBound - count)..<span.upperBound, words: [])], "Code")
        }
        guard let range = selection.isEmpty ? word(at: caret) : targets().first else { return insert([0x60, 0x60], at: caret..<caret, caret: 1, "Code", .formatting) }
        return move([Edit(range: range.lowerBound..<range.lowerBound, words: [0x60], isOpening: true), Edit(range: range.upperBound..<range.upperBound, words: [0x60])], "Code")
    }

    // MARK: Links

    struct Link { let whole: Range<Int>, words: Range<Int>, address: Range<Int> }

    func link(at place: Int) -> Link? {
        let line = lines[index(at: place)]
        guard !line.isCode else { return nil }
        for part in inert(line) where text[part.lowerBound] == 0x28 && part.lowerBound > line.start && text[part.lowerBound - 1] == 0x5D && text[part.upperBound - 1] == 0x29 {
            var at = part.lowerBound - 1, depth = 0
            while at >= words(line) {
                if text[at] == 0x5D { depth += 1 } else if text[at] == 0x5B { depth -= 1; if depth == 0 { break } }
                at -= 1
            }
            guard at >= words(line) else { continue }
            if (at...part.upperBound).contains(place) {
                return Link(whole: at..<part.upperBound, words: (at + 1)..<(part.lowerBound - 1), address: (part.lowerBound + 1)..<(part.upperBound - 1))
            }
        }
        return nil
    }

    /// "[words](|)", or the address of the link one stands in.
    public func link() -> TextMove? {
        if let link = link(at: selection.lowerBound), selection.upperBound <= link.whole.upperBound {
            return TextMove(range: link.address.lowerBound..<link.address.lowerBound, replacement: "", selection: link.address, name: "Link", cause: .formatting)
        }
        guard touched.count == 1, !lines[touched.lowerBound].isCode else { return nil }
        guard let range = selection.isEmpty ? word(at: selection.lowerBound) : targets().first else {
            return selection.isEmpty ? insert(Letters("[]()".utf16), at: selection, caret: 1, "Link", .formatting) : nil
        }
        let place = range.upperBound + 3
        return move([Edit(range: range.lowerBound..<range.lowerBound, words: [0x5B], isOpening: true), Edit(range: range.upperBound..<range.upperBound, words: Letters("]()".utf16))],
                    select: place..<place, "Link")
    }

    /// Makes the selected words a link to an address that is pasted over them.
    public func link(to address: String) -> TextMove? {
        guard touched.count == 1, !lines[touched.lowerBound].isCode, let range = targets().first, link(at: selection.lowerBound) == nil,
              let address = Self.address(address), Self.address(Self.string(text[range])) == nil else { return nil }
        let end = range.upperBound + address.utf16.count + 4
        return move([Edit(range: range.lowerBound..<range.lowerBound, words: [0x5B], isOpening: true), Edit(range: range.upperBound..<range.upperBound, words: Letters("](\(address))".utf16))],
                    select: end..<end, "Paste Link")
    }

    /// A text that is one address and nothing else.
    public static func address(_ words: String) -> String? {
        let words = words.trimmingPrefix { $0.isWhitespace }.reversed().drop { $0.isWhitespace }.reversed(), text = String(words), low = text.lowercased()
        guard ["https://", "http://", "mailto:", "nostr:"].contains(where: { low.hasPrefix($0) && low.count > $0.count }), text.utf16.count < 4_000,
              !text.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "\"" }) else { return nil }
        // A single bracket would end the link too early.
        return text.replacing("(", with: "%28").replacing(")", with: "%29")
    }

    // MARK: Marks before lines

    private func rewrite(_ name: String, _ new: (Line, Letters) -> Letters) -> TextMove? {
        let touched = touched
        guard !lines[touched].contains(where: \.isCode) else { return nil }
        var rows = rows(touched)
        for index in rows.rows.indices {
            let line = lines[touched.lowerBound + index]
            if touched.count > 1, isEmpty(touched.lowerBound + index) { continue }
            rows.rewrite(index, first: line.mark.length, with: new(line, Letters(rows.rows[index].prefix(line.mark.length))))
        }
        return move(rows, over: touched, name, .formatting)
    }

    private func isAll(_ kind: (Line) -> Bool) -> Bool {
        let marked = touched.filter { !isEmpty($0) || touched.count == 1 }
        return !marked.isEmpty && marked.allSatisfy { kind(lines[$0]) }
    }

    /// - Parameter level: 0 for none; the same level again takes the mark away.
    public func heading(_ level: Int) -> TextMove? {
        let isOff = level == 0 || isAll { $0.mark.kind == .heading(level) }
        return rewrite(level == 0 ? "No Heading" : "Heading") { line, old in
            if isOff { if case .heading = line.mark.kind { return [] }; return old }
            return Letters(repeating: 35, count: level) + [32]
        }
    }

    public func quotation() -> TextMove? {
        let isOff = isAll { $0.mark.kind == .quote }, touched = touched
        guard !lines[touched].contains(where: \.isCode) else { return nil }
        var rows = rows(touched)
        for index in rows.rows.indices {
            let row = rows.rows[index]
            if isOff {
                var count = row.first == 62 ? 1 : 0
                if count == 1, row.count > 1, row[1] == 32 { count = 2 }
                rows.rewrite(index, first: count, with: [])
            } else if touched.count > 1, isEmpty(touched.lowerBound + index) { rows.rewrite(index, first: row.count, with: [62]) } // One quotation, not several.
            else { rows.rewrite(index, first: 0, with: [62, 32]) }
        }
        return move(rows, over: touched, "Quotation", .formatting)
    }

    public enum List: Sendable { case bullets, numbers, tasks }

    public func list(_ list: List) -> TextMove? {
        func its(_ line: Line) -> List? {
            guard line.isList, let item = Item(letters(line)) else { return nil }
            return !item.box.isEmpty ? .tasks : item.number != nil ? .numbers : .bullets
        }
        let isOff = isAll { its($0) == list }
        var number = 0
        return rewrite("List") { line, old in
            if isOff { return [] }
            number += 1
            let indent = line.isList ? Letters(old.prefix { $0 == 32 || $0 == 9 }) : []
            return switch list {
            case .bullets: indent + [45, 32]
            case .numbers: indent + Letters("\(number). ".utf16)
            case .tasks: indent + Letters("- [ ] ".utf16)
            }
        }
    }

    // MARK: Hidden from readers

    /// "<!-- words -->" around the chosen words or the paragraph, and off again.
    public func hide() -> TextMove? {
        let open = Letters("<!-- ".utf16), close = Letters(" -->".utf16), touched = touched
        guard !lines[touched].contains(where: \.isCode) else { return nil }
        func hidden(_ index: Int) -> Range<Int>? {
            let line = lines[index]
            // Marks and all, a hidden line begins with the sign itself.
            return inert(line).first { text[$0.lowerBound] == 0x3C && $0.lowerBound <= max(selection.lowerBound, line.start) && min(selection.upperBound, line.end) <= $0.upperBound && $0.count >= 7 }
        }
        let filled = touched.filter { !isEmpty($0) }
        guard !filled.isEmpty else { return nil }
        if filled.allSatisfy({ hidden($0) != nil }) {
            return move(filled.compactMap(hidden).flatMap { range -> [Edit] in
                let from = range.lowerBound + 4 + (text[range.lowerBound + 4] == 32 ? 1 : 0), to = range.upperBound - 3
                return [Edit(range: range.lowerBound..<from, words: []), Edit(range: max(from, to - (text[to - 1] == 32 ? 1 : 0))..<range.upperBound, words: [])]
            }, "Show to Readers")
        }
        let parts = filled.compactMap { index -> Range<Int>? in
            let line = lines[index]
            // Lines that are chosen as a whole are hidden with their marks.
            let isWhole = selection.isEmpty || selection.lowerBound <= words(line) && selection.upperBound >= line.end
            let range = withoutSpaces(isWhole ? line.start..<line.end : max(selection.lowerBound, line.start)..<min(selection.upperBound, line.end))
            guard !range.isEmpty, !Self.string(text[range]).contains("--") else { return nil }
            return range
        }
        guard parts.count == filled.count else { return nil }
        return move(parts.flatMap { [Edit(range: $0.lowerBound..<$0.lowerBound, words: open, isOpening: true), Edit(range: $0.upperBound..<$0.upperBound, words: close)] }, "Hide from Readers")
    }
}
