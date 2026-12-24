/// The sentences of a text, each with the spaces and line ends behind it, so that
/// together they are the text, unit for unit.
public struct TextUnit: Equatable, Sendable {
    /// What one reads, with the sign of its line before it. UTF-16.
    public let words: Range<Int>
    /// Up to where the next one begins.
    public let end: Int
    public var all: Range<Int> { words.lowerBound..<end }
    public var gap: Range<Int> { words.upperBound..<end }

    static func isBlank(_ one: UInt16) -> Bool { one == 32 || one == 9 || one == 10 || one == 13 || one == 0xA0 }

    public static func all(in text: [UInt16]) -> [TextUnit] {
        var starts: [Range<Int>] = [], line = 0, fence: UInt16 = 0
        while line < text.count {
            var end = line
            while end < text.count, text[end] != 10, text[end] != 13 { end += 1 }
            let row = Array(text[line..<end])
            if row.contains(where: { !isBlank($0) }) {
                let mark = row.prefix(3)
                let isFence = mark.count == 3 && (mark.allSatisfy { $0 == 96 } || mark.allSatisfy { $0 == 126 })
                if isFence || fence != 0 {
                    // Code is taken by its lines.
                    if isFence { fence = fence == 0 ? row[0] : fence == row[0] ? 0 : fence }
                    starts.append(line..<end)
                } else {
                    let sentences = Sentences.ranges(in: row, from: LineMark(row).length)
                    if sentences.isEmpty { starts.append(line..<end) }
                    for (place, one) in sentences.enumerated() {
                        starts.append((line + (place == 0 ? 0 : one.lowerBound))..<(line + one.upperBound))
                    }
                }
            }
            line = end
            while line < text.count, text[line] == 10 || text[line] == 13 { line += 1 }
        }
        return starts.enumerated().map { place, one in
            var last = one.upperBound
            while last > one.lowerBound, isBlank(text[last - 1]) { last -= 1 }
            return TextUnit(words: one.lowerBound..<last, end: place + 1 < starts.count ? starts[place + 1].lowerBound : text.count)
        }
    }
}

/// What happened to a text between then and now, sentence by sentence, and how
/// each of it can be taken back.
public struct SentenceDiff: Sendable {
    public enum Kind: Equatable, Sendable { case same, new, gone, changed, moved }

    /// A stretch of a changed sentence.
    public struct Part: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case same, new, gone }
        public let kind: Kind
        public let words: [UInt16]
    }

    /// One sentence, in the order of reading: what is gone stands where it stood.
    public struct Item: Equatable, Sendable {
        public let kind: Kind
        /// Which sentence it was then, and which it is now.
        public let then: Int?, now: Int?
    }

    /// Replaces a stretch of the text as it is now.
    public struct Repair: Equatable, Sendable {
        public let range: Range<Int>
        public let words: [UInt16]
    }

    public let then: [UInt16], now: [UInt16]
    public let unitsThen: [TextUnit], unitsNow: [TextUnit]
    public private(set) var items: [Item] = []

    public init(then: [UInt16], now: [UInt16]) {
        (self.then, self.now) = (then, now)
        unitsThen = TextUnit.all(in: then); unitsNow = TextUnit.all(in: now)
        items = Self.compare(unitsThen.map { Array(then[$0.words]) }, unitsNow.map { Array(now[$0.words]) })
    }

    public func count(_ kind: Kind) -> Int { items.lazy.filter { $0.kind == kind }.count }
    /// Everything that can be put back or taken out.
    public var changes: [Int] { items.indices.filter { items[$0].kind != .same && items[$0].kind != .moved } }

    // MARK: Finding what happened

    static func compare(_ old: [[UInt16]], _ new: [[UInt16]]) -> [Item] {
        // Most of a text is the same before and after what changed.
        var first = 0, last = 0
        while first < old.count, first < new.count, old[first] == new[first] { first += 1 }
        while last < old.count - first, last < new.count - first, old[old.count - 1 - last] == new[new.count - 1 - last] { last += 1 }
        var items = (0..<first).map { Item(kind: .same, then: $0, now: $0) }
        items += middle(old, first..<(old.count - last), new, first..<(new.count - last))
        items += (0..<last).reversed().map { Item(kind: .same, then: old.count - 1 - $0, now: new.count - 1 - $0) }
        return items
    }

    private static func middle(_ old: [[UInt16]], _ inOld: Range<Int>, _ new: [[UInt16]], _ inNew: Range<Int>) -> [Item] {
        guard !inOld.isEmpty || !inNew.isEmpty else { return [] }
        var numbers: [[UInt16]: Int] = [:]
        func number(_ words: [UInt16]) -> Int { if let known = numbers[words] { return known }; numbers[words] = numbers.count; return numbers.count - 1 }
        let before = inOld.map { number(old[$0]) }, after = inNew.map { number(new[$0]) }
        var gone = Set<Int>(), came = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let place, _, _): gone.insert(place + inOld.lowerBound)
            case .insert(let place, _, _): came.insert(place + inNew.lowerBound)
            }
        }
        // The same sentence somewhere else has moved.
        var waiting: [[UInt16]: [Int]] = [:]
        for place in gone.sorted() { waiting[old[place], default: []].append(place) }
        var movedFrom: [Int: Int] = [:]
        for place in came.sorted() where waiting[new[place]]?.isEmpty == false { movedFrom[place] = waiting[new[place]]!.removeFirst() }
        gone.subtract(movedFrom.values)
        let leftBehind = Set(movedFrom.values)

        var items: [Item] = [], a = inOld.lowerBound, b = inNew.lowerBound
        while a < inOld.upperBound || b < inNew.upperBound {
            var went: [Int] = [], arrived: [Int] = []
            while a < inOld.upperBound, gone.contains(a) || leftBehind.contains(a) { if gone.contains(a) { went.append(a) }; a += 1 }
            while b < inNew.upperBound, came.contains(b) { arrived.append(b); b += 1 }
            items += pair(went, arrived, old, new, movedFrom)
            if a < inOld.upperBound, b < inNew.upperBound { items.append(Item(kind: .same, then: a, now: b)); a += 1; b += 1 }
        }
        return items
    }

    /// Of what went and what came at one place, the pairs that are one sentence.
    private static func pair(_ went: [Int], _ arrived: [Int], _ old: [[UInt16]], _ new: [[UInt16]], _ movedFrom: [Int: Int]) -> [Item] {
        var items: [Item] = [], next = 0
        let words = went.map { WordRow.words(in: old[$0]) }
        for place in arrived {
            if let from = movedFrom[place] { items.append(Item(kind: .moved, then: from, now: place)); continue }
            let these = WordRow.words(in: new[place])
            // Far apart, nobody would call it the same sentence.
            if let found = (next..<min(went.count, next + 12)).first(where: { WordRow.areAlike(words[$0], these) }) {
                items += went[next..<found].map { Item(kind: .gone, then: $0, now: nil) }
                items.append(Item(kind: .changed, then: went[found], now: place))
                next = found + 1
            } else { items.append(Item(kind: .new, then: nil, now: place)) }
        }
        // What is gone stands before what came in its place.
        let rest = went[min(next, went.count)...].map { Item(kind: .gone, then: $0, now: nil) }
        let tail = items.lastIndex { $0.kind != .new }.map { $0 + 1 } ?? 0
        items.insert(contentsOf: rest, at: tail)
        return items
    }

    /// What is the same and what isn't inside a changed sentence.
    public func parts(of item: Item) -> [Part] {
        switch (item.kind, item.then, item.now) {
        case (.changed, let old?, let new?): return WordRow.parts(Array(then[unitsThen[old].words]), Array(now[unitsNow[new].words]))
        case (.gone, let old?, _): return [Part(kind: .gone, words: Array(then[unitsThen[old].words]))]
        case (.new, _, let new?): return [Part(kind: .new, words: Array(now[unitsNow[new].words]))]
        case (_, _, let new?): return [Part(kind: .same, words: Array(now[unitsNow[new].words]))]
        default: return []
        }
    }

    // MARK: Both at once

    /// The text with everything that went still in it, and which stretch of it belongs to which item.
    public func page() -> (text: [UInt16], places: [Range<Int>], parts: [(range: Range<Int>, kind: Part.Kind)]) {
        var text: [UInt16] = Array(now[..<(unitsNow.first?.words.lowerBound ?? now.count)]), places: [Range<Int>] = [], marks: [(Range<Int>, Part.Kind)] = []
        for (place, item) in items.enumerated() {
            let start = text.count
            for part in parts(of: item) {
                let from = text.count
                text += part.words
                if part.kind != .same { marks.append((from..<text.count, part.kind)) }
            }
            places.append(start..<text.count)
            text += gap(after: place)
        }
        return (text, places, marks)
    }

    /// The spaces and line ends behind an item, as long as all that went is there again.
    private func gap(after place: Int) -> ArraySlice<UInt16> {
        let item = items[place], next = place + 1 < items.count ? items[place + 1] : nil
        guard let new = item.now else {
            let old = then[unitsThen[item.then!].gap]
            // Without a line end of its own, it takes over what stood there.
            if hasLineEnd(old) || next == nil || next?.then == item.then! + 1 { return old }
            let before = items[..<place].last { $0.now != nil }.map { now[unitsNow[$0.now!].gap] }
            return before.map(hasLineEnd) == true ? before! : old.isEmpty ? [32] : old
        }
        // Where something went behind it, it stood as it stood then.
        if next?.kind == .gone, let old = next?.then, old > 0 { return then[unitsThen[old - 1].gap] }
        return now[unitsNow[new].gap]
    }

    private func hasLineEnd(_ gap: ArraySlice<UInt16>) -> Bool { gap.contains { $0 == 10 || $0 == 13 } }

    // MARK: Putting back

    /// One change taken back: what is gone comes again, a changed sentence gets its
    /// old words, a new one goes.
    public func putBack(_ place: Int) -> Repair? {
        guard items.indices.contains(place) else { return nil }
        let item = items[place]
        let before = items[..<place].lastIndex { $0.now != nil }, after = items[(place + 1)...].firstIndex { $0.now != nil }
        switch item.kind {
        case .same, .moved: return nil
        case .changed: return Repair(range: unitsNow[item.now!].words, words: Array(then[unitsThen[item.then!].words]))
        case .gone:
            let old = unitsThen[item.then!], words = Array(then[old.words])
            var gap = then[old.gap]
            let isFollowed = after.map { items[$0].then == item.then! + 1 } ?? (item.then! + 1 == unitsThen.count)
            guard let before else {
                if after != nil, gap.isEmpty { gap = [10, 10] }
                let start = unitsNow.first?.words.lowerBound ?? now.count
                return Repair(range: start..<start, words: words + gap)
            }
            let there = unitsNow[items[before].now!].gap
            if !isFollowed, hasLineEnd(now[there]), !hasLineEnd(gap) { gap = now[there] }
            if after != nil, gap.isEmpty { gap = there.isEmpty ? [32] : now[there] }
            var bridge = item.then! > 0 ? then[unitsThen[item.then! - 1].gap] : []
            if bridge.isEmpty { bridge = there.isEmpty ? [10, 10] : now[there] }
            return Repair(range: there, words: bridge + words + gap)
        case .new:
            let new = unitsNow[item.now!], gap = now[new.gap]
            guard let before else { return Repair(range: new.all, words: []) }
            let there = unitsNow[items[before].now!].gap
            var bridge = now[there]
            if let old = items[before].then, after.map({ items[$0].then == old + 1 }) ?? (old + 1 == unitsThen.count) { bridge = then[unitsThen[old].gap] }
            else if after == nil || hasLineEnd(gap) && !hasLineEnd(bridge) { bridge = gap }
            return Repair(range: there.lowerBound..<new.end, words: Array(bridge))
        }
    }

    public static func apply(_ repair: Repair, to text: [UInt16]) -> [UInt16] { Array(text[..<repair.range.lowerBound]) + repair.words + text[repair.range.upperBound...] }

    // MARK: In words

    /// "four sentences new, one changed, three gone"
    public var summary: String {
        var said: [String] = []
        for (kind, word) in [(Kind.new, "new"), (.changed, "changed"), (.gone, "gone"), (.moved, "moved")] {
            let count = count(kind)
            guard count > 0 else { continue }
            said.append(Self.inWords(count) + (said.isEmpty ? count == 1 ? " sentence " : " sentences " : " ") + word)
        }
        return said.isEmpty ? "nothing has changed" : said.joined(separator: ", ")
    }

    /// Numbers up to twelve in words, as in a book.
    public static func inWords(_ number: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
        return words.indices.contains(number) ? words[number] : "\(number)"
    }
}

/// A sentence as its words and what stands between them.
enum WordRow {
    static func isLetter(_ one: UInt16) -> Bool {
        if one < 0x80 { return (48...57).contains(one) || (65...90).contains(one) || (97...122).contains(one) }
        if one == 0x2019 || (0xD800...0xDFFF).contains(one) { return true }
        return Unicode.Scalar(one).map { $0.properties.isAlphabetic || $0.properties.generalCategory == .nonspacingMark || $0.properties.numericType != nil } ?? false
    }

    /// Words, and every other sign for itself. Spaces stick together.
    static func pieces(in row: [UInt16]) -> [ArraySlice<UInt16>] {
        var out: [ArraySlice<UInt16>] = [], place = 0
        while place < row.count {
            let start = place
            if isLetter(row[place]) {
                while place < row.count, isLetter(row[place]) || row[place] == 39 && place + 1 < row.count && isLetter(row[place + 1]) { place += 1 }
            } else if TextUnit.isBlank(row[place]) { while place < row.count, TextUnit.isBlank(row[place]) { place += 1 } } else { place += 1 }
            out.append(row[start..<place])
        }
        return out
    }

    static func words(in row: [UInt16]) -> [ArraySlice<UInt16>] { pieces(in: row).filter { isLetter($0.first!) } }

    /// At least half of the words are the same, in the same order.
    static func areAlike(_ one: [ArraySlice<UInt16>], _ other: [ArraySlice<UInt16>]) -> Bool {
        let longer = max(one.count, other.count)
        guard longer > 0, min(one.count, other.count) * 2 >= longer else { return false }
        let went = other.difference(from: one).removals.count
        return (one.count - went) * 2 >= longer
    }

    static func parts(_ old: [UInt16], _ new: [UInt16]) -> [SentenceDiff.Part] {
        let before = pieces(in: old), after = pieces(in: new), change = after.difference(from: before)
        let gone = Set(change.removals.map { if case .remove(let place, _, _) = $0 { place } else { -1 } })
        let came = Set(change.insertions.map { if case .insert(let place, _, _) = $0 { place } else { -1 } })
        var row: [(SentenceDiff.Part.Kind, [UInt16])] = [], a = 0, b = 0
        func add(_ kind: SentenceDiff.Part.Kind, _ words: ArraySlice<UInt16>) {
            if row.last?.0 == kind { row[row.count - 1].1 += words } else { row.append((kind, Array(words))) }
        }
        while a < before.count || b < after.count {
            // A space between two words that were replaced is replaced with them.
            var went: [UInt16] = [], arrived: [UInt16] = []
            while a < before.count || b < after.count {
                if a < before.count, gone.contains(a) { went += before[a]; a += 1; continue }
                if b < after.count, came.contains(b) { arrived += after[b]; b += 1; continue }
                guard !went.isEmpty, !arrived.isEmpty, a < before.count, b < after.count, before[a].allSatisfy(TextUnit.isBlank), gone.contains(a + 1) || came.contains(b + 1) else { break }
                went += before[a]; arrived += after[b]; a += 1; b += 1
            }
            if !went.isEmpty { add(.gone, went[...]) }
            if !arrived.isEmpty { add(.new, arrived[...]) }
            if a < before.count, b < after.count { add(.same, after[b]); a += 1; b += 1 }
        }
        return row.map { SentenceDiff.Part(kind: $0.0, words: $0.1) }
    }
}
