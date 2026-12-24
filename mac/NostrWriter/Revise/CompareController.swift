import AppKit
import SwiftUI
import WriterFoundation
import WriterStorage

/// The text as it is and as it was, on one page that nobody can write on.
@MainActor
final class CompareController {
    private let page: PageController, frame: WriterFrame
    let editor = MarkdownTextView(usingTextLayoutManager: true)
    private lazy var paperPage = WritingPage(editor: editor)
    private lazy var look = PageLook(editor: editor)
    private let styler = MarkdownStyler(), drawing = MarksView(), head = NSTextField(labelWithString: "")
    private var document: WriterDocument { page.writerDocument }

    private(set) var stops: [Stop] = []
    private var versions: [TextVersion] = []
    /// Nil is the text as it is now.
    private(set) var chosen: Int64?
    private(set) var diff: SentenceDiff?
    private var places: [Range<Int>] = [], tints: [Range<Int>] = []
    private(set) var change: Int?
    private var working: Task<Void, Never>?
    private let button = NSButton(title: "", target: nil, action: nil)
    private let rail = NSHostingView<AnyView>.laid(AnyView(EmptyView()), label: "Earlier versions")
    private var saidIt = false
    var onFooter: ((String) -> Void)?

    init(page: PageController, frame: WriterFrame) { (self.page, self.frame) = (page, frame) }

    func begin() {
        editor.isEditable = false; editor.isSelectable = true; editor.isRichText = false
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false; editor.autoresizingMask = [.width]
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true; editor.textContainer?.lineFragmentPadding = 0
        editor.setAccessibilityLabel("The text with its changes"); editor.setAccessibilityIdentifier("comparison")
        editor.onKey = { [weak self] in self?.key($0) ?? false }
        editor.onClick = { [weak self] point, _ in self?.click(point) ?? false }
        editor.onEscape = { [weak self] in self?.page.onEscape?() ?? false }
        editor.onLayout = { [weak self] in self?.draw() }
        editor.onGutterChange = { [weak self] in self?.gutterChanged() }
        editor.column = page.editor.column
        paperPage.firstLine = 118 - 56
        paperPage.loadViewIfNeeded(); paperPage.placeholder.isHidden = true
        head.font = .systemFont(ofSize: 13 * Around.scale); head.textColor = WriterColor.quiet
        head.lineBreakMode = .byTruncatingTail
        drawing.frame = editor.bounds; drawing.autoresizingMask = [.width, .height]
        editor.addSubview(drawing, positioned: .below, relativeTo: editor.subviews.first)
        editor.addSubview(head)
        look.hidesCaret = true
        button.isBordered = false; button.target = self; button.action = #selector(putBack)
        frame.showOther(paperPage.view)
        // The words are set for the room they have, so the page needs its size first.
        paperPage.view.layoutSubtreeIfNeeded()
        frame.beside.rail = rail
        page.window?.makeFirstResponder(editor)
        onFooter?("← and → go through time")
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: paperPage.scroll.contentView)
        dress(text: page.text.read(0..<page.text.length), parts: [])
        load()
    }

    func end() {
        working?.cancel(); resizing?.cancel(); look.stop()
        NotificationCenter.default.removeObserver(self)
        editor.onKey = nil; editor.onClick = nil; editor.onLayout = nil; editor.onGutterChange = nil
        frame.beside.rail = nil; frame.beside.show([])
        frame.showOther(nil)
    }

    private func load() {
        working = Task { [weak self] in
            guard let self else { return }
            await document.awaitNumber()
            let number = document.documentID.rawValue, now = Date().timeIntervalSince1970
            versions = await document.desk.versions.versions(of: number)
            guard !Task.isCancelled else { return }
            guard !versions.isEmpty else {
                let problem = await document.desk.versions.problem, keeps = ApplicationEnvironment.defaults.object(forKey: "keepsVersions") as? Bool ?? true
                head.stringValue = !keeps ? "Earlier versions are switched off." : problem == nil ? "There are no earlier versions yet." : "Earlier versions can’t be read right now. Your text is untouched."
                placeHead(); return
            }
            stops = Stop.choose(versions.map(Self.entry), now: now)
            show(stops[Stop.start(in: stops, now: now)].id)
        }
    }

    static func entry(_ version: TextVersion) -> Stop.Entry {
        let kind: Stop.Entry.Kind = switch version.reason { case .big: .big; case .elsewhere: .elsewhere; case .published: .published; default: .plain }
        return Stop.Entry(id: version.id, at: version.madeAt, kind: kind, size: version.size)
    }

    /// The text beside the version that is chosen.
    func show(_ id: Int64?) {
        chosen = id
        showRail()
        working?.cancel()
        working = Task { [weak self] in
            guard let self else { return }
            let now = page.text.read(0..<page.text.length)
            guard let id, let old = await document.desk.versions.text(of: id, in: document.documentID.rawValue) else {
                guard !Task.isCancelled else { return }
                diff = nil; change = nil
                dress(text: now, parts: [])
                head.stringValue = id == nil ? "This is your text now." : "This version can’t be read. The others can."
                placeHead(); return
            }
            let (found, page) = await Task.detached(priority: .userInitiated) {
                let diff = SentenceDiff(then: Array(String(decoding: old, as: UTF8.self).utf16), now: now)
                return (diff, diff.page())
            }.value
            guard !Task.isCancelled else { return }
            let kept = change.flatMap { place in diff.map { $0.changes.filter { $0 < place }.count } } ?? 0
            diff = found; places = page.places
            dress(text: page.text, parts: page.parts)
            head.stringValue = "Since \(since(id)): \(found.summary)."
            placeHead()
            let changes = found.changes
            change = changes.isEmpty ? nil : changes[min(kept, changes.count - 1)]
            draw()
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: head.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func since(_ id: Int64) -> String {
        guard let version = versions.first(where: { $0.id == id }) else { return "then" }
        let date = Date(timeIntervalSince1970: version.madeAt)
        if version.reason == .published { return "you published on \(SourceText.day(date))" }
        let time = SourceText.time(date, Date())
        return time.hasPrefix("Today") || time.hasPrefix("Yesterday") ? time.prefix(1).lowercased() + time.dropFirst() : time
    }

    // MARK: The page

    private func dress(text: [UInt16], parts: [(range: Range<Int>, kind: SentenceDiff.Part.Kind)]) {
        dressed = (text, parts)
        let preferences = WritePreferences.shared, paper = preferences.paper.paper(for: page.editor.effectiveAppearance), size = CGFloat(preferences.shownSize)
        let height = editor.enclosingScrollView?.contentView.bounds.minY, isFirst = editor.string.isEmpty
        editor.column = page.editor.column
        editor.string = String(decoding: text, as: UTF16.self)
        _ = styler.use(preferences.face, size: size, isNight: paper.isDark, gutter: editor.gutter)
        styler.editor = editor
        editor.defaultParagraphStyle = styler.paragraphStyle
        look.use(paper, light: .off, ink: false, keepsLine: false, size: size)
        guard let storage = editor.textStorage else { return }
        styler.restyle(storage)
        let gone = parts.filter { $0.kind == .gone }.map { LensWork.trimmed($0.range, text) }
        storage.beginEditing()
        for one in gone { storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: paper.strike.colour], range: NSRange(one)) }
        storage.endEditing()
        tints = parts.filter { $0.kind == .new }.map { LensWork.trimmed($0.range, text) }
        look.paint(gone.map { .init(range: $0, colour: paper.deletion) })
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        if !isFirst, let height, let clip = editor.enclosingScrollView?.contentView { editor.layoutSubtreeIfNeeded(); clip.scroll(to: NSPoint(x: 0, y: clip.nearest(height))) }
        draw()
    }

    /// The window got wider or narrower. While its edge is dragged, the text waits.
    private func gutterChanged() {
        resizing?.cancel()
        resizing = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil, let self, let dressed else { return }
            dress(text: dressed.text, parts: dressed.parts)
        }
    }
    private var resizing: Task<Void, Never>?
    private var dressed: (text: [UInt16], parts: [(range: Range<Int>, kind: SentenceDiff.Part.Kind)])?

    private func placeHead() {
        head.sizeToFit()
        // A label begins its words two points inside.
        head.frame = NSRect(x: editor.columnStart - 2, y: -44, width: min(editor.column, head.frame.width + 4), height: head.frame.height)
    }

    @objc private func moved() { draw() }
    func pageMoved() { draw() }

    private func draw() {
        let near = editor.nearby, paper = look.paper
        let new = MarksView.Shape(colour: paper.insertion.colour)
        for one in tints where one.overlaps(near) { new.path.add(tint: editor.lines(of: one.clamped(to: near))) }
        // Who can't tell the colours apart gets dots below.
        let dots = MarksView.Shape(colour: paper.second.colour)
        if NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor {
            for one in tints where one.overlaps(near) { dots.path.add(dots: editor.lines(of: one.clamped(to: near))) }
        }
        drawing.show([new, dots])
        placeHead()
        guard let diff, let change, places.indices.contains(change), let line = editor.lines(of: places[change].lowerBound..<(places[change].lowerBound + 1)).first else { frame.beside.show([]); return }
        let words = diff.items[change].kind == .new ? "Take it out" : "Put it back", isTight = editor.columnStart < 120
        let style = NSMutableParagraphStyle(); style.alignment = .right
        button.cell?.wraps = isTight
        // A narrow margin has room for two short lines.
        button.attributedTitle = NSAttributedString(string: isTight ? words.replacingOccurrences(of: "it ", with: "it\n") : words, attributes: [.font: NSFont.systemFont(ofSize: 13 * Around.scale, weight: .semibold), .foregroundColor: WriterColor.ink, .paragraphStyle: style])
        button.setAccessibilityLabel(words)
        frame.beside.show([.init(id: "back", view: button, middle: frame.beside.convert(NSPoint(x: 0, y: line.rect.midY), from: editor).y, isLeft: true)])
    }

    private func showRail() {
        rail.rootView = AnyView(InMargin(isRaised: frame.isNarrow) { Rail(stops: stops, chosen: chosen) { [weak self] in self?.show($0) } })
        frame.view.needsLayout = true
    }

    // MARK: Keys

    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        let isFine = event.modifierFlags.contains(.option)
        switch Int(event.keyCode) {
        case 123: travel(1, isFine)
        case 124: travel(-1, isFine)
        case 125,
             48 where !event.modifierFlags.contains(.shift): step(1)
        case 126, 48: step(-1)
        case 36, 76: if isFine { putAllBack() } else { putBack() }
        case 53, 116, 121, 115, 119: return false
        default:
            if !saidIt { saidIt = true; document.notice = PageNotice(text: "You are looking back. ⌘1 goes on writing."); head.stringValue = "You are looking back. ⌘1 goes on writing."; placeHead() }
        }
        return true
    }

    /// Back in time, or forward.
    private func travel(_ by: Int, _ isFine: Bool) {
        guard !stops.isEmpty else { return }
        if isFine {
            let all: [Int64?] = [nil] + versions.reversed().map(\.id), here = all.firstIndex(of: chosen) ?? 0
            show(all[min(max(0, here + by), all.count - 1)]); return
        }
        let here = stops.firstIndex { $0.id == chosen } ?? {
            let at = versions.first { $0.id == chosen }?.madeAt ?? 0
            return (stops.firstIndex { $0.at < at } ?? stops.count) - (by > 0 ? 1 : 0)
        }()
        show(stops[min(max(0, here + by), stops.count - 1)].id)
    }

    private func step(_ by: Int) {
        guard let diff, let change else { return }
        let next = by > 0 ? diff.changes.first { $0 > change } : diff.changes.last { $0 < change }
        guard let next else { return }
        self.change = next
        look.bring(places[next].lowerBound)
        draw()
    }

    private func click(_ point: NSPoint) -> Bool {
        guard let diff else { return false }
        let place = editor.characterIndexForInsertion(at: point)
        guard let hit = diff.changes.first(where: { places[$0].contains(place) }) else { return false }
        change = hit; draw()
        page.window?.makeFirstResponder(editor)
        return true
    }

    @objc func putBack() {
        guard let diff, let change, let repair = diff.putBack(change), page.text.length == diff.now.count else { return }
        document.keepVersion(.big)
        let end = repair.range.lowerBound + repair.words.count, isNew = diff.items[change].kind == .new
        document.puttingBack { page.hands.make(TextMove(range: repair.range, replacement: String(decoding: repair.words, as: UTF16.self), selection: end..<end, name: isNew ? "Take It Out" : "Put It Back", cause: .formatting), as: .recover) }
        show(chosen)
    }

    /// The text as it was then.
    private func putAllBack() {
        guard let diff, !diff.changes.isEmpty else { return }
        document.keepVersion(.big)
        document.puttingBack { document.takeIn(NativeText.utf8(of: diff.then), named: "Put Everything Back") }
        show(chosen)
    }
}

/// The few versions worth going back to, on a line through time.
private struct Rail: View {
    let stops: [Stop], chosen: Int64?
    let onChoose: (Int64?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.offset) { place, stop in
                let isChosen = stop.id == chosen
                Button { onChoose(stop.id) } label: {
                    HStack(alignment: .top, spacing: 14) {
                        Circle().fill(Color(nsColor: isChosen || stop.id == nil ? WriterColor.ink : WriterColor.paper))
                            .overlay(Circle().strokeBorder(Color(nsColor: isChosen || stop.id == nil ? WriterColor.ink : WriterColor.rest), lineWidth: 1))
                            // The chosen one is told by its size too, around the same middle.
                            .frame(width: isChosen ? 13 : 11, height: isChosen ? 13 : 11).frame(width: 11, height: 11).padding(.top, 4)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stop.title).fontWeight(isChosen ? .semibold : .regular).foregroundStyle(Color(nsColor: WriterColor.ink))
                            if let note = stop.note { Text(note).foregroundStyle(.quiet) }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: 224, height: place == stops.count - 1 ? 40 : 64, alignment: .topLeading).contentShape(.rect)
                    .background(alignment: .topLeading) {
                        if place < stops.count - 1 { Rectangle().fill(Color(nsColor: WriterColor.line)).frame(width: 1, height: 64).offset(x: 5, y: 10) }
                    }
                }
                .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .font(.system(size: 13 * Around.scale))
    }
}
