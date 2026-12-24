import AppKit
import KeyboardShortcuts
import SwiftUI
import WriterFoundation
import WriterNostr

/// One sentence for everybody. It is signed only once the seconds to take it
/// back are over.
@MainActor
final class SayModel: ObservableObject {
    @Published var text = "" { didSet { if text != oldValue { keepDraft() } } }
    @Published var problem: String?
    @Published private(set) var sent: UUID?
    @Published private(set) var isSending = false
    /// Changes whenever the card comes forward, so that the keys go there.
    @Published var turn = 0
    /// The published article the sentence comes from.
    @Published private(set) var article: ArticleNote.Published?
    let center: NostrCenter, soon: Soon
    private let desk: WriterDesk
    private var saving: Task<Void, Never>?
    private var isLoaded = false
    var onSaid: () -> Void = {}

    static let isBecomingAText = 280

    init(center: NostrCenter, desk: WriterDesk, seconds: Double = 4) { self.center = center; self.desk = desk; soon = Soon(seconds: seconds) }

    func load() async {
        _ = try? await center.services()
        guard !isLoaded else { return }
        isLoaded = true
        if text.isEmpty { text = desk.quickNote }
    }

    /// Words from a text. Something unsent that stands here already stays.
    func begin(with words: String, from article: ArticleNote.Published?) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !soon.isRunning, !isSending else { return }
        if !isLoaded { isLoaded = true; if text.isEmpty { text = desk.quickNote } }
        let before = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !before.contains(words) { text = before.isEmpty ? words : before + "\n\n" + words }
        self.article = article
        sent = nil
    }
    func leaveArticle() { article = nil }

    /// What stands here is still here tomorrow.
    private func keepDraft() {
        saving?.cancel()
        saving = Task { [text, desk] in
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            desk.quickNote = text
        }
    }

    func flush() async {
        soon.takeBack()
        // Before the draft is loaded, an empty text would replace what was kept.
        guard isLoaded || !text.isEmpty else { return }
        saving?.cancel()
        desk.quickNote = sent == nil ? text : ""
        await desk.settle()
    }

    var canSay: Bool { !soon.isRunning && !isSending && sent == nil && center.active?.canSign == true && !center.relays.publicURLs.isEmpty && !text.allSatisfy(\.isWhitespace) }

    func say() {
        guard canSay else { return }
        problem = nil
        soon.start { [weak self] in Task { await self?.send() } }
    }

    /// What goes out: the words, and a link to where they come from.
    static func made(_ words: String, from article: ArticleNote.Published?) -> PublicText {
        let known = PublicText.note(words).people.reduce(into: [String: PublicText.Person]()) { found, one in found[one.name] = one.person ?? PublishModel.known(one.name) }
        return PublicText.note(article?.link.map { words + "\n\nnostr:" + $0 } ?? words, people: known)
    }

    /// The words leave the card only once the outbox holds them.
    func send() async {
        guard let identity = center.active, !isSending else { return }
        isSending = true
        defer { isSending = false }
        do {
            let item = try await center.services().publisher.say(Self.made(text, from: article), to: center.relays.publicURLs, as: identity.id)
            saving?.cancel()
            desk.quickNote = ""
            await desk.settle()
            sent = item.id
            onSaid()
        } catch { problem = error.localizedDescription }
    }

    /// The card is empty again.
    func rest() { if sent != nil { sent = nil; article = nil; text = "" } }

    var link: String? { sent.flatMap(center.item)?.links.map { "https://njump.me/" + $0.exact } }
    var saidWords: String? {
        guard let item = sent.flatMap(center.item) else { return sent == nil ? nil : "On its way" }
        guard item.arrived > 0 else { let said = PublishWords.arrival(item, verb: "Said"); return item.isSettled && item.accepted == 0 ? said.title + ". " + said.text : "On its way" }
        return "Said at \(PublishWords.time(item.createdAt)), on \(SentenceDiff.inWords(item.arrived)) \(item.arrived == 1 ? "relay" : "relays")"
    }
}

struct SayCard: View {
    @ObservedObject var model: SayModel
    @ObservedObject var center: NostrCenter
    @ObservedObject var soon: Soon
    var onSetUp: () -> Void, onOpenAsText: () -> Void, onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScrollView(.vertical, showsIndicators: false) {
                WordField(text: $model.text, isEditable: !soon.isRunning && model.sent == nil && !model.isSending, turn: model.turn, label: "One sentence", onSend: { model.say() }, onEscape: escape)
                    .overlay(alignment: .topLeading) {
                        if model.text.isEmpty { Text("One sentence").font(Font(WritePreferences.shared.face.font(.init(size: 21)))).foregroundStyle(Color(nsColor: WriterColor.rest)).frame(height: 34).allowsHitTesting(false).accessibilityHidden(true) }
                    }
            }.frame(minHeight: 102, maxHeight: 408).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: 14) { foot }.frame(minHeight: 34)
        }
        .padding(.init(top: 26, leading: 30, bottom: 20, trailing: 30))
        .frame(width: 540)
        .background(Color(nsColor: WriterColor.paper), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(nsColor: WriterColor.line).opacity(0.6)))
        .onExitCommand(perform: escape)
        .accessibilityElement(children: .contain).accessibilityIdentifier("say-card")
    }

    private func escape() { if !soon.takeBack() { onClose() } }

    @ViewBuilder private var foot: some View {
        if let began = soon.began {
            SoonLine(began: began, seconds: soon.seconds)
            Spacer()
            WordButton("Take it back", isStrong: true) { soon.takeBack() }
        } else if let said = model.saidWords {
            quiet(said).accessibilityIdentifier("say-said")
            Spacer()
            if let link = model.link { WordButton("Copy link", isStrong: true) { Pasteboard.copy(link) } }
        } else if let problem = model.problem {
            Text(problem).font(.system(size: 13)).foregroundStyle(Color(nsColor: WriterColor.ember)).lineLimit(3)
            Spacer()
            button
        } else {
            if center.active?.canSign != true { WordButton("Choose a name first", isStrong: true, act: onSetUp) }
            else if center.relays.publicURLs.isEmpty { WordButton("Choose relays first", isStrong: true, act: onSetUp) }
            else if model.text.count >= SayModel.isBecomingAText { quiet("This is becoming a text"); WordButton("Open it as one", isStrong: true, act: onOpenAsText) }
            else if let article = model.article { quiet("Links to “\(article.title)”").lineLimit(1); WordButton("Leave it out") { model.leaveArticle() } }
            else { quiet(center.active?.label ?? "").lineLimit(1) }
            Spacer()
            button
        }
    }
    private func quiet(_ words: String) -> some View { Text(words).font(.system(size: 13)).foregroundStyle(.quiet) }
    private var button: some View {
        Button { model.say() } label: {
            Text("Say it").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color(nsColor: model.canSay ? WriterColor.paper : WriterColor.quiet)).padding(.horizontal, 16).frame(height: 34)
                .background(Color(nsColor: model.canSay ? WriterColor.ink : WriterColor.line), in: .rect(cornerRadius: 8)).contentShape(.rect)
        }.buttonStyle(SteadyButton()).disabled(!model.canSay).accessibilityIdentifier("say-it")
    }
}

/// The card over whatever the author is doing. It takes the keys without
/// switching apps, so that sending returns them to where they were.
@MainActor
final class SayController: NSObject {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        var onCancel: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }

    let model: SayModel
    private var panel: Panel?
    private var menuBarItem: NSStatusItem?
    private var leaving: Task<Void, Never>?

    init(center: NostrCenter, desk: WriterDesk) {
        model = SayModel(center: center, desk: desk)
        super.init()
        model.onSaid = { [weak self] in self?.leaveSoon() }
    }

    func flush() async { await model.flush() }

    func start() {
        KeyboardShortcuts.onKeyUp(for: .quickPost) { [weak self] in self?.toggle() }
        updateMenuBarItem()
    }

    func updateMenuBarItem() {
        if ApplicationEnvironment.defaults.bool(forKey: "quickPostInMenuBar") {
            guard menuBarItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Say one sentence")
            item.button?.target = self; item.button?.action = #selector(menuBarClicked(_:))
            menuBarItem = item
        } else if let item = menuBarItem { NSStatusBar.system.removeStatusItem(item); menuBarItem = nil }
    }

    @objc private func menuBarClicked(_ sender: Any?) { toggle() }
    private func toggle() { if panel?.isKeyWindow == true { close() } else { show() } }

    func show() {
        guard (NSApp.delegate as? AppDelegate)?.focus.permits(.quickPost) ?? true else { return }
        leaving?.cancel()
        model.rest()
        // A chosen passage in the text in front comes along.
        if NSApp.isActive, let window = NSApp.keyWindow?.windowController as? WriterWindowController, let words = window.chosenWords {
            let author = model.center.active.flatMap { try? $0.publicKey.hex }
            model.begin(with: words, from: author.flatMap { window.writerDocument.note.article.flatMap(ArticleNote.init)?.article(of: $0) })
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        model.turn += 1
        Task { await model.load() }
    }

    private func close() { leaving?.cancel(); panel?.orderOut(nil); model.rest() }

    /// It has been read by then, unless the mouse rests on it or nothing arrived.
    private func leaveSoon() {
        leaving?.cancel()
        leaving = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
            while let self, let panel = self.panel, panel.isVisible {
                let hasArrived = self.model.sent.flatMap(self.model.center.item)?.arrived ?? 0 > 0
                if hasArrived, !panel.frame.contains(NSEvent.mouseLocation) { self.close(); return }
                guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            }
        }
    }

    private func makePanel() -> Panel {
        let host = NSHostingController(rootView: SayCard(model: model, center: model.center, soon: model.soon,
            onSetUp: { [weak self] in self?.setUp() }, onOpenAsText: { [weak self] in self?.openAsText() }, onClose: { [weak self] in self?.close() }))
        host.sizingOptions = [.preferredContentSize]
        let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 212), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = host
        panel.title = "Say one sentence"
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onCancel = { [weak self] in if let self, !self.model.soon.takeBack() { self.close() } }
        if let screen = NSScreen.main?.visibleFrame { panel.setFrameTopLeftPoint(NSPoint(x: screen.midX - 270, y: screen.maxY - screen.height * 0.18)) }
        return panel
    }

    private func setUp() {
        close()
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.showNostrSettings()
    }

    /// The card lets go of the words only after the text has its file.
    private func openAsText() {
        do {
            let words = model.text, document = try WriterDocument.open(Data(words.utf8))
            NSApp.activate(ignoringOtherApps: true)
            panel?.orderOut(nil)
            Task { if await document.saveNow(), model.text == words { model.text = "" } }
        } catch { model.problem = error.localizedDescription }
    }
}
