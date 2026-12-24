import AppKit
import Combine
import SwiftUI
import WriterFoundation
import WriterNostr

/// The page Publish: the article, the column beside it, and what readers said,
/// level with their sentences.
@MainActor
final class PublishController: NSObject, NSMenuItemValidation {
    let model: PublishModel
    let page = ReaderPage()
    let view: PublishView
    private let center: NostrCenter, outside = PublishOutside()
    private weak var window: WriterWindowController?
    private let rail: NSHostingView<AnyView>
    private var watching: [AnyCancellable] = []
    private var comparing: Task<Void, Never>?
    private var isDrawing = false, hasArrived = false
    private var shown = "", shownPictures: [String: ObjectIdentifier] = [:], shownNames: [String: String] = [:], shownWidth: CGFloat = 0
    private var hosts: [String: (words: AnyHashable, view: NSHostingView<AnyView>)] = [:]
    private var showsFar = false
    private var document: WriterDocument { model.document }

    init(document: WriterDocument, center: NostrCenter, window: WriterWindowController) {
        model = PublishModel(document: document, center: center)
        self.center = center; self.window = window
        rail = NSHostingView(rootView: AnyView(EmptyView()))
        view = PublishView(page: page, rail: rail)
        super.init()
        rail.safeAreaRegions = []
        rail.rootView = AnyView(ViewThatFits(in: .vertical) {
            PublishRail(model: model, center: center, outside: outside)
            ScrollView(.vertical, showsIndicators: false) { PublishRail(model: model, center: center, outside: outside).padding(.bottom, 20) }
        }.frame(width: 224, alignment: .topLeading))
        outside.toggleDraft = { [weak document] in document?.toggleEncryptedDraft(nil) }
        outside.showNames = { (NSApp.delegate as? AppDelegate)?.showNostrSettings() }
        outside.showInText = { [weak self] in self?.showInText($0) }
        page.onTitle = { [weak self] in self?.model.set(title: $0) }
        page.onSummary = { [weak self] in self?.model.set(summary: $0) }
        page.onMove = { [weak self] in self?.placeNotes() }
        view.onRoom = { [weak self] in self?.later() }
        view.isHeldByRail = { [weak self] in self?.placeNotes() }
        page.setAccessibilityIdentifier("publish-page")
    }

    func start() {
        // Everything that changed in one turn is drawn once.
        for change in [model.objectWillChange, center.objectWillChange] { watching.append(change.sink { [weak self] _ in self?.later() }) }
        NotificationCenter.default.addObserver(self, selector: #selector(nostrChanged), name: NostrCenter.didChange, object: center)
        model.open()
        later()
    }

    func stop() {
        model.close(); comparing?.cancel(); watching = []
        NotificationCenter.default.removeObserver(self)
        view.beside.show([]); hosts = [:]
    }

    func sourceChanged() { model.textChanged() }
    @objc private func nostrChanged() { later() }

    private func later() {
        guard !isDrawing else { return }
        isDrawing = true
        DispatchQueue.main.async { [weak self] in self?.isDrawing = false; self?.draw() }
    }

    // MARK: Drawing

    private func draw() {
        model.nameMayHaveChanged()
        let text = model.text, published = model.published, name = center.active?.label ?? ""
        let isRevision = model.mode == .revision
        page.isTitleOpen = model.isTitleInText
        page.show(title: text.title, summary: text.summary, byline: PublishWords.byline(name, publishedAt: published?.publishedAt, isRevision: isRevision, revisedAt: isRevision ? nil : model.look?.newest?.createdAt))
        page.bylineMenu = published == nil ? nil : menu
        let names = model.mentions, pictures = model.shownPictures, marks = pictures.mapValues(ObjectIdentifier.init), width = page.column.upperBound - page.column.lowerBound
        if shown != text.content || names != shownNames || marks != shownPictures || width != shownWidth {
            (shown, shownNames, shownPictures, shownWidth) = (text.content, names, marks, width)
            page.show(article: ReaderText(names: names, pictures: pictures, width: width).set(text.content))
            arrive()
        }
        if outside.isDraft != (document.nostrStatus.draftIdentity != nil) { outside.isDraft.toggle() }
        view.needsLayout = true
        compare()
        window?.sayFooter()
    }

    /// The same place as in Write.
    private func arrive() {
        guard !hasArrived, !shown.isEmpty, let words = document.pageController?.editor.textStorage?.mutableString else { return }
        hasArrived = true
        page.layoutSubtreeIfNeeded()
        let caret = document.pageController?.editor.selectedRange().location ?? 0
        guard caret > 0, caret <= words.length else { return }
        let row = words.substring(with: words.paragraphRange(for: NSRange(location: caret, length: 0)))
        // Its longest stretch without a sign of its form.
        guard let plain = row.split(whereSeparator: { "*_`[]()#>\n~".contains($0) }).max(by: { $0.count < $1.count }), plain.count > 8,
              let place = ReaderWord.place(of: String(plain.prefix(80)), in: page.body.string), place.location > 200 else { return }
        page.go(to: place)
    }

    /// The first words one sees, to go on with in Write.
    func showInText(_ words: String) {
        guard let window, let editor = document.pageController?.editor else { return }
        let found = (editor.string as NSString).range(of: words)
        window.go(to: .write)
        if let range = Range(found), found.location != NSNotFound { document.pageController?.go(to: range) }
    }

    // MARK: What is new, and what readers marked

    private var isUnchanged: Bool { model.mode == .settled || model.mode == .sent }
    private var comparedWith = ""

    private func compare() {
        let now = page.body.string
        if isUnchanged {
            comparing?.cancel(); comparedWith = ""
            page.tints = model.readers.compactMap { word in word.kind == .mark || word.words != nil ? word.words.flatMap { ReaderWord.place(of: $0, in: now) } : nil }.reduce(into: []) { all, range in
                if !all.contains(where: { $0.range == range }) { all.append(.init(range: range, kind: .marked)) }
            }
        } else if model.mode == .revision, let there = model.look?.newest {
            let key = there.event.hex + now
            guard key != comparedWith else { return }
            comparedWith = key
            let then = ReaderText(names: shownNames).set(there.content).string
            comparing?.cancel()
            comparing = Task { [weak self] in
                let (tints, said) = await Task.detached(priority: .userInitiated) { Self.compare(then, now) }.value
                guard let self, !Task.isCancelled else { return }
                self.page.tints = tints; self.outside.changes = said
            }
        } else { comparing?.cancel(); comparedWith = ""; page.tints = []; outside.changes = nil }
        placeNotes()
    }

    nonisolated static func compare(_ then: String, _ now: String) -> ([ReaderPage.Tint], String) {
        let diff = SentenceDiff(then: Array(then.utf16), now: Array(now.utf16))
        var tints: [ReaderPage.Tint] = []
        for item in diff.items where item.kind == .new || item.kind == .changed {
            guard let place = item.now else { continue }
            var at = diff.unitsNow[place].words.lowerBound
            for part in diff.parts(of: item) where part.kind != .gone {
                if part.kind == .new, !part.words.isEmpty { tints.append(.init(range: NSRange(location: at, length: part.words.count), kind: .new)) }
                at += part.words.count
            }
        }
        return (tints, PublishWords.changes(new: diff.count(.new), changed: diff.count(.changed), gone: diff.count(.gone)))
    }

    var footer: String { isUnchanged && !model.readers.isEmpty ? "What readers marked and wrote. No counts, no ranking." : "" }

    /// Readers' words, level with what they belong to.
    private func placeNotes() {
        guard isUnchanged, !model.readers.isEmpty, model.published != nil else { if !hosts.isEmpty { hosts = [:]; view.beside.show([]) }; return }
        let text = page.body.string, end = max(0, text.utf16.count - 1), (near, far) = model.heard
        let said = showsFar ? near + far : near
        var places: [EventID: Int] = [:]
        for word in model.readers { if let words = word.words, let found = ReaderWord.place(of: words, in: text) { places[word.id] = NSMaxRange(found) - 1 } }
        // An answer stands where the word it answers stands.
        for word in model.readers where places[word.id] == nil { if let above = word.answers, let place = places[above] { places[word.id] = place } }
        var pieces: [BesideView.Piece] = [], used: Set<String> = []
        func put(_ id: String, _ words: AnyHashable, at place: Int, _ make: () -> AnyView) {
            guard let middle = page.middle(of: place) else { return }
            let host: NSHostingView<AnyView>
            if let known = hosts[id] { host = known.view; if known.words != words { host.rootView = make(); hosts[id] = (words, host) } }
            else { host = NSHostingView(rootView: make()); host.safeAreaRegions = []; hosts[id] = (words, host) }
            used.insert(id)
            pieces.append(.init(id: id, view: host, middle: middle))
        }
        for word in said {
            let name = model.name(of: word.author)
            put(word.id.hex, [word.id.hex, name], at: places[word.id] ?? end) {
                AnyView(ReaderNote(name: name, word: word, showsWords: places[word.id] == nil && word.kind == .mark, onAnswer: { [model] in await model.answer(word, with: $0) }, onResize: { [weak self] in self?.placeNotes() }))
            }
        }
        if !far.isEmpty, !showsFar {
            put("far", far.count, at: end) {
                let count = SentenceDiff.inWords(far.count)
                return AnyView(WordButton("\(count.prefix(1).uppercased() + count.dropFirst()) from \(far.count == 1 ? "somebody" : "people") you don’t follow") { [weak self] in self?.showsFar = true; self?.placeNotes() }.frame(width: 224, alignment: .leading))
            }
        }
        for id in hosts.keys where !used.contains(id) { hosts[id] = nil }
        view.beside.floor = rail.isHidden ? 0 : rail.frame.maxY + 6
        view.beside.show(pieces)
    }

    // MARK: Commands

    private var menu: NSMenu {
        let menu = NSMenu()
        for (title, action) in [("Copy Link", #selector(copyLink(_:))), ("Open in the Browser…", #selector(openLink(_:))), ("Take It Down…", #selector(takeItDown(_:)))] as [(String, Selector)] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { model.published != nil }

    @objc private func copyLink(_ sender: Any?) { model.copyLink(asNostr: NSEvent.modifierFlags.contains(.option)) }
    @objc private func openLink(_ sender: Any?) { if let link = model.link, let url = URL(string: link) { LinkQuestion.ask(url, in: view.window) } }
    @objc func takeItDown(_ sender: Any?) {
        guard let window = view.window, let published = model.published else { return }
        let alert = NSAlert()
        alert.messageText = "Take down “\(published.title)”?"
        alert.informativeText = "The relays are asked to delete it. Relays may keep it, and so may everybody who has read it. Your text stays here."
        alert.addButton(withTitle: "Take It Down"); alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [model] in if $0 == .alertFirstButtonReturn { Task { await model.takeDown() } } }
    }
}

/// Where the parts of Publish lie. It begins 56 below the window's edge.
@MainActor
final class PublishView: NSView {
    let page: ReaderPage, rail: NSView, beside = BesideView()
    var onRoom: (() -> Void)?, isHeldByRail: (() -> Void)?
    private var railEnd: CGFloat = 0

    init(page: ReaderPage, rail: NSView) {
        self.page = page; self.rail = rail
        super.init(frame: .zero)
        for one in [page, beside, rail] as [NSView] { addSubview(one) }
        setAccessibilityLabel("Publish")
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// The column begins where it begins in Write, and gives way to the rail.
    static func places(in width: CGFloat) -> (column: ClosedRange<CGFloat>, rail: CGFloat) {
        let usual = ((width - 680) / 2).rounded(.down), start = max(24, min(usual, width - 24 - 224 - 32 - ReaderPage.widest))
        let end = min(ReaderPage.widest, width - start - 32 - 224 - 24)
        return (start...(start + max(200, end)), max(start + end + 32, min(start + 712, width - 24 - 224)))
    }

    override func layout() {
        super.layout()
        let places = Self.places(in: bounds.width), old = page.column
        page.frame = bounds; page.column = places.column
        beside.frame = bounds; beside.column = places.column.lowerBound...(places.rail - 32)
        let height = min(rail.fittingSize.height, max(0, bounds.height - ReaderPage.top - 24))
        rail.frame = NSRect(x: places.rail, y: ReaderPage.top, width: 224, height: height)
        if old != places.column { onRoom?() }
        if railEnd != rail.frame.maxY { railEnd = rail.frame.maxY; DispatchQueue.main.async { [weak self] in self?.isHeldByRail?() } }
    }
}

/// One reader, what they marked or wrote, and a line for an answer.
struct ReaderNote: View {
    let name: String
    let word: ReaderWord
    /// The marked words aren't in the article any more, so they stand here.
    let showsWords: Bool
    let onAnswer: (String) async -> Bool
    let onResize: () -> Void
    @State private var isAnswering = false
    @State private var answer = ""
    @State private var saidAt: Date?
    @StateObject private var soon = Soon()

    init(name: String, word: ReaderWord, showsWords: Bool, onAnswer: @escaping (String) async -> Bool, onResize: @escaping () -> Void) {
        self.name = name; self.word = word; self.showsWords = showsWords; self.onAnswer = onAnswer; self.onResize = onResize
        let begun = PublishModel.answers[word.id] ?? ""
        _answer = State(initialValue: begun); _isAnswering = State(initialValue: !begun.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(String(name.first ?? "?").uppercased()).font(.system(size: 11 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: WriterColor.paper)).frame(width: 20, height: 20)
                    .background(Color(nsColor: WriterColor.link), in: .circle).accessibilityHidden(true)
                Text(name).font(.system(size: 13 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: WriterColor.ink)).lineLimit(1)
            }
            if showsWords, let words = word.words { Text("“\(words)”").italic().lineLimit(4) }
            Text(word.text.isEmpty ? "Marked this sentence." : Self.linked(word.text)).lineLimit(12).textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in LinkQuestion.ask(url, in: NSApp.keyWindow); return .handled })
            if let began = soon.began {
                SoonLine(began: began, seconds: soon.seconds)
                WordButton("Take it back", isStrong: true) { soon.takeBack() }
            } else if let saidAt { Text("Answered at \(PublishWords.time(saidAt))") }
            else if isAnswering {
                WordField(text: $answer, size: 15, line: 24, label: "Your answer to \(name)", sendsOnReturn: true, onSend: send, onEscape: { isAnswering = false })
                HStack(spacing: 14) { WordButton("Send", isStrong: true, act: send); WordButton("Leave it") { isAnswering = false } }
            } else { WordButton("Answer", isStrong: true) { isAnswering = true } }
        }
        .font(.system(size: 13 * Around.scale)).lineSpacing(3).foregroundStyle(.quiet).frame(width: 224, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in onResize() }
        .accessibilityElement(children: .contain).accessibilityLabel(name)
        .onChange(of: answer) { _, new in PublishModel.answers[word.id] = new.isEmpty ? nil : new }
        .onDisappear { soon.takeBack() }
    }

    private func send() {
        let words = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        soon.start { Task { if await onAnswer(words) { saidAt = Date(); isAnswering = false; answer = "" } } }
    }

    private static let finder = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    static func linked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        for match in finder?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            guard let url = match.url, ["http", "https"].contains(url.scheme ?? ""), let range = Range(match.range, in: text), let place = Range(range, in: out) else { continue }
            out[place].link = url
        }
        return out
    }
}
