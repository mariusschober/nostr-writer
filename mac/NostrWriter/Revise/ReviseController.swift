import AppKit
import SwiftUI
import WriterFoundation

/// Reading over a text with one of the lenses. Either a mark is chosen or the
/// caret stands in the text, never both.
@MainActor
final class ReviseController {
    private let page: PageController, frame: WriterFrame
    private var document: WriterDocument { page.writerDocument }
    private var editor: MarkdownTextView { page.editor }
    let drawing = MarksView()
    private(set) var lens = Lens.rhythm
    private(set) var marks: [LensMark] = []
    private(set) var chosen: LensMark?
    private var rhythm: Rhythm?
    /// The part of the text the words were weighed in.
    private var stretch = 0..<0
    private var working: Task<Void, Never>?
    private var isActing = false, isNew = true
    private var drawn: ClosedRange<CGFloat>?
    private var notes: [String: NSHostingView<AnyView>] = [:]
    private(set) var compare: CompareController?
    /// Asks where a quotation is from, inside its note.
    private var asked: UUID?
    let reader: Reader
    var lists = LensWork.lists

    var onFooter: ((String) -> Void)?
    var onOwnWords: ((SourceMark) -> Void)?
    var onRecord: (() -> Void)?

    init(page: PageController, frame: WriterFrame, reader: Reader) { (self.page, self.frame, self.reader) = (page, frame, reader) }

    // MARK: Coming and going

    func begin(_ lens: Lens? = nil) {
        if drawing.superview !== editor {
            drawing.frame = editor.bounds; drawing.autoresizingMask = [.width, .height]
            editor.addSubview(drawing, positioned: .below, relativeTo: editor.subviews.first)
        }
        editor.onKey = { [weak self] in self?.key($0) ?? false }
        editor.onClick = { [weak self] in self?.click($0, $1) ?? false }
        page.isReadOver = true
        page.ears?.onMarks = { [weak self] in self?.marks.map { .init(range: $0.range, words: $0.text.isEmpty ? $0.title : "\($0.title). \($0.text)") } ?? [] }
        show(lens ?? document.lens)
    }

    func end() {
        working?.cancel(); reader.stop()
        editor.onKey = nil; editor.onClick = nil
        closeCompare()
        drawing.removeFromSuperview(); drawing.show([])
        chosen = nil; marks = []; notes = [:]; asked = nil
        page.look.hidesCaret = false; page.look.paint([])
        page.isReadOver = false
        page.ears?.onMarks = nil
        frame.beside.show([])
    }

    func show(_ lens: Lens) {
        working?.cancel()
        self.lens = lens; document.lens = lens
        frame.lenses.show(lens)
        (chosen, marks, rhythm, stretch, isNew, asked) = (nil, [], nil, 0..<0, true, nil)
        page.look.hidesCaret = false; page.look.paint([])
        draw()
        if lens == .changes {
            let new = CompareController(page: page, frame: frame)
            compare = new
            new.onFooter = { [weak self] in self?.onFooter?($0) }
            new.begin()
        } else {
            closeCompare()
            work(after: 0)
        }
    }

    private func closeCompare() {
        guard let compare else { return }
        compare.end(); self.compare = nil
    }

    // MARK: Working it out

    func textEdited(_ span: EditSpan) {
        marks = marks.compactMap { $0.moved(by: span) }
        if let old = chosen { chosen = old.moved(by: span) }
        stretch = 0..<0
    }

    func textChanged() {
        guard compare == nil else { return }
        draw()
        work(after: 0.3)
    }

    private func work(after pause: Double) {
        working?.cancel()
        guard lens != .sources else { workOutSources(); return }
        working = Task { [weak self] in
            if pause > 0 { guard (try? await Task.sleep(for: .seconds(pause))) != nil else { return } }
            guard let self else { return }
            if lens == .rhythm {
                let letters = page.text.read(0..<page.text.length)
                let (found, rhythm) = await Task.detached(priority: .userInitiated) { (LensWork.rhythm(letters), Rhythm(letters)) }.value
                guard !Task.isCancelled, page.text.length == letters.count else { return }
                self.rhythm = rhythm
                take(found)
            } else { await weigh(editor.nearby) }
        }
    }

    /// The paragraphs around a stretch.
    private func weigh(_ wanted: Range<Int>) async {
        let facts = page.text.facts, length = page.text.length
        // Two paragraphs more, so that a word that comes again is seen from its beginning.
        let start = facts.place(max(0, wanted.lowerBound - 400)).start, (last, lastStart) = facts.place(min(length, wanted.upperBound + 400))
        let range = start..<min(length, lastStart + facts.paragraphs[last].utf16), letters = page.text.read(range), inCode = editor.isInsideCode(at: start), lists = lists
        let quotations = document.quotations
        let found = await Task.detached(priority: .userInitiated) { LensWork.words(letters, offset: range.lowerBound, startsInCode: inCode, lists: lists) { one in quotations.contains { $0.overlaps(one) } } }.value
        guard !Task.isCancelled, page.text.length == length else { return }
        stretch = range
        take(found)
        // The dictionary takes its time and must be asked here.
        await Task.yield()
        guard !Task.isCancelled, page.text.length == length else { return }
        let unknown = LensWork.spelling(letters, offset: range.lowerBound, startsInCode: inCode) { one in quotations.contains { $0.overlaps(one) } }
        take((found + unknown.filter { one in !found.contains { $0.range.overlaps(one.range) } }).sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    private func workOutSources() {
        marks = document.sourceMarks.compactMap { mark, range in
            LensMark(kind: .source(mark), range: range, title: SourceText.title(mark), text: SourceText.note(mark))
        }
        page.look.paint(marks.map { .init(range: $0.range, colour: page.look.paper.second) })
        finish()
    }

    private func take(_ found: [LensMark]) {
        let meant = document.meant
        marks = found.filter { one in one.meant.map { !meant.contains($0) } ?? true }
        finish()
    }

    private func finish() {
        if let old = chosen { choose(marks.first { $0.isSame(as: old) }, moves: false) }
        else if isNew { choose(firstInSight, moves: false) }
        if lens != .words || !marks.isEmpty || stretch != 0..<0 { isNew = false }
        draw(); say()
    }

    private var firstInSight: LensMark? {
        let sight = editor.nearby
        return marks.first { sight.contains($0.range.lowerBound) && editor.isInSight($0.range.lowerBound) } ?? (lens == .rhythm && marks.count == 1 ? marks[0] : nil)
    }

    private func say() {
        switch lens {
        case .rhythm:
            let words = page.text.words, sentences = rhythm?.sentences.count ?? 0
            onFooter?("\(words.formatted()) \(words == 1 ? "word" : "words"), \(sentences.formatted()) \(sentences == 1 ? "sentence" : "sentences")")
        case .words: onFooter?("It points, you decide. Return removes, Esc keeps.")
        case .sources: onFooter?(document.sourceTally + " Nobody sees this unless you export it.")
        case .changes: break
        }
    }

    // MARK: Choosing

    func choose(_ mark: LensMark?, moves: Bool = true) {
        let isOther = mark != chosen
        chosen = mark
        page.look.hidesCaret = mark != nil
        if let mark, moves {
            page.look.bring(mark.range.lowerBound)
            if isOther { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: "\(mark.title). \(mark.text)", .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
        }
        if isOther { asked = nil }
        draw()
    }

    private func step(_ by: Int) {
        guard let chosen else { return }
        let next = by > 0 ? marks.first { $0.range.lowerBound > chosen.range.lowerBound } : marks.last { $0.range.lowerBound < chosen.range.lowerBound }
        if let next { choose(next); return }
        guard lens == .words else { return }
        // Further on in a long text.
        let length = page.text.length, edge = by > 0 ? stretch.upperBound : stretch.lowerBound
        guard by > 0 ? edge < length : edge > 0 else { return }
        working?.cancel()
        working = Task { [weak self] in
            var at = edge
            while let self, !Task.isCancelled, by > 0 ? at < length : at > 0 {
                let part = by > 0 ? at..<min(length, at + 6_000) : max(0, at - 6_000)..<at
                await weigh(part)
                if let next = by > 0 ? marks.first(where: { $0.range.lowerBound > chosen.range.lowerBound }) : marks.last(where: { $0.range.lowerBound < chosen.range.lowerBound }) { choose(next); return }
                at = by > 0 ? part.upperBound : part.lowerBound
            }
        }
    }

    /// Esc: the mark is let be. With nothing chosen, the next one in sight is.
    func escape() -> Bool {
        if reader.isReading { reader.cancel(); return true }
        if compare != nil { return false }
        guard let mark = chosen else {
            guard let next = firstInSight else { return false }
            choose(next); return true
        }
        if asked != nil { asked = nil; draw(); return true }
        letBe(mark)
        return true
    }

    private func letBe(_ mark: LensMark) {
        let place = mark.range.lowerBound
        if let meant = mark.meant { document.mean(meant); marks.removeAll { $0.isSame(as: mark) } }
        goOn(from: place)
    }

    private func goOn(from place: Int) { choose(marks.first { $0.range.lowerBound > place } ?? (lens == .rhythm ? nil : marks.last { $0.range.lowerBound < place && editor.isInSight($0.range.lowerBound) })) }

    /// What the note offers first.
    private func act(_ mark: LensMark) {
        switch mark.kind {
        case .long, .alike, .calm: reader.read(mark.range, of: page)
        case .word:
            guard let move = mark.move else { standBehind(mark); return }
            let place = mark.range.lowerBound
            isActing = true
            page.hands.make(move)
            isActing = false
            chosen = nil
            choose(marks.first { $0.range.lowerBound >= place }, moves: true)
        case .source(let source): if source.kind == .pasted || source.kind == .elsewhere || source.kind == .before { onOwnWords?(source) }
        }
    }

    private func standBehind(_ mark: LensMark) { release(at: mark.range.upperBound) }

    /// The caret stands in the text again, and one writes.
    private func release(at place: Int?) {
        chosen = nil
        isActing = true
        if let place { editor.setSelectedRange(NSRange(location: min(place, page.text.length), length: 0)) }
        isActing = false
        page.look.hidesCaret = false
        draw()
    }

    func selectionChanged() { if chosen != nil, !isActing, compare == nil { release(at: nil) } }

    private func key(_ event: NSEvent) -> Bool {
        if reader.isReading { return reader.key(event) }
        guard let mark = chosen, event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        switch Int(event.keyCode) {
        case 125: step(1)
        case 126: step(-1)
        case 48: step(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 36, 76: act(mark)
        case 53: return false
        case 51: release(at: mark.range.upperBound); return false
        default: release(at: mark.range.lowerBound); return false
        }
        return true
    }

    /// A click on a bar or a tinted passage chooses it.
    private func click(_ point: NSPoint, _ event: NSEvent) -> Bool {
        guard compare == nil, event.clickCount == 1 else { return false }
        if point.x < editor.columnStart - 20 {
            guard let hit = bars.first(where: { $0.rect.insetBy(dx: -4, dy: -2).contains(point) }), let sentence = rhythm?.sentences[hit.sentence] else { return false }
            let range = LensWork.trimmed(sentence.range, page.text.read(0..<page.text.length))
            choose(marks.first { $0.range == range } ?? LensMark(kind: .calm, range: range, title: "\(sentence.words) \(sentence.words == 1 ? "word" : "words")", text: ""))
            return true
        }
        guard lens != .rhythm else { return false }
        let place = editor.characterIndexForInsertion(at: point)
        guard let hit = marks.first(where: { ([$0.range] + $0.others).contains { $0.contains(place) } }), hit != chosen else { return false }
        choose(hit)
        return true
    }

    // MARK: Drawing

    private var bars: [(rect: CGRect, sentence: Int)] = []

    /// The page moved or got another width.
    func pageMoved() {
        guard compare == nil else { compare?.pageMoved(); return }
        if let clip = editor.enclosingScrollView?.contentView.bounds, let drawn, clip.minY < drawn.lowerBound || clip.maxY > drawn.upperBound {
            draw()
            if lens == .words, !stretch.isEmpty, !stretch.contains(editor.firstVisible) { work(after: 0.15) }
        } else { placeNotes() }
    }

    func draw() {
        guard compare == nil, drawing.superview != nil, let clip = editor.enclosingScrollView?.contentView.bounds else { drawing.show([]); return }
        let near = editor.nearby, paper = page.look.paper
        drawn = clip.minY - clip.height * 0.4...clip.maxY + clip.height * 0.4
        let tint = MarksView.Shape(colour: paper.mark.colour), quiet = MarksView.Shape(colour: paper.bars.colour), strong = MarksView.Shape(colour: paper.caret.colour)
        let side = MarksView.Shape(colour: paper.second.colour)
        bars = []
        if lens == .rhythm, let rhythm {
            var groups: [(y: CGFloat, sentences: [Int])] = []
            for (number, one) in rhythm.sentences.enumerated() where near.contains(one.range.lowerBound) {
                guard let line = editor.lines(of: one.range.lowerBound..<(one.range.lowerBound + 1)).first else { continue }
                let y = line.rect.midY
                if let last = groups.last, abs(last.y - y) < 2 { groups[groups.count - 1].sentences.append(number) } else { groups.append((y, [number])) }
            }
            // Clear of the signs that hang before the words, and never out of the window.
            let right = max(22, editor.columnStart - max(24, CGFloat(WritePreferences.shared.shownSize) * 1.4 + 4))
            for group in groups {
                let height = CGFloat(group.sentences.count) * 9 - 4
                for (place, number) in group.sentences.enumerated() {
                    let one = rhythm.sentences[number], width = min(CGFloat(one.words) * 4, min(228, max(20, right - 12)))
                    let rect = CGRect(x: right - width, y: group.y - height / 2 + CGFloat(place) * 9, width: width, height: 5)
                    bars.append((rect, number))
                    (one.isLong ? strong : quiet).path.addRoundedRect(in: rect, cornerWidth: 2.5, cornerHeight: 2.5)
                }
            }
        }
        for mark in marks where lens == .words && mark.range.overlaps(near) && mark != chosen {
            for range in [mark.range] + mark.others { quiet.path.add(line: editor.lines(of: range)) }
        }
        for mark in marks where lens == .sources && mark.range.overlaps(near) {
            let lines = editor.lines(of: mark.range.clamped(to: near))
            if let top = lines.first?.rect, let end = lines.last?.rect { side.path.addRoundedRect(in: CGRect(x: editor.columnStart - 29, y: top.midY - 14, width: 3, height: end.midY - top.midY + 28), cornerWidth: 1.5, cornerHeight: 1.5) }
        }
        if let chosen, chosen.range.overlaps(near), lens != .sources {
            tint.path.add(tint: editor.lines(of: chosen.range))
            if lens == .words {
                strong.path.add(line: editor.lines(of: chosen.range))
                for range in chosen.others { quiet.path.add(line: editor.lines(of: range)) }
            }
        }
        drawing.show([tint, side, quiet, strong])
        writeNotes()
    }

    // MARK: Notes

    private var shownNotes: [LensMark] = []

    private func writeNotes() {
        let near = marks.filter { editor.nearby.contains($0.range.lowerBound) }
        var shown = near
        if lens == .rhythm || frame.isNarrow { shown = [] }
        if let chosen, !shown.contains(chosen) { shown.append(chosen) }
        shown.sort { $0.range.lowerBound < $1.range.lowerBound }
        if shown.count > 8 {
            // Those next to the chosen one.
            let middle = chosen.flatMap { shown.firstIndex(of: $0) } ?? shown.firstIndex { editor.isInSight($0.range.lowerBound) } ?? 0, first = min(max(0, middle - 3), shown.count - 8)
            shown = Array(shown[first..<(first + 8)])
        }
        shownNotes = shown
        var kept: [String: NSHostingView<AnyView>] = [:]
        for mark in shown {
            let id = "\(mark.range.lowerBound) \(mark.title)", view = notes[id] ?? .laid(AnyView(EmptyView()))
            view.rootView = AnyView(InMargin(isRaised: frame.isNarrow) { note(mark) })
            kept[id] = view
        }
        notes = kept
        placeNotes()
    }

    private func placeNotes() {
        let pieces = shownNotes.compactMap { mark -> BesideView.Piece? in
            let id = "\(mark.range.lowerBound) \(mark.title)"
            guard let view = notes[id], let line = editor.lines(of: mark.range.lowerBound..<(mark.range.lowerBound + 1)).first else { return nil }
            return .init(id: id, view: view, middle: frame.beside.convert(NSPoint(x: 0, y: line.rect.midY), from: editor).y)
        }
        guard lens == .sources else { frame.beside.show(pieces); return }
        // At the end of the margin, once.
        let isOff = document.recordingState == .off, view = record ?? .laid(AnyView(EmptyView()))
        record = view
        view.rootView = AnyView(LensNote(title: isOff ? "The writing record is off." : "The writing record is on.", text: "", actions: [.init(title: isOff ? "What is it?" : "Export…", isStrong: false) { [weak self] in self?.onRecord?() }]))
        frame.beside.show(frame.isNarrow && !pieces.isEmpty ? pieces : pieces + [.init(id: "record", view: view, middle: max(200, (pieces.map(\.middle).max() ?? 0) + 120))])
    }
    private var record: NSHostingView<AnyView>?

    @ViewBuilder
    private func note(_ mark: LensMark) -> some View {
        let isChosen = mark == chosen
        switch mark.kind {
        case .source(let source) where isChosen && asked == source.id:
            QuotationNote { [weak self] from, link in
                guard let self else { return }
                asked = nil; document.say(source, as: .quotation, from: from, link: link); workOutSources()
                page.window?.makeFirstResponder(editor)
            }
        case .source(let source):
            LensNote(title: mark.title, text: mark.text, titleColour: WriterColor.second, isChosen: isChosen, isStacked: true, actions: isChosen ? sourceActions(source) : []) { [weak self] in self?.choose(mark) }
        case .word(let kind):
            let isEmpty = kind == .empty || kind == .long("")
            LensNote(title: mark.title, text: isEmpty && !isChosen ? "" : mark.text, isChosen: isChosen, actions: isChosen ? wordActions(mark, kind) : []) { [weak self] in self?.choose(mark) }
        case .long, .alike, .calm:
            LensNote(title: mark.title, text: mark.text, isChosen: true, actions: [.init(title: "Listen", isStrong: true) { [weak self] in self?.act(mark) }]
                + (mark.meant == nil ? [] : [.init(title: "It is meant so", isStrong: false) { [weak self] in self?.letBe(mark) }]))
        }
    }

    private func wordActions(_ mark: LensMark, _ kind: WordMark.Kind) -> [LensNote.Action] {
        var out: [LensNote.Action] = []
        if let offer = mark.offer { out.append(.init(title: offer, isStrong: true) { [weak self] in self?.act(mark) }) }
        if case .spelling = kind { out.append(.init(title: "Learn", isStrong: true) { [weak self] in NSSpellChecker.shared.learnWord(mark.title); self?.marks.removeAll { $0.title == mark.title }; self?.goOn(from: mark.range.lowerBound) }) }
        out.append(.init(title: "Keep", isStrong: false) { [weak self] in self?.letBe(mark) })
        return out
    }

    private func sourceActions(_ mark: SourceMark) -> [LensNote.Action] {
        guard [.pasted, .elsewhere, .before].contains(mark.kind) else { return [] }
        return [.init(title: "Put it in your own words", isStrong: true) { [weak self] in self?.onOwnWords?(mark) },
                .init(title: "It is a quotation", isStrong: false) { [weak self] in self?.asked = mark.id; self?.draw() }]
    }
}

/// Where a quotation is from. Both may stay empty.
private struct QuotationNote: View {
    let onDone: (String, String) -> Void
    @State private var from = ""
    @State private var link = ""
    @SwiftUI.FocusState private var isHere: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("A quotation").fontWeight(.semibold)
            TextField("From", text: $from).focused($isHere)
            TextField("Link", text: $link)
            Button("Done") { onDone(from, link) }.buttonStyle(.plain).fontWeight(.semibold)
        }
        .textFieldStyle(.roundedBorder).font(.system(size: 13 * Around.scale)).frame(width: 224, alignment: .leading)
        .onSubmit { onDone(from, link) }.onAppear { isHere = true }
    }
}

/// How a mark is spoken of.
enum SourceText {
    static func title(_ mark: SourceMark) -> String {
        switch mark.kind {
        case .pasted: "Pasted"
        case .dictated: "Dictated"
        case .before: "Here before"
        case .elsewhere: "From another app"
        case .quotation: "Quotation"
        case .source: "From a source"
        case .help: "With help"
        case .broughtIn: "Brought in"
        }
    }

    static func note(_ mark: SourceMark, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = mark.when.map(Date.init(timeIntervalSince1970:)), from = mark.from?.isEmpty == false ? mark.from : nil
        switch mark.kind {
        case .pasted: return (date.map { time($0, now, calendar) } ?? "Some time ago") + (from.map { ", from \($0)." } ?? ".")
        case .dictated: return (date.map { time($0, now, calendar) + ", on" } ?? "On") + " this Mac."
        case .before: return "These words were in the file when you first opened it here" + (date.map { ", on \(day($0))." } ?? ".")
        case .elsewhere: return date.map { "It changed the file on \(day($0))." } ?? "It changed the file."
        case .quotation, .source, .help, .broughtIn: return [from, mark.link].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n")
        }
    }

    static func day(_ date: Date) -> String { date.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB"))) }

    static func time(_ date: Date, _ now: Date, _ calendar: Calendar = .current) -> String {
        let clock = date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute().locale(Locale(identifier: "en_GB")))
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(clock)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday, \(clock)" }
        return day(date)
    }
}
