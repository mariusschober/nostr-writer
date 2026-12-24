import AppKit
import SwiftUI
import WriterFoundation
import WriterStorage

/// Words that came in from another Mac while the author rested.
struct Arrival: Equatable {
    var from: String?
    var places: [Range<Int>]
    var sentences: Int
    var at: Date

    var title: String { from.map { "From \($0)" } ?? "From another Mac" }
    var said: String {
        let time = at.formatted(date: .omitted, time: .shortened)
        guard sentences > 0 else { return "Something was taken out there. It came in at \(time), while you rested." }
        return "\(Self.count(sentences)). \(sentences == 1 ? "It" : "They") came in at \(time), while you rested."
    }

    static func count(_ sentences: Int) -> String {
        let names = ["One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve"]
        return "\(names.indices.contains(sentences - 1) ? names[sentences - 1] : sentences.formatted()) \(sentences == 1 ? "sentence" : "sentences")"
    }
}

extension WriterDocument {
    /// Called right after words were taken in, with where they stand.
    func arrived(from name: String?) {
        guard let page = pageController else { return }
        let places = lastPlaces.compactMap { Range($0) }, words = places.reduce(0) { $0 + (($1.isEmpty) ? 0 : max(1, Sentences.count(in: String(decoding: page.text.read($1), as: UTF16.self)))) }
        // What came a moment ago is still news.
        var one = Arrival(from: name, places: places, sentences: words, at: Date())
        if let arrival, arrival.from == name, one.at.timeIntervalSince(arrival.at) < 600 { one.places = arrival.places + places; one.sentences += arrival.sentences }
        arrival = one
    }
}

/// While writing: a bar beside what came from another Mac, and both sentences
/// where two Macs changed the same one.
@MainActor
final class OtherMacs {
    private let page: PageController, frame: WriterFrame
    private var document: WriterDocument { page.writerDocument }
    private var editor: MarkdownTextView { page.editor }
    let drawing = MarksView()
    struct Pair: Equatable { let place: TextMerge.Place; var first: Range<Int>, second: Range<Int> }
    private(set) var pairs: [Pair] = []
    private var views: [String: NSHostingView<AnyView>] = [:]
    private var fading: Task<Void, Never>?
    private var isChoosing = false

    init(page: PageController, frame: WriterFrame) { (self.page, self.frame) = (page, frame) }

    func begin() {
        if drawing.superview !== editor {
            drawing.frame = editor.bounds; drawing.autoresizingMask = [.width, .height]
            editor.addSubview(drawing, positioned: .below, relativeTo: editor.subviews.first)
        }
        look()
    }

    func end() {
        fading?.cancel(); drawing.removeFromSuperview(); drawing.show([])
        page.look.paint([]); frame.beside.show([]); views = [:]
    }

    /// Something came in, or this page is shown again.
    func look() {
        pairs = []
        if let twice = document.note.twice {
            let text = (editor.string as NSString)
            for one in twice where one.isChoice {
                let found = text.range(of: one.first + one.second), first = one.first.utf16.count
                guard found.location != NSNotFound else { continue }
                pairs.append(Pair(place: one, first: found.location..<(found.location + first), second: (found.location + first)..<NSMaxRange(found)))
            }
            keepPairs()
        }
        fading?.cancel()
        if let arrival = document.arrival {
            let rest = 600 - Date().timeIntervalSince(arrival.at)
            if rest <= 0 { document.arrival = nil } else {
                fading = Task { [weak self] in guard (try? await Task.sleep(for: .seconds(rest))) != nil else { return }; self?.document.arrival = nil; self?.draw() }
            }
        }
        draw()
    }

    private func keepPairs() {
        let places = pairs.map(\.place), new = places.isEmpty ? nil : places
        if document.note.twice != new { document.note.twice = new }
    }

    // MARK: Following the page

    func textEdited(_ span: EditSpan) {
        if var arrival = document.arrival { arrival.places = arrival.places.map { $0.moved(by: span) }; document.arrival = arrival }
        guard !pairs.isEmpty else { return }
        // Whoever writes on in one of the two has chosen.
        pairs = pairs.compactMap { pair in
            let all = pair.first.lowerBound..<pair.second.upperBound
            guard span.oldEnd <= all.lowerBound || span.start >= all.upperBound else { return nil }
            return Pair(place: pair.place, first: pair.first.moved(by: span), second: pair.second.moved(by: span))
        }
        keepPairs()
    }

    func textChanged() { if document.arrival != nil || !pairs.isEmpty || !views.isEmpty { draw() } }

    /// A passage that was visited is no news any more.
    func selectionChanged() {
        guard var arrival = document.arrival, !document.isFromOtherMac else { return }
        let caret = editor.selectedRange().location, left = arrival.places.filter { !$0.isEmpty && !($0.contains(caret) || $0.upperBound == caret) }
        guard left.count < arrival.places.filter({ !$0.isEmpty }).count else { return }
        arrival.places = left
        document.arrival = left.isEmpty ? nil : arrival
        draw()
    }

    func pageMoved() { if !views.isEmpty { draw() } }

    // MARK: Drawing

    private func draw() {
        guard drawing.superview != nil else { return }
        let near = editor.nearby, paper = page.look.paper
        let bar = MarksView.Shape(colour: paper.second.colour.withAlphaComponent(0.75)), tint = MarksView.Shape(colour: paper.mark.colour)
        var pieces: [(String, AnyView, Int)] = []
        if let arrival = document.arrival {
            for place in arrival.places where place.overlaps(near) {
                let lines = editor.lines(of: place.clamped(to: near))
                if let top = lines.first?.rect, let end = lines.last?.rect { bar.path.addRoundedRect(in: CGRect(x: editor.columnStart - 29, y: top.midY - 14, width: 3, height: end.midY - top.midY + 28), cornerWidth: 1.5, cornerHeight: 1.5) }
            }
            // One note, at the first place in sight.
            if let first = arrival.places.first(where: { near.contains($0.lowerBound) && editor.isInSight($0.lowerBound) }) ?? arrival.places.first(where: { near.contains($0.lowerBound) }) {
                pieces.append(("arrival", AnyView(LensNote(title: arrival.title, text: arrival.said, titleColour: WriterColor.second)), first.lowerBound))
            }
        }
        for pair in pairs where pair.first.overlaps(near) {
            tint.path.add(tint: editor.lines(of: pair.first))
            pieces.append(("pair \(pair.first.lowerBound)", AnyView(LensNote(title: "Written on both Macs", text: "While they were apart. Both stay until you choose, or until you simply write on.", actions: [
                .init(title: "Keep the first", isStrong: true) { [weak self] in self?.keep(pair, isFirst: true) },
                .init(title: "Keep the second", isStrong: false) { [weak self] in self?.keep(pair, isFirst: false) }])), pair.first.lowerBound))
        }
        page.look.paint(pairs.map { .init(range: $0.second, colour: paper.second) })
        drawing.show([bar, tint])
        var kept: [String: NSHostingView<AnyView>] = [:]
        let shown = pieces.compactMap { id, note, place -> BesideView.Piece? in
            let length = page.text.length
            guard length > 0, let line = editor.lines(of: min(place, length - 1)..<min(place + 1, length)).first else { return nil }
            let view = views[id] ?? .laid(AnyView(EmptyView()))
            view.rootView = AnyView(InMargin(isRaised: frame.isNarrow) { note })
            kept[id] = view
            return .init(id: id, view: view, middle: frame.beside.convert(NSPoint(x: 0, y: line.rect.midY), from: editor).y)
        }
        views = kept
        frame.beside.show(shown)
    }

    func keep(_ pair: Pair, isFirst: Bool) {
        guard pairs.contains(pair) else { return }
        var range = isFirst ? pair.second : pair.first
        let text = editor.string as NSString
        // No blank stays behind at the end of a paragraph.
        if isFirst, range.upperBound == text.length || text.character(at: range.upperBound) == 10 {
            while range.lowerBound > pair.first.lowerBound, text.character(at: range.lowerBound - 1) == 32 { range = (range.lowerBound - 1)..<range.upperBound }
        }
        let caret = isFirst ? range.lowerBound : pair.first.lowerBound + pair.second.count
        page.hands.make(TextMove(range: range, replacement: "", selection: caret..<caret, name: isFirst ? "Keep the First" : "Keep the Second", cause: .moving))
        page.window?.makeFirstResponder(editor)
    }
}

// MARK: - What the second copy has to say

extension WriterWindowController {
    /// At the edge of the page, and only what the author can do something about.
    var copiesNotes: [MarginNote] {
        let copy = writerDocument.desk.secondCopy, now = Date()
        if copy.isKeyMissing {
            return [.init(id: "key", title: "The key is missing", text: "Your texts open as always. Only earlier versions need the key.", buttons: [.init(title: "Use the recovery sheet", isStrong: true) { [weak self] in self?.useRecoverySheet(nil) }])]
        }
        guard copy.isOn else {
            guard copy.shouldAsk(words: page.text.words) || asksForCopy else { return [] }
            asksForCopy = true
            return [.init(id: "second copy", title: "Only on this Mac", text: "Keep a second copy on a relay, encrypted?", buttons: [
                .init(title: "Show me", isStrong: true) { [weak self] in copy.wasAsked(); self?.asksForCopy = false; self?.showCopies(nil); self?.showMargin() },
                .init(title: "Not now", isStrong: false) { [weak self] in copy.wasAsked(); self?.asksForCopy = false; self?.showMargin() }])]
        }
        var notes: [MarginNote] = []
        let status = copy.status, asked = Set(copy.settings.askedAbout), lost = status.lost.filter { !asked.contains($0) }
        if lost.count > 3 || lost.count > 0 && lost.count * 10 > status.texts + lost.count && lost.count > 1 {
            let folder = CopiesWords.folder(of: lost.compactMap { status.lostNames[$0] }) ?? writerDocument.desk.home.lastPathComponent
            notes.append(.init(id: "lost folder", title: "The folder is gone", text: "The folder “\(folder)” is no longer where it was.", buttons: [
                .init(title: "Find it…", isStrong: true) { [weak self] in self?.writerDocument.desk.chooseHome() },
                .init(title: "Bring the texts back", isStrong: false) { Task { await copy.bringBackMissing() } },
                .init(title: "Not now", isStrong: false) { [weak self] in copy.putOff(lost); self?.showMargin() }]))
        } else {
            for id in lost {
                let title = CopiesWords.title(status.lostNames[id] ?? "")
                notes.append(.init(id: "lost \(id)", title: nil, text: "“\(title)” is no longer in your folder. It is still on your relays.", buttons: [
                    .init(title: "Bring it back", isStrong: true) { Task { await copy.bringBack(id) } },
                    .init(title: "Move it to the Trash everywhere", isStrong: false) { Task { await copy.throwAwayEverywhere(id) } }]))
            }
        }
        if status.isBehind { notes.append(.init(id: "behind", title: nil, text: "Written by a newer Nostr Writer. Update this one.", buttons: [.init(title: "Look for it", isStrong: true) { (NSApp.delegate as? AppDelegate)?.checkForUpdates(nil) }])) }
        for one in status.relays {
            if case .wrongClock(let ahead) = one.state {
                notes.append(.init(id: "clock", title: nil, text: CopiesWords.clock(ahead) + " Your texts wait here until it is right.", buttons: [.init(title: "Open Date & Time", isStrong: true) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!)
                }]))
                break
            }
        }
        // A day alone on one Mac is worth a word.
        if notes.isEmpty, let last = copy.settings.inStepAt, now.timeIntervalSince1970 - last > 86_400, !status.relays.isEmpty, status.relays.allSatisfy({ $0.missing > 0 || $0.state != .inStep }) {
            notes.append(.init(id: "alone", title: "Safe on this Mac", text: "No relay has answered since \(CopiesWords.moment(Date(timeIntervalSince1970: last), now: now)).", buttons: [.init(title: "Try now", isStrong: true) { copy.tryNow() }]))
        }
        return notes
    }
}
