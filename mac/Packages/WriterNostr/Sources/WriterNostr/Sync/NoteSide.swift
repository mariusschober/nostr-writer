import Foundation
import WriterFoundation

/// Between the side file of a text on this Mac and what goes along to the others.
extension TextSide {
    public init(_ note: WriterMemory.Note, text: Data) {
        self.init()
        aside = (note.aside?.passages ?? []).map { Passage(id: $0.id.uuidString, text: $0.text, when: $0.when, how: $0.how.rawValue, after: $0.after) }.sorted { ($1.when, $0.id) < ($0.when, $1.id) }
        meant = Array(Set((note.meant ?? []).map(Self.name))).sorted()
        // Marks count bytes of the text they were written down with.
        if let sources = note.sources, sources.digest == nil || sources.digest == SourceSnapshot.sha256(text) {
            self.sources = Array(Set(sources.marks.filter { $0.range.upperBound <= text.count && !$0.range.isEmpty }.map { mark in
                Source(kind: mark.kind.rawValue, when: mark.when, from: mark.from, link: mark.link, words: text[(text.startIndex + mark.range.lowerBound)..<(text.startIndex + mark.range.upperBound)])
            })).sorted(by: Self.order)
        }
        if note.nextLine != nil || note.nextAt != nil { next = Later(at: note.nextAt ?? 0, note.nextLine.map { Line(words: $0.words, place: $0.place) }) }
        if let selection = note.selection { caret = Later(at: note.selectedAt ?? 0, selection.location) }
        if let article = note.article { self.article = Later(at: note.articleAt ?? 0, article) }
        published = Array(Set(note.published ?? [])).sorted()
    }

    /// - Parameter text: the words this side belongs to
    public func write(to note: inout WriterMemory.Note, text: Data) {
        let known = Dictionary((note.aside?.passages ?? []).map { ($0.id, $0) }, uniquingKeysWith: { one, _ in one })
        let passages = aside.compactMap { one -> SetAside.Passage? in
            guard let id = UUID(uuidString: one.id) else { return nil }
            // Where its words came from is known only here.
            return known[id] ?? SetAside.Passage(id: id, text: one.text, when: one.when, how: SetAside.Passage.How(rawValue: one.how) ?? .parked, after: one.after)
        }
        note.aside = passages.isEmpty ? nil : SetAside(passages)
        note.meant = meant.isEmpty ? nil : meant.compactMap(Self.meant)
        if note.sources != nil || !sources.isEmpty {
            let bytes = Array(text)
            note.sources = SourceMarks(sources.compactMap { one in
                guard let range = one.place(in: bytes), let kind = SourceMark.Kind(rawValue: one.kind) else { return nil }
                return SourceMark(range: range, kind: kind, when: one.when, from: one.from, link: one.link)
            }.sorted { $0.range.lowerBound < $1.range.lowerBound }, digest: SourceSnapshot.sha256(text))
        }
        if let next, next.at > note.nextAt ?? -1 { note.nextLine = next.value.flatMap { NextLine($0.words, at: $0.place) }; note.nextAt = next.at }
        if let caret, caret.at > note.selectedAt ?? -1, let place = caret.value { note.selection = .init(location: place, length: 0); note.firstVisible = nil; note.selectedAt = caret.at }
        if let article, article.at > note.articleAt ?? -1, let text = article.value { note.article = text; note.articleAt = article.at }
        if !published.isEmpty { note.published = Array(Set(published).union(note.published ?? [])).sorted() }
    }

    private static func name(_ one: Meant) -> String { "\(one.lens) \(Hex.encode(Array(one.sentence))) \(one.word ?? "")" }
    private static func meant(_ name: String) -> Meant? {
        let parts = name.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let sentence = Hex.decode(parts[1], count: parts[1].utf8.count / 2) else { return nil }
        return Meant(lens: parts[0], fingerprint: Data(sentence), word: parts[2].isEmpty ? nil : parts[2])
    }
}
