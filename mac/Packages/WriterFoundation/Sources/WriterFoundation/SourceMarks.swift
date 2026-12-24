import Foundation

/// Words in a text that weren't typed here, and where they came from.
public struct SourceMark: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case pasted, dictated, before, elsewhere
        /// Said by the author.
        case quotation, source, help, broughtIn
    }
    public var id: UUID
    /// Bytes of the text.
    public var range: Range<Int>
    public var kind: Kind
    /// Seconds since 1970, if it is known.
    public var when: Double?
    /// The app they were copied in, or what the author says about it.
    public var from: String?
    public var link: String?

    public init(id: UUID = UUID(), range: Range<Int>, kind: Kind, when: Double?, from: String? = nil, link: String? = nil) {
        (self.id, self.range, self.kind, self.when, self.from, self.link) = (id, range, kind, when, from, link)
    }

    fileprivate func at(_ range: Range<Int>, isNew: Bool = false) -> SourceMark { var one = self; one.range = range; if isNew { one.id = UUID() }; return one }
    /// Two halves that touch again are one. What is dictated comes in pieces.
    fileprivate func joins(_ next: SourceMark) -> Bool {
        guard range.upperBound == next.range.lowerBound, kind == next.kind, from == next.from, link == next.link else { return false }
        return when == next.when || kind == .dictated && abs((when ?? 0) - (next.when ?? 0)) < 600
    }
}

/// All of them in one text, moved along with every edit.
public struct SourceMarks: Codable, Equatable, Sendable {
    /// In the order of the text; they never overlap.
    public private(set) var marks: [SourceMark]
    /// SHA-256 of the text they belong to, as it was when they were written down.
    public var digest: Data?

    /// Words that were taken out, with their marks, so that they keep them on their way back.
    public struct Carried: Equatable, Sendable {
        public private(set) var words: Data, marks: [SourceMark], place: Int
    }
    private var carried: [Carried] = []
    private enum CodingKeys: String, CodingKey { case marks, digest }
    public static func == (a: SourceMarks, b: SourceMarks) -> Bool { a.marks == b.marks && a.digest == b.digest }

    public init(_ marks: [SourceMark] = [], digest: Data? = nil) { self.marks = []; self.digest = digest; self.marks = Self.tidy(marks) }

    /// The words that were in a file before the app saw it for the first time.
    public static func foundHere(bytes: Int, at now: Double) -> SourceMarks {
        SourceMarks(bytes > 0 ? [SourceMark(range: 0..<bytes, kind: .before, when: now)] : [])
    }

    // MARK: Following the edits

    /// One edit: `gone` stood at `place` and `come` stands there now.
    public mutating func edit(at place: Int, gone: Data, come: Data, origin: EditOrigin, now: Double, from: String? = nil) {
        // An undo may name more than it changes.
        var head = 0, tail = 0
        let shorter = min(gone.count, come.count)
        if shorter > 0 {
            let old = [UInt8](gone), new = [UInt8](come)
            while head < shorter, old[head] == new[head] { head += 1 }
            while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
            // Never through the middle of a character.
            while head > 0, head < old.count && old[head] & 0xC0 == 0x80 || head < new.count && new[head] & 0xC0 == 0x80 { head -= 1 }
            while tail > 0, old[old.count - tail] & 0xC0 == 0x80 || new[new.count - tail] & 0xC0 == 0x80 { tail -= 1 }
            // Where sentences are compared, whole lines are: two that changed places may end alike.
            if head + tail < shorter, Self.compares(origin), known(Data(new[head..<(new.count - tail)])) == nil {
                while head > 0, new[head - 1] != 10 { head -= 1 }
                while tail > 0, new[new.count - tail - 1] != 10 { tail -= 1 }
            }
        }
        let place = place + head
        let gone = Data(gone.dropFirst(head).dropLast(tail)), come = Data(come.dropFirst(head).dropLast(tail))
        let old = place..<(place + gone.count), delta = come.count - gone.count
        guard !gone.isEmpty || !come.isEmpty else { return }

        let inside = pieces(in: old)
        if !gone.isEmpty { remember(Carried(words: gone, marks: inside, place: place)) }
        var next: [SourceMark] = []
        for mark in marks {
            if mark.range.upperBound <= old.lowerBound { next.append(mark); continue }
            if mark.range.lowerBound >= old.upperBound { next.append(mark.at((mark.range.lowerBound + delta)..<(mark.range.upperBound + delta))); continue }
            var isSecond = false
            if mark.range.lowerBound < old.lowerBound { next.append(mark.at(mark.range.lowerBound..<old.lowerBound)); isSecond = true }
            if mark.range.upperBound > old.upperBound { next.append(mark.at((old.upperBound + delta)..<(mark.range.upperBound + delta), isNew: isSecond)) }
        }
        if !come.isEmpty { next += marksOf(come, instead: gone, inside, origin, now, from).map { $0.at(($0.range.lowerBound + place)..<($0.range.upperBound + place)) } }
        marks = Self.tidy(next)
    }

    private static func compares(_ origin: EditOrigin) -> Bool {
        switch origin {
        case .directNativeInput, .nativeIMEUpdate, .nativeIMECommit, .cut, .pasteExternal, .drop: false
        case .knownAssistance(let kind): kind == .grammar || kind == .spelling || kind == .completion
        case .internalMove, .internalCopy, .undo, .redo, .formatting, .findReplace, .recover, .unknown, .externalReload: true
        }
    }

    /// The marks of words that arrive, counted from their first byte.
    private func marksOf(_ come: Data, instead gone: Data, _ inside: [SourceMark], _ origin: EditOrigin, _ now: Double, _ from: String?) -> [SourceMark] {
        func all(_ kind: SourceMark.Kind) -> [SourceMark] { [SourceMark(range: 0..<come.count, kind: kind, when: now, from: from)] }
        switch origin {
        case .directNativeInput, .nativeIMEUpdate, .nativeIMECommit, .cut: return []
        case .pasteExternal, .drop: return all(.pasted)
        case .knownAssistance(.dictation): return all(.dictated)
        case .knownAssistance(.generated), .knownAssistance(.translation): return all(.help)
        case .internalMove, .internalCopy, .undo, .redo:
            return known(come) ?? Self.follow(inside, from: gone, to: come, new: nil)
        case .knownAssistance, .formatting, .findReplace, .recover, .unknown: return Self.follow(inside, from: gone, to: come, new: nil)
        case .externalReload: return Self.follow(inside, from: gone, to: come, new: SourceMark(range: 0..<0, kind: .elsewhere, when: now, from: from))
        }
    }

    /// Words that were seen before, newest first.
    private func known(_ come: Data) -> [SourceMark]? {
        for one in carried.reversed() {
            if one.words == come { return one.marks }
            if one.words.count > come.count, let found = one.words.range(of: come) { return Self.cut(one.marks, to: found) }
        }
        var found: [SourceMark] = []
        for one in carried.reversed() where one.words.count < come.count {
            guard let place = come.range(of: one.words), !found.contains(where: { $0.range.overlaps(place) }) else { continue }
            found += one.marks.map { $0.at(($0.range.lowerBound + place.lowerBound)..<($0.range.upperBound + place.lowerBound)) }
        }
        return found.isEmpty ? nil : found
    }

    /// Words that stay keep their marks, wherever they stand now. New ones get `new`.
    static func follow(_ marks: [SourceMark], from gone: Data, to come: Data, new: SourceMark?) -> [SourceMark] {
        guard !marks.isEmpty && !gone.isEmpty || new != nil else { return [] }
        let old = String(decoding: gone, as: UTF8.self), now = String(decoding: come, as: UTF8.self)
        let diff = SentenceDiff(then: Array(old.utf16), now: Array(now.utf16))
        let before = Self.bytes(diff.then), after = Self.bytes(diff.now)
        var out: [SourceMark] = []
        for item in diff.items {
            guard let place = item.now else { continue }
            var at = diff.unitsNow[place].words.lowerBound, from = item.then.map { diff.unitsThen[$0].words.lowerBound } ?? 0
            for part in item.kind == .changed ? diff.parts(of: item) : [SentenceDiff.Part(kind: item.kind == .new ? .new : .same, words: Array(diff.now[diff.unitsNow[place].words]))] {
                switch part.kind {
                case .gone: from += part.words.count
                case .new:
                    if let new { out.append(new.at(after[at]..<after[at + part.words.count], isNew: true)) }
                    at += part.words.count
                case .same:
                    let shift = after[at] - before[from]
                    out += cut(marks, to: before[from]..<before[from + part.words.count], keepsPlace: true).map { $0.at(($0.range.lowerBound + shift)..<($0.range.upperBound + shift)) }
                    at += part.words.count; from += part.words.count
                }
            }
        }
        return out
    }

    /// The byte that belongs to every position.
    private static func bytes(_ text: [UInt16]) -> [Int] {
        var out = [0], sum = 0
        out.reserveCapacity(text.count + 1)
        for (place, one) in text.enumerated() {
            if one < 0x80 { sum += 1 } else if one < 0x800 { sum += 2 }
            else if UTF16.isLeadSurrogate(one), place + 1 < text.count, UTF16.isTrailSurrogate(text[place + 1]) { sum += 4 }
            else if !(UTF16.isTrailSurrogate(one) && place > 0 && UTF16.isLeadSurrogate(text[place - 1])) { sum += 3 }
            out.append(sum)
        }
        return out
    }

    /// The file was changed while nobody looked. With the words as they were, everything finds its place;
    /// without them, nobody can say more than that these words were here.
    public mutating func comesBack(from old: Data?, to new: Data, now: Double) {
        guard let old else { self = .foundHere(bytes: new.count, at: now); return }
        guard old != new else { return }
        marks = Self.tidy(Self.follow(marks, from: old, to: new, new: SourceMark(range: 0..<0, kind: .elsewhere, when: now)))
    }

    // MARK: Taking along

    /// Words that are copied, for this text or another one of the app.
    public func carry(_ words: Data, at place: Int) -> Carried { Carried(words: words, marks: pieces(in: place..<(place + words.count)), place: -1) }

    public mutating func remember(_ one: Carried) {
        // Deleted letter by letter, it is still one passage.
        if let last = carried.last, last.place >= 0, one.place >= 0, one.words.count < 64 {
            if one.place + one.words.count == last.place {
                carried[carried.count - 1] = Carried(words: one.words + last.words, marks: Self.tidy(one.marks + last.marks.map { $0.at(($0.range.lowerBound + one.words.count)..<($0.range.upperBound + one.words.count)) }), place: one.place)
                return
            }
            if one.place == last.place {
                carried[carried.count - 1] = Carried(words: last.words + one.words, marks: Self.tidy(last.marks + one.marks.map { $0.at(($0.range.lowerBound + last.words.count)..<($0.range.upperBound + last.words.count)) }), place: one.place)
                return
            }
        }
        carried.append(one)
        while carried.count > 64 || carried.count > 1 && carried.reduce(0, { $0 + $1.words.count }) > 4_000_000 { carried.removeFirst() }
    }

    // MARK: What the author says

    /// Says where a passage came from, whatever it was before.
    public mutating func say(_ mark: SourceMark) {
        guard !mark.range.isEmpty else { return }
        marks = Self.tidy(marks.flatMap { one -> [SourceMark] in
            guard one.range.overlaps(mark.range) else { return [one] }
            return [one.range.lowerBound..<max(one.range.lowerBound, mark.range.lowerBound), min(one.range.upperBound, mark.range.upperBound)..<one.range.upperBound]
                .enumerated().filter { !$0.element.isEmpty }.map { one.at($0.element, isNew: $0.offset == 1 || one.id == mark.id) }
        } + [mark])
    }

    public func isQuotation(_ range: Range<Int>) -> Bool { marks.contains { $0.kind == .quotation && $0.range.overlaps(range) } }

    // MARK: Counting

    public struct Tally: Equatable, Sendable {
        public var typed = 0
        public var others: [SourceMark.Kind: Int] = [:]

        /// "Typed here 136 words, pasted 18."
        public var said: String {
            let names: [(SourceMark.Kind, String)] = [(.pasted, "pasted"), (.dictated, "dictated"), (.before, "here before"), (.elsewhere, "from another app"), (.quotation, "quoted"), (.source, "from a source"), (.help, "with help"), (.broughtIn, "brought in")]
            func number(_ count: Int) -> String { count.formatted(.number.locale(Locale(identifier: "en_US"))) }
            return "Typed here \(number(typed)) \(typed == 1 ? "word" : "words")" + names.compactMap { kind, name in others[kind].map { ", \(name) \(number($0))" } }.joined() + "."
        }
    }

    /// A word counts where its first letter came from.
    public func count(in text: [UInt16]) -> Tally {
        var tally = Tally(), next = 0
        for start in TextFacts.wordStarts(in: text) {
            while next < marks.count, marks[next].range.upperBound <= start { next += 1 }
            if next < marks.count, marks[next].range.contains(start) { tally.others[marks[next].kind, default: 0] += 1 } else { tally.typed += 1 }
        }
        return tally
    }

    // MARK: Helpers

    private func pieces(in range: Range<Int>) -> [SourceMark] { Self.cut(marks, to: range) }

    private static func cut(_ marks: [SourceMark], to range: Range<Int>, keepsPlace: Bool = false) -> [SourceMark] {
        let base = keepsPlace ? 0 : range.lowerBound
        return marks.compactMap { mark in
            let part = mark.range.clamped(to: range)
            return part.isEmpty ? nil : mark.at((part.lowerBound - base)..<(part.upperBound - base))
        }
    }

    private static func tidy(_ marks: [SourceMark]) -> [SourceMark] {
        var out: [SourceMark] = [], seen = Set<UUID>()
        for mark in marks.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) where !mark.range.isEmpty {
            if let last = out.last, last.joins(mark) { out[out.count - 1].range = last.range.lowerBound..<mark.range.upperBound; continue }
            var one = mark
            if !seen.insert(one.id).inserted { one.id = UUID(); seen.insert(one.id) }
            out.append(one)
        }
        return out
    }
}
