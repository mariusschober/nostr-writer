import AppKit
import Combine
import SwiftUI
import WriterFoundation
import WriterNostr
import WriterStorage

/// One window. It shows one text after another, and around the text whatever
/// the author asks for.
@MainActor
final class WriterWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    private(set) var writerDocument: WriterDocument
    private(set) var page: PageController
    let frame = WriterFrame()
    private let preferences = WritePreferences.shared
    private var chrome: QuietChrome?
    var revise: ReviseController?
    private(set) var otherMacs: OtherMacs?
    /// The one question about a second copy stands in the margin.
    var asksForCopy = false
    private(set) var copies: CopiesController?
    let reader = Reader()
    var pastCard: SentencePastCard?
    var asideList: AsideList?
    var asideStays = false
    var ownWords: OwnWords?
    private let held = HeldKey()
    /// The article as readers will have it.
    private(set) var publish: PublishController?
    /// The pages of a PDF or of the printer, in front of everything else.
    private(set) var preview: ExportPreviewController?
    private var isShowingWay = false
    private var focusNotice: AnyCancellable?
    private var showsSettings = false
    private(set) var opener: OpenModel?
    private(set) lazy var session: SessionController? = focus.map { SessionController(window: self, center: $0) }
    /// What stood around the page before a session began.
    private var beforeFocus: Bool?
    private var counting: Task<Void, Never>?
    private var resting: Task<Void, Never>?
    /// The last wish counts if several texts are asked for quickly.
    private var turn = 0
    private var focus: FocusCenter? { writerDocument.focus }
    private var keeper: LibraryKeeper { writerDocument.desk.keeper }

    static let smallest = NSSize(width: 760, height: 520)

    init(writerDocument: WriterDocument, dictationGate: DictationGate = .live) {
        self.writerDocument = writerDocument
        page = writerDocument.openPage(dictationGate: dictationGate) ?? PageController(writerDocument: writerDocument, dictationGate: dictationGate)
        let room = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? NSSize(width: 1240, height: 800)
        let fits = room.width >= 1240 && room.height >= 800
        let size = fits ? NSSize(width: 1240, height: 800) : NSSize(width: max(Self.smallest.width, room.width * 0.9), height: max(Self.smallest.height, room.height * 0.9))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Untitled"
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true; window.titlebarSeparatorStyle = .none
        // A row of tabs would push the page down. ⌘O and the drawer do their work.
        window.tabbingMode = .disallowed
        // The app remembers its windows itself, whatever the system is set to.
        window.isRestorable = false
        window.backgroundColor = WriterColor.paper
        super.init(window: window)
        window.delegate = self
        window.contentViewController = frame
        window.contentMinSize = Self.smallest
        window.setContentSize(size)
        chrome = QuietChrome(window: window, around: frame.around, circles: frame.circles)
        frame.onMouseMove = { [weak self] in self?.mouseMoved(to: $0) }
        frame.onRoomChange = { [weak self] in self?.roomChanged() }
        frame.lenses.onChoice = { [weak self] in self?.revise?.show($0) }
        frame.places.onChoice = { [weak self] in self?.go(to: $0) }
        frame.name.onRename = { [weak self] in self?.renameText(nil) }
        held.onHold = { [weak self] in self?.showKeys() }
        held.onRelease = { [weak self] in self?.frame.set(.keys, nil) }
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged(_:)), name: WritePreferences.didChangeNotification, object: nil)
        connect()
        window.contentView?.layoutSubtreeIfNeeded()
        placeLights()
        // Only now is the size final, so only now is there a middle.
        window.center()
        // `@Published` announces the coming value, so read it a moment later.
        focusNotice = focus?.$notice.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.page.refreshStatus() }
    }
    required init?(coder: NSCoder) { nil }

    // MARK: - The text in it

    /// Puts the page of the text into the frame and listens to it.
    private func connect() {
        page.onTyping = { [weak self] in self?.typed() }
        page.onChange = { [weak self] in self?.textChanged() }
        page.editor.onLeave = { [weak self] in self?.chrome?.show(); self?.frame.leavePage($0) }
        page.onSelection = { [weak self] in self?.selectionChanged() }
        page.onStatus = { [weak self] in self?.statusChanged() }
        page.onEscape = { [weak self] in self?.escape() ?? false }
        page.onEdit = { [weak self] in self?.textEdited($0) }
        page.onPageMoved = { [weak self] in self?.revise?.pageMoved(); self?.otherMacs?.pageMoved() }
        page.onSources = { [weak self] in if self?.revise?.lens == .sources { self?.revise?.textChanged() } }
        page.onAside = { [weak self] in self?.asideList?.write() }
        page.onSetAside = { [weak self] in if self?.asideList == nil { self?.showAside(stays: false) } }
        frame.show(page)
        page.applyPreferences()
        window?.initialFirstResponder = page.editor
        arrive(at: writerDocument.place)
        page.refreshStatus()
    }

    /// Another text in this window. What was written before is on the disk first,
    /// without a question; if that fails, everything stays as it is.
    @discardableResult
    func show(_ new: WriterDocument, at place: Range<Int>? = nil) async -> Bool {
        turn += 1
        let mine = turn, old = writerDocument
        guard new !== old else { if let place { page.go(to: place) }; return true }
        // A text that another window shows is not torn from there.
        if let other = new.shownIn, other !== self {
            other.showWindow(nil)
            if let place { other.page.go(to: place) }
            return true
        }
        // A session belongs to its text.
        if focus?.isRunning(in: old) == true {
            guard focus?.permits(.openDocument) ?? true else { return false }
            new.showWindows()
            if let place { new.pageController?.go(to: place) }
            return true
        }
        guard await old.saveNow(), mine == turn, !new.isClosed, !old.isClosed, new.openPage() != nil else { return false }
        change(to: new)
        old.desk.rest(old)
        if let place { page.go(to: place) }
        return true
    }

    private func change(to new: WriterDocument) {
        guard let next = new.openPage() else { return }
        let old = writerDocument
        closeOpener(); closePreview(); closeCopies(); closePublish(); closePast(); endOtherMacs(); leaveOwnWords(); closeAside(); reader.stop(); endRevise()
        counting?.cancel()
        page.dictation.stop()
        page.onTyping = nil; page.onChange = nil; page.editor.onLeave = nil; page.onSelection = nil; page.onStatus = nil; page.onEscape = nil; page.onEdit = nil; page.onPageMoved = nil; page.onSources = nil; page.onAside = nil; page.onSetAside = nil
        old.removeWindowController(self)
        writerDocument = new
        page = next
        new.addWindowController(self)
        connect()
        synchronizeWindowTitleWithDocumentName()
        if frame.isShown(.drawer) { showDrawer() }
        window?.makeFirstResponder(page.editor)
        new.desk.noteSession()
        writerDocument.lookForNewerDraft()
    }

    /// The text is gone from its place. The window goes on with the one written
    /// last before it, or with an empty page.
    func leave(_ document: WriterDocument) async {
        guard document === writerDocument, !document.isClosed else { return }
        turn += 1
        let gone = document.fileURL?.standardizedFileURL.path
        if keeper.hasBegun, let next = keeper.texts.first(where: { $0.path != gone && $0.isHere }), let other = try? await keeper.opened(next), other.shownIn == nil, other !== document { change(to: other); return }
        if let empty = try? emptyText() { change(to: empty) }
    }

    private func emptyText() throws -> WriterDocument {
        let new = try WriterDocument(type: WriterDocument.markdown)
        new.desk = writerDocument.desk
        NSDocumentController.shared.addDocument(new)
        return new
    }

    /// ⌘N: an empty page in this window.
    @objc func newDocument(_ sender: Any?) {
        guard focus?.permits(.newDocument) ?? true else { return }
        window?.makeFirstResponder(page.editor)
        // The page is empty already.
        guard page.text.length > 0 || writerDocument.fileURL != nil, let new = try? emptyText() else { return }
        Task { if await !show(new) { new.close() } }
    }

    /// Opens a text that the drawer or ⌘O showed.
    func open(_ text: LibraryText, inNewWindow: Bool, at place: Range<Int>? = nil) {
        guard focus?.permits(.openDocument) ?? true else { return }
        Task {
            do {
                let document = try await keeper.opened(text)
                if inNewWindow { document.showWindows(); if let place { document.pageController?.go(to: place) } }
                else { await show(document, at: place) }
            } catch {
                writerDocument.notice = PageNotice(text: "“\(text.title)” can’t be opened. It is where it was, unchanged.")
            }
        }
    }

    var shownTitle: String { writerDocument.displayName ?? "Untitled" }

    // MARK: - The window

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        placeLights()
        window?.makeFirstResponder(writerDocument.place == .publish ? publish?.view ?? frame.view : page.editor)
    }

    func windowDidBecomeKey(_ notification: Notification) { page.look.showCaret(); page.nextLine.comeBack(); held.watch(); writerDocument.lookForNewerDraft() }

    func windowDidResignKey(_ notification: Notification) { page.look.showCaret(); chrome?.show(); held.rest(); writerDocument.stepBack() }

    func windowDidResize(_ notification: Notification) { placeLights() }
    func windowDidExitFullScreen(_ notification: Notification) { placeLights() }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { writerDocument.undoManager }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let focus, focus.isRunning(in: writerDocument) else { return true }
        return focus.permits(.close)
    }

    func windowWillClose(_ notification: Notification) {
        session?.close()
        held.rest(); reader.stop(); endRevise(); counting?.cancel(); resting?.cancel()
        closePreview(); closePublish()
        NotificationCenter.default.removeObserver(self)
    }

    /// The three buttons stand on one line with the places.
    private func placeLights() {
        guard let window, !window.styleMask.contains(.fullScreen), let close = window.standardWindowButton(.closeButton), let bar = close.superview, let room = bar.superview, let outside = room.superview else { return }
        let height: CGFloat = 60
        room.frame = NSRect(x: 0, y: outside.bounds.height - height, width: outside.bounds.width, height: height)
        for (place, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            button.setFrameOrigin(NSPoint(x: 20 + CGFloat(place) * 20 + (12 - button.frame.width) / 2, y: ((height - button.frame.height) / 2).rounded()))
        }
    }

    private func mouseMoved(to place: NSPoint) {
        guard session?.night == nil else { return }
        chrome?.mouseMoved(to: place)
        let height = frame.view.bounds.height
        session?.mouseMoved(to: NSPoint(x: place.x, y: height - place.y))
        // The name comes when the mouse rests beside the lights.
        let here = frame.view.convert(place, from: nil), isThere = !frame.isBare && here.y < 56 && here.x < frame.places.frame.minX - 20
        guard isThere else { resting?.cancel(); resting = nil; frame.name.isHidden = true; return }
        guard frame.name.isHidden, resting == nil else { return }
        resting = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil, let self else { return }
            frame.name.show(shownTitle, writerDocument.fileURL)
            frame.name.isHidden = false
            resting = nil
        }
    }

    private func roomChanged() {
        if frame.isShown(.margin) { showMargin() }
        otherMacs?.pageMoved()
    }

    @objc private func preferencesChanged(_ notification: Notification) { frame.dress(); frame.view.needsLayout = true }

    // MARK: - What the page says

    private func typed() {
        session?.typed()
        if asideList != nil, !asideStays { closeAside() }
        chrome?.typing()
        // Over a narrow page, the next key wants the page back.
        if frame.isNarrow, frame.isShown(.drawer) { closeDrawer() }
        if frame.isNarrow, showsSettings { showsSettings = false; showMargin() }
    }

    private func textChanged() {
        count()
        revise?.textChanged(); otherMacs?.textChanged()
        publish?.sourceChanged()
        preview?.model.sourceChanged(to: writerDocument.sessionSnapshot)
    }

    private func selectionChanged() {
        count()
        revise?.selectionChanged(); otherMacs?.selectionChanged()
    }

    private func statusChanged() {
        // What needs the author is never hidden.
        if writerDocument.notice?.isProblem == true { chrome?.show() }
        if !frame.name.isHidden { frame.name.show(shownTitle, writerDocument.fileURL) }
        frame.placeFooter()
        if !showsSettings { showMargin() }
        preview?.model.sourceChanged(to: writerDocument.sessionSnapshot)
    }

    /// Words of a selection while writing; words and sentences while reading over.
    private func count() {
        let text = page.text, selection = page.editor.selectedRange()
        switch writerDocument.place {
        case .write:
            guard selection.length > 0, NSMaxRange(selection) <= text.length else { frame.say(lateLine); return }
            frame.say("\(text.words(in: selection).formatted()) of \(Self.words(text.words))")
        case .revise where revise != nil:
            guard selection.length > 0, NSMaxRange(selection) <= text.length else { if let said { frame.say(said) }; return }
            frame.say("\(text.words(in: selection).formatted()) of \(Self.words(text.words))")
        case .revise:
            counting?.cancel()
            guard selection.length == 0 || NSMaxRange(selection) > text.length else { frame.say("\(text.words(in: selection).formatted()) of \(Self.words(text.words))"); return }
            counting = Task { [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(250))) != nil, let self, let source = writerDocument.sessionSnapshot else { return }
                let sentences = await Task.detached(priority: .utility) { Sentences.count(in: source.string) }.value
                guard !Task.isCancelled, writerDocument.place == .revise else { return }
                frame.say("\(Self.words(page.text.words)), \(sentences.formatted()) \(sentences == 1 ? "sentence" : "sentences")")
            }
        case .publish: frame.say(publish?.footer.isEmpty == false ? publish!.footer : lateLine)
        }
    }
    func sayFooter() { if writerDocument.place == .publish { count() } }
    private var lateLine: String { writerDocument.nostr.map { OnItsWay.late($0.publications) } ?? "" }

    /// What the lens says, at the foot of the window.
    func say(_ words: String) { said = words; count() }

    private func textEdited(_ span: EditSpan) {
        revise?.textEdited(span); otherMacs?.textEdited(span)
        if let ownWords, !ownWords.edited(span) { DispatchQueue.main.async { [weak self] in self?.leaveOwnWords() } }
    }

    private static func words(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "word" : "words")" }

    /// Closes what lies over or beside the page, the last thing first.
    private func escape() -> Bool {
        if opener != nil { closeOpener(); return true }
        if isShowingWay { closeWay(); return true }
        if preview != nil { closePreview(); return true }
        if copies != nil { closeCopies(); return true }
        if reader.isReading { reader.cancel(); return true }
        if asideList != nil { closeAside(); return true }
        if showsSettings { showsSettings = false; showMargin(); return true }
        if frame.isShown(.drawer) { closeDrawer(); return true }
        if ownWords != nil { leaveOwnWords(); return true }
        if revise?.escape() == true { return true }
        guard let session, session.farewell != nil || focus?.isRunning(in: writerDocument) == true else { return false }
        let selection = page.editor.selectedRange()
        if selection.length > 0 { page.editor.setSelectedRange(NSRange(location: NSMaxRange(selection), length: 0)); return true }
        return session.escape()
    }

    /// Escape where the page itself doesn't have the keys.
    override func cancelOperation(_ sender: Any?) { _ = escape() }

    // MARK: - Three places

    @objc func showWrite(_ sender: Any?) { go(to: .write) }
    /// Pressed again, it takes the next lens.
    @objc func showRevise(_ sender: Any?) {
        guard writerDocument.place == .revise, let revise else { go(to: .revise); return }
        revise.show(revise.lens.next)
    }
    @objc func showPublish(_ sender: Any?) { go(to: .publish) }

    func go(to place: WriterPlace) {
        guard window?.attachedSheet == nil else { return }
        session?.leaveNight()
        closeCopies(); closePreview(); closeWay()
        guard place != writerDocument.place || place == .publish && publish == nil else { window?.makeFirstResponder(place == .publish ? publish?.view : page.editor); return }
        writerDocument.place = place
        arrive(at: place)
    }

    private func arrive(at place: WriterPlace) {
        frame.places.show(place)
        reader.stop(); closePast()
        if place != .revise { said = nil; endRevise() }
        if place != .write { leaveOwnWords(); endOtherMacs() }
        chrome?.isHeld = place != .write
        if place == .publish { beginPublish() } else { closePublish(); window?.makeFirstResponder(page.editor) }
        if place == .revise { closeAside(); beginRevise() }
        if place == .write, otherMacs == nil { let new = OtherMacs(page: page, frame: frame); otherMacs = new; new.begin() }
        count()
    }

    private func endOtherMacs() { otherMacs?.end(); otherMacs = nil }
    func showOtherMac() { otherMacs?.look() }

    /// Where the texts are, in front of the page.
    @objc func showCopies(_ sender: Any?) {
        guard copies == nil, focus?.permits(.settingsChange) ?? true, window?.attachedSheet == nil else { return }
        session?.leaveNight(); session?.endFarewell()
        closeOpener(); closePreview(); page.dictation.stop(); reader.stop()
        if frame.isShown(.drawer) { closeDrawer() }
        showsSettings = false
        let new = CopiesController(copy: writerDocument.desk.secondCopy, window: self)
        copies = new
        frame.places.show(nil)
        frame.showOther(new.view)
        frame.beside.isHidden = true; frame.footer.isHidden = true; frame.lenses.isHidden = true
        chrome?.show()
        showMargin()
        window?.makeFirstResponder(new.view)
    }

    func closeCopies() {
        guard let copies else { return }
        self.copies = nil
        copies.stop()
        frame.beside.isHidden = false; frame.footer.isHidden = false; frame.showsLenses = revise != nil
        frame.places.show(writerDocument.place)
        if writerDocument.place == .publish, let publish { frame.showOther(publish.view); window?.makeFirstResponder(publish.view) } else { frame.showOther(nil); window?.makeFirstResponder(page.editor) }
        showMargin()
    }

    func secondCopyChanged() { if !showsSettings, asideList == nil { showMargin() } }

    @objc func useRecoverySheet(_ sender: Any?) { showCopies(sender); copies?.model.enter(.join) }

    private func beginPublish() {
        guard publish == nil, let nostr = writerDocument.nostr else { return }
        page.dictation.stop()
        let new = PublishController(document: writerDocument, center: nostr, window: self)
        publish = new
        frame.showOther(new.view)
        window?.makeFirstResponder(new.view)
        new.start()
        showMargin()
    }

    private func closePublish() {
        guard let publish else { return }
        publish.stop()
        self.publish = nil
        frame.showOther(nil)
        showMargin()
    }

    /// The pages lie over the place one is at, and leave it as it is.
    private func showPreview() {
        guard preview == nil, let window, window.attachedSheet == nil else { return }
        closeOpener(); closeWay(); closeCopies(); page.dictation.stop(); reader.stop()
        let shown = ExportPreviewController(document: writerDocument, window: window)
        preview = shown
        frame.places.show(nil)
        frame.showOther(shown.view)
        frame.beside.isHidden = true; frame.footer.isHidden = true; frame.lenses.isHidden = true
        chrome?.show()
        showMargin()
        window.makeFirstResponder(shown.view)
        shown.start()
    }

    private func closePreview() {
        guard let preview else { return }
        preview.stop()
        self.preview = nil
        frame.beside.isHidden = false; frame.footer.isHidden = false; frame.showsLenses = revise != nil
        frame.places.show(writerDocument.place)
        frame.showOther(publish?.view)
        showMargin()
        window?.makeFirstResponder(publish?.view ?? page.editor)
    }

    /// The pages as they come out of the printer.
    @objc func showPages(_ sender: Any?) { if preview == nil { showPreview() } else { closePreview() } }
    @objc func exportPDF(_ sender: Any?) { showPreview(); preview?.export(.pdf) }
    @objc func exportWord(_ sender: Any?) { showPreview(); preview?.export(.word) }
    @objc func printPages(_ sender: Any?) { showPreview(); preview?.printPages() }

    // MARK: - Said to everybody

    /// What is chosen in the text, for the card with one sentence.
    var chosenWords: String? {
        let range = page.editor.selectedRange()
        guard writerDocument.place != .publish, range.length > 0, NSMaxRange(range) <= page.text.length else { return nil }
        return (page.editor.string as NSString).substring(with: range)
    }

    @objc func showOnItsWay(_ sender: Any?) {
        guard !isShowingWay, let nostr = writerDocument.nostr, window?.attachedSheet == nil else { return }
        closeOpener()
        isShowingWay = true
        let host = NSHostingView.laid(OnItsWay(center: nostr) { [weak self] in self?.closeWay() }.padding(60), label: "What is still on its way")
        let over = Backdrop(host, width: 520, top: 84, shadow: 60)
        over.onClick = { [weak self] in self?.closeWay() }
        frame.rest(true)
        frame.set(.sheet, over)
        window?.makeFirstResponder(host)
    }

    private func closeWay() {
        guard isShowingWay else { return }
        isShowingWay = false
        frame.set(.sheet, nil); frame.rest(false)
        window?.makeFirstResponder(inFront)
    }

    private var inFront: NSView { copies?.view ?? preview?.view ?? publish?.view ?? page.editor }
    private var ownArticle: ArticleNote.Published? {
        guard let author = writerDocument.nostr?.active.flatMap({ try? $0.publicKey.hex }) else { return nil }
        return writerDocument.note.article.flatMap(ArticleNote.init)?.article(of: author)
    }

    @objc func copyArticleLink(_ sender: Any?) {
        guard let article = ownArticle, let link = article.link else { return }
        Pasteboard.copy(NSEvent.modifierFlags.contains(.option) ? "nostr:" + link : PublishWords.link(link, identifier: article.identifier, pattern: ApplicationEnvironment.defaults.string(forKey: PublishWords.patternKey)))
    }
    @objc func takeArticleDown(_ sender: Any?) {
        guard ownArticle != nil else { return }
        go(to: .publish)
        publish?.takeItDown(sender)
    }

    // MARK: - In the margins

    /// Your texts, on the left.
    @objc func toggleDrawer(_ sender: Any?) {
        if frame.isShown(.drawer) { closeDrawer() } else if focus?.permits(.openDocument) ?? true { session?.leaveNight(); showDrawer() }
    }

    private func showDrawer() {
        let keeper = keeper
        keeper.begin()
        let drawer = LibraryDrawer(keeper: keeper, open: writerDocument.fileURL?.path, onOpen: { [weak self] text, isNew in self?.open(text, inNewWindow: isNew) },
                                   onNew: { [weak self] in self?.newDocument(nil) }, onClose: { [weak self] in self?.closeDrawer() })
        let host = DrawerHost(rootView: drawer)
        host.sizingOptions = []; host.safeAreaRegions = []
        host.actions = keeper.undo
        frame.set(.drawer, frame.isNarrow ? Raised(host) : host)
        window?.makeFirstResponder(host)
    }

    private func closeDrawer() { frame.set(.drawer, nil); window?.makeFirstResponder(page.editor) }

    /// How the page looks, on the right.
    @objc func togglePageSettings(_ sender: Any?) {
        session?.leaveNight()
        showsSettings.toggle()
        chrome?.show()
        showMargin()
    }

    func showMargin() {
        let isRaised = frame.isNarrow
        if showsSettings {
            frame.set(.margin, NSHostingView.laid(InMargin(isRaised: isRaised) { PageSettings { [weak self] in
                self?.showsSettings = false; self?.showMargin()
                (NSApp.delegate as? AppDelegate)?.showSettings(nil as Any?)
            } }))
            return
        }
        if let asideList { shownNotes = []; asideList.isRaised = isRaised; frame.set(.margin, asideList); frame.view.needsLayout = true; return }
        let notes = copies != nil || preview != nil || publish != nil ? [] : frame.isBare && writerDocument.place != .revise ? [ownWordsNote].compactMap { $0 } : notes
        guard notes.map(\.id) != shownNotes || frame.isShown(.margin) == notes.isEmpty || wasRaised != isRaised else { return }
        (shownNotes, wasRaised) = (notes.map(\.id), isRaised)
        frame.set(.margin, notes.isEmpty ? nil : NSHostingView.laid(InMargin(isRaised: isRaised) { MarginNotes(notes: notes) }, label: "Notes"))
    }
    private var said: String?
    private var shownNotes: [String] = []
    private var wasRaised = false

    /// What the app has to say about this text.
    private var notes: [MarginNote] {
        var notes: [MarginNote] = []
        let document = writerDocument
        if let ownWordsNote { notes.append(ownWordsNote) }
        if document.nostrStatus.hasConflict {
            notes.append(.init(id: "draft", title: "A newer draft", text: "The draft on your relays was changed after this one.", buttons: [.init(title: "Look at it", isStrong: true) { document.reviewNewerDraft(nil) }]))
        }
        if let relay = document.nostrStatus.loginRelay {
            let name = document.nostr?.active?.label ?? ""
            notes.append(.init(id: "login \(relay)", title: "A relay asks who you are", text: "It will see your public key, and keeps your draft after that.",
                               buttons: [.init(title: name.isEmpty ? "Log In" : "Log In as \(name)", isStrong: true) { document.allowDraftLogin(nil) }]))
        }
        return notes + copiesNotes
    }

    // MARK: - Open anything

    @objc func openAnything(_ sender: Any?) {
        guard opener == nil else { closeOpener(); return }
        guard focus?.permits(.openDocument) ?? true, window?.attachedSheet == nil else { return }
        session?.leaveNight()
        keeper.begin()
        let model = OpenModel(window: self, keeper: keeper)
        opener = model
        let host = NSHostingView.laid(OpenSheet(model: model, face: preferences.face, onClose: { [weak self] in self?.closeOpener() },
                                                       onResize: { [weak self] in self?.frame.sheet?.needsLayout = true }).padding(60).frame(minHeight: 0, maxHeight: .infinity, alignment: .top), label: "Open anything")
        let over = Backdrop(host, width: 680, top: 60, shadow: 60)
        over.onClick = { [weak self] in self?.closeOpener() }
        frame.rest(true)
        frame.set(.sheet, over)
        Task { [weak self, weak model] in await self?.keeper.settle(); model?.again() }
    }

    func closeOpener() {
        guard opener != nil else { return }
        opener = nil
        frame.set(.sheet, nil); frame.rest(false)
        window?.makeFirstResponder(inFront)
    }

    /// Does what a line in ⌘O means.
    func act(on asked: Asked, _ flags: NSEvent.ModifierFlags) {
        switch asked {
        case .sentence(let number): go(to: writerDocument.place == .publish ? .write : writerDocument.place); page.go(toSentence: number)
        case .size(let size): preferences.size = min(WritePreferences.sizes.upperBound, max(WritePreferences.sizes.lowerBound, Double(size)))
        case .paper(let name): if let paper = PaperChoice(rawValue: name) { preferences.paper = paper }
        case .words(let count): setUp(isDecided: true) { $0.isLocked = true; $0.isWordGoal = true; $0.words = count }
        case .session(let minutes, let isLocked): setUp(isDecided: true) { $0.isLocked = isLocked && !flags.contains(.option); $0.isWordGoal = false; $0.minutes = minutes }
        }
    }

    // MARK: - Keys that show themselves

    private func showKeys() {
        guard opener == nil, !frame.isBare, session?.night == nil, window?.attachedSheet == nil, preview == nil, publish == nil, copies == nil else { return }
        let selection = page.editor.selectedRange(), words = page.editor.textStorage?.mutableString
        let isInList = words.map { words in
            guard selection.location <= words.length else { return false }
            return words.substring(with: words.lineRange(for: NSRange(location: selection.location, length: 0))).range(of: "^\\s*([-*+]|[0-9]+[.)]) ", options: .regularExpression) != nil
        } ?? false
        let keys = KeysCard.places + (selection.length > 0 ? KeysCard.words : isInList ? KeysCard.list : KeysCard.sentence)
        frame.set(.keys, NSHostingView.laid(KeysCard(keys: Array(keys.prefix(10)))))
    }

    // MARK: - The name and place of the text

    @objc func renameText(_ sender: Any?) {
        let document = writerDocument
        Task {
            // A text has a name once it has a file.
            guard await document.saveNow(evenEmpty: true), let url = document.fileURL, document === writerDocument else { return }
            chrome?.show()
            frame.name.show(shownTitle, url); frame.name.isHidden = false
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = NSHostingController(rootView: NameField(name: url.deletingPathExtension().lastPathComponent) { [weak self, weak popover] name in
                popover?.close()
                guard let self else { return }
                if let name { keeper.rename(LibraryText(path: url.path), to: name) }
                window?.makeFirstResponder(page.editor)
            })
            popover.show(relativeTo: frame.name.bounds, of: frame.name, preferredEdge: .maxY)
        }
    }

    @objc func moveText(_ sender: Any?) {
        let document = writerDocument
        Task {
            guard let window, await document.saveNow(evenEmpty: true), let url = document.fileURL else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.directoryURL = url.deletingLastPathComponent(); panel.prompt = "Move"
            panel.message = "Where should “\(url.deletingPathExtension().lastPathComponent)” lie?"
            guard await panel.beginSheetModal(for: window) == .OK, let folder = panel.url, folder.standardizedFileURL != url.deletingLastPathComponent().standardizedFileURL else { return }
            keeper.move(LibraryText(path: url.path), to: folder)
        }
    }

    // MARK: - Focus sessions

    @objc func setUpFocusSession(_ sender: Any?) {
        // Pressed again, it is "Not now".
        if session?.night != nil { session?.leaveNight() } else { setUp { _ in } }
    }

    /// Asked for from outside, with everything decided.
    func beginSession(_ wish: (inout FocusPlan) -> Void) { setUp(isDecided: true, wish) }

    private func setUp(isDecided: Bool = false, _ wish: (inout FocusPlan) -> Void) {
        guard let focus, !focus.isRunning, let window, window.attachedSheet == nil else { return }
        closeOpener(); closePreview(); closeWay(); closeCopies()
        if writerDocument.place != .write { go(to: .write) }
        reader.stop(); page.dictation.stop(); closeAside(); closePast(); frame.set(.keys, nil)
        if showsSettings { showsSettings = false; showMargin() }
        var plan = focus.plan
        wish(&plan)
        session?.ask(for: plan, title: shownTitle, isDecided: isDecided)
    }

    func hideChrome() { chrome?.hide() }
    func showChrome() { chrome?.show() }

    /// Clears the desk: only the text, and the line above it.
    func prepareForFocus() {
        guard beforeFocus == nil else { return }
        closeOpener()
        closePreview(); closeWay()
        if writerDocument.place == .publish { go(to: .write) }
        page.dictation.stop()
        closeCopies()
        beforeFocus = frame.isShown(.drawer)
        showsSettings = false
        frame.set(.drawer, nil); frame.set(.keys, nil); closeAside(); closePast()
        frame.isBare = true
        showMargin()
        session?.began()
        if session?.night == nil { window?.makeFirstResponder(page.editor) }
        chrome?.hide()
    }

    /// Everything is as before. `state` is that of a session its author ended, which has a last word.
    func leaveFocus(_ state: WriterFoundation.FocusState? = nil) {
        applyFocusRules()
        guard let hadDrawer = beforeFocus else { return }
        beforeFocus = nil
        frame.isBare = false
        placeLights()
        if let state { session?.ended(state) } else { session?.clear() }
        showMargin()
        if hadDrawer { showDrawer() }
        page.refreshStatus()
        if let night = session?.night, !night.isOpening { window?.makeFirstResponder(night) } else if !hadDrawer { window?.makeFirstResponder(page.editor) }
    }

    func applyFocusRules() {
        guard let focus else { return }
        page.gateway.inputPolicy = WriteInputPolicy(allowsExternalInsertion: focus.allows(.externalInsertion))
        page.editor.allowsServices = focus.allows(.externalInsertion)
        page.editor.allowsClipboard = focus.allows(.copy)
        guard let window else { return }
        let ways: NSWindow.StyleMask = [.closable, .miniaturizable]
        let mask = focus.isLocked ? window.styleMask.subtracting(ways) : window.styleMask.union(ways)
        guard mask != window.styleMask else { return }
        let keys = window.firstResponder
        window.styleMask = mask; placeLights()
        if window.firstResponder !== keys { window.makeFirstResponder(keys) }
    }

    // MARK: - Commands

    /// What is done to the words is the page's work, wherever the keys are.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        let toPage: [Selector] = [#selector(PageController.setSelectionAside(_:)), #selector(PageController.useHands(_:)), #selector(PageController.leaveLine(_:)), #selector(PageController.toggleDictation(_:))]
        return toPage.contains(action) ? page : super.supplementalTarget(forAction: action, sender: sender)
    }

    @objc func nextLight(_ sender: Any?) { preferences.light = preferences.light.next }
    @objc func chooseLight(_ sender: Any?) {
        guard let mode = ((sender as? NSMenuItem)?.representedObject as? String).flatMap(PageLight.Mode.init) else { return }
        preferences.light = mode
    }
    @objc func toggleWritingLine(_ sender: Any?) { preferences.keepsWritingLine.toggle() }
    @objc func toggleFreshInk(_ sender: Any?) { preferences.hasFreshInk.toggle() }
    @objc func makeLarger(_ sender: Any?) { preferences.zoom(by: 1) }
    @objc func makeSmaller(_ sender: Any?) { preferences.zoom(by: -1) }
    @objc func makeAsSet(_ sender: Any?) { preferences.endZoom() }
    @objc func choosePaper(_ sender: Any?) {
        guard let name = (sender as? NSMenuItem)?.representedObject as? String, let paper = PaperChoice(rawValue: name) else { return }
        preferences.paper = paper
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if focus?.rests(item.action) == true { return false }
        switch item.action {
        case #selector(chooseLight(_:)): item.state = item.representedObject as? String == preferences.light.rawValue ? .on : .off
        case #selector(toggleWritingLine(_:)): item.state = preferences.keepsWritingLine ? .on : .off
        case #selector(toggleFreshInk(_:)): item.state = preferences.hasFreshInk ? .on : .off
        case #selector(choosePaper(_:)): item.state = item.representedObject as? String == preferences.paper.rawValue ? .on : .off
        case #selector(showWrite(_:)): item.state = writerDocument.place == .write ? .on : .off
        case #selector(showRevise(_:)): item.state = writerDocument.place == .revise ? .on : .off
        case #selector(showPublish(_:)): item.state = writerDocument.place == .publish ? .on : .off
        case #selector(toggleDrawer(_:)): item.state = frame.isShown(.drawer) ? .on : .off
        case #selector(makeLarger(_:)): return preferences.shownSize < WritePreferences.sizes.upperBound
        case #selector(makeSmaller(_:)): return preferences.shownSize > WritePreferences.sizes.lowerBound
        case #selector(markSource(_:)), #selector(sayInOwnWords(_:)): return preview == nil && publish == nil && revise?.compare == nil
        case #selector(toggleAside(_:)): item.state = asideList == nil ? .off : .on; return preview == nil && publish == nil
        case #selector(listen(_:)): item.title = reader.isReading ? "Stop Listening" : "Listen"; return preview == nil && publish == nil && revise?.compare == nil
        case #selector(copyArticleLink(_:)), #selector(takeArticleDown(_:)): return ownArticle != nil
        case #selector(showLaterWording(_:)): return pastCard != nil
        case #selector(showEarlierWording(_:)): return preview == nil && publish == nil && revise?.compare == nil
        default: break
        }
        return true
    }
}

/// The drawer on a paper of its own, where the margin is too narrow for it.
private final class Raised: NSView {
    private let content: NSView
    init(_ content: NSView) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        shadow = NSShadow()
        shadow?.shadowColor = WriterColor.shade.withAlphaComponent(0.16); shadow?.shadowBlurRadius = 32; shadow?.shadowOffset = NSSize(width: 0, height: -10)
        addSubview(content)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = WriterColor.raise.cgColor }
    override func layout() { super.layout(); content.frame = bounds.insetBy(dx: 12, dy: 18) }
}

/// A name, ready to be typed over. Return takes it, Escape leaves the old one.
private struct NameField: View {
    @State var name: String
    var onDone: (String?) -> Void
    @SwiftUI.FocusState private var hasKeys: Bool

    var body: some View {
        TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 14 * Around.scale)).focused($hasKeys)
            .onSubmit { onDone(name) }.onExitCommand { onDone(nil) }
            .leavesWordsToTheAuthor()
            .padding(.horizontal, 14).padding(.vertical, 10).frame(width: 320)
            .onAppear { hasKeys = true }.accessibilityIdentifier("name-field")
    }
}
