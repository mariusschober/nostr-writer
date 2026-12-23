import AppKit
import Combine
import SwiftUI
import WriterFoundation

@MainActor
final class WriterWindowController: NSWindowController, NSToolbarDelegate, NSTextViewDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    let writerDocument: WriterDocument
    let editor = MarkdownTextView(usingTextLayoutManager: true)
    let gateway: EditorMutationGateway
    private let stage: WriterStage
    private let page: WritingPage
    private let styler = MarkdownStyler()
    /// Words, headings and places of the text on the page.
    let text = PageStorage()
    private var chrome: QuietChrome?
    private let inspectorModel = EditorInspectorModel()
    private let wordCount = NSTextField(labelWithString: "0 words")
    private let reviewDraft = NSButton(title: "Newer Draft on Relays…", target: nil, action: nil)
    private let draftLogin = NSButton(title: "Log In…", target: nil, action: nil)
    private(set) var preview: ExportPreviewController?
    private var nostrPresenter: NostrPresenter?
    private let headings = NSPopUpButton(frame: .zero, pullsDown: true)
    private let preferences = WritePreferences.shared
    private var isChromeHidden = false
    private var beforeFocus: (chromeHidden: Bool, sidebar: Bool, inspector: Bool)?
    private var sidebarBeforeHiding = false
    private var focusNotice: AnyCancellable?
    private var focus: FocusCenter? { writerDocument.focus }
    private weak var publishItem: NSToolbarItem?
    private let dictationGate: DictationGate
    private lazy var dictation = DictationController(editor: editor, gateway: gateway, gate: dictationGate)
    private(set) lazy var look = PageLook(editor: editor)
    private(set) lazy var hands = Hands(editor: editor, gateway: gateway, page: text)
    private(set) lazy var nextLine = NextLineView(editor: editor, page: text)
    private var resizing: Task<Void, Never>?

    init(writerDocument: WriterDocument, dictationGate: DictationGate = .live) {
        self.writerDocument = writerDocument
        self.dictationGate = dictationGate
        self.gateway = EditorMutationGateway(document: writerDocument)
        let library = (NSApp.delegate as? AppDelegate)?.libraryModel ?? WriterLibraryModel(desk: writerDocument.desk)
        let nostr = writerDocument.nostr
        func pane<Content: View>(_ content: Content, _ label: String) -> NSViewController {
            let pane = NSHostingController(rootView: content)
            pane.sizingOptions = []; pane.view.setAccessibilityLabel(label)
            return pane
        }
        let inspectorModel = self.inspectorModel
        // Built when they are first shown. Most windows never show them.
        let sidebar = LatePane { pane(WriterLibrarySidebar(model: library, nostr: nostr ?? NostrCenter()), "Document sidebar") }
        let inspector = LatePane { pane(EditorInspectorView(model: inspectorModel), "Passage inspector") }
        page = WritingPage(editor: editor)
        stage = WriterStage(page: page, sidebar: sidebar, inspector: inspector)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Untitled"
        window.tabbingMode = .preferred
        // The app remembers its windows itself, whatever the system is set to.
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        setupContent(window)
        configureInspector()
        for name in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(nativeUndoCompleted(_:)), name: name, object: writerDocument.undoManager)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged(_:)),
                                               name: WritePreferences.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(recordingStateChanged(_:)),
                                               name: WriterDocument.recordingStateDidChange, object: writerDocument)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemWillSleep(_:)),
                                                          name: NSWorkspace.willSleepNotification, object: nil)
        window.initialFirstResponder = editor
        let toolbar = NSToolbar(identifier: "WriterToolbar")
        toolbar.delegate = self; toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true; toolbar.autosavesConfiguration = true
        window.toolbar = toolbar; window.toolbarStyle = .unified
        // AppKit ignores minSize with Auto Layout. The content reaches under the
        // toolbar, so its own size is the size of the window.
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                content.widthAnchor.constraint(greaterThanOrEqualToConstant: 760),
                content.heightAnchor.constraint(greaterThanOrEqualToConstant: 520)
            ])
        }
        let room = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? NSSize(width: 1120, height: 760)
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: min(1120, room.width), height: min(760, room.height))), display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        // Only now is the size final, so only now is there a middle.
        window.center()
        applyPreferences()
        writerDocument.startRecordingIfConsented()
        // `@Published` announces the coming value, so read it a moment later.
        focusNotice = focus?.$notice.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.refreshStatus() }
    }
    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }

    func windowDidBecomeKey(_ notification: Notification) { look.showCaret(); nextLine.comeBack(); writerDocument.lookForNewerDraft() }

    func windowDidResignKey(_ notification: Notification) { look.showCaret(); chrome?.show(); writerDocument.stepBack() }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeFirstResponder(editor)
    }

    private func setupContent(_ window: NSWindow) {
        window.contentViewController = stage
        window.backgroundColor = WriterColor.paper
        // Toolbar and page are one sheet of paper.
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        chrome = QuietChrome(window: window, strip: page.strip, circles: stage.circles)
        stage.onMouseMove = { [weak self] in self?.chrome?.mouseMoved(to: $0) }
        editor.isRichText = false; editor.importsGraphics = false
        editor.allowsUndo = true; editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]; editor.minSize = NSSize(width: 0, height: 0)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textColor = WriterColor.ink
        editor.leaveWordsToTheAuthor()
        // Spaces around words that go are the hands' work.
        editor.smartInsertDeleteEnabled = false
        editor.hands = hands
        editor.isInsideCode = { [weak editor] place in editor?.textStorage.map { MarkdownStyler.isInsideCode(place, in: $0) } ?? false }
        hands.onNotice = { [weak self] in self?.writerDocument.notice = PageNotice(text: $0) }
        hands.onPictures = { [weak self] pictures, place in
            guard let self else { return }
            guard gateway.inputPolicy.allowsExternalInsertion else { focus?.explain(.externalInsertion); return }
            writerDocument.assets.insert(pictures, at: place)
        }
        nextLine.onChange = { [weak self] in self?.writerDocument.nextLine = $0 }
        text.onEdit = { [weak self] in self?.nextLine.edited($0) }
        editor.usesFindBar = true
        page.scroll.findBarPosition = .belowContent
        editor.setAccessibilityLabel("Markdown editor")
        editor.setAccessibilityIdentifier("markdown-editor")
        // Bytes were validated on import. The decoding initializer preserves an
        // initial U+FEFF rather than treating the UTF-8 BOM as a removable marker.
        editor.string = String(decoding: writerDocument.sourceBytes, as: UTF8.self)
        // A text nobody knows yet begins where one begins to read.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        gateway.attach(editor, page: text)
        nextLine.use(writerDocument.nextLine)
        if let storage = editor.textStorage { text.listen(to: storage, gateway: gateway, styler: styler, look: look) }
        styler.editor = editor
        editor.delegate = self
        editor.onGutterChange = { [weak self] in self?.gutterChanged() }
        editor.onLayout = { [weak self] in self?.look.showCaret(); self?.page.placePlaceholder(); self?.nextLine.place() }
        editor.onAppearanceChange = { [weak self] in self?.applyPreferences() }
        page.onScrollByHand = { [weak self] in self?.look.scrolledByHand() }
        page.lay(look.glow)
        NotificationCenter.default.addObserver(self, selector: #selector(pageMoved(_:)), name: NSView.boundsDidChangeNotification, object: page.scroll.contentView)
        editor.onEscape = { [weak self] in self?.exitFocusIfNeeded() ?? false }
        editor.onRefusedCopy = { [weak self] in self?.focus?.explain(.copy) }
        gateway.onRefusal = { [weak self] in self?.focus?.explain(.externalInsertion) }
        page.noticeAction.target = self; page.noticeAction.action = #selector(actOnNotice(_:))
        reviewDraft.target = writerDocument; reviewDraft.action = #selector(WriterDocument.reviewNewerDraft(_:))
        reviewDraft.bezelStyle = .inline; reviewDraft.isHidden = true
        draftLogin.target = writerDocument; draftLogin.action = #selector(WriterDocument.allowDraftLogin(_:))
        draftLogin.toolTip = "The relay will see your public key."
        draftLogin.bezelStyle = .inline; draftLogin.isHidden = true
        headings.isBordered = false; headings.controlSize = .small
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.image = NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: "Headings")
        headings.menu?.addItem(header)
        headings.toolTip = "Headings"; headings.setAccessibilityLabel("Headings")
        headings.menu?.delegate = self
        wordCount.textColor = WriterColor.quiet
        wordCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let space = NSView(); space.setContentHuggingPriority(.init(1), for: .horizontal)
        page.strip.setViews([wordCount, space, reviewDraft, draftLogin, headings], in: .leading)
        showWords()
        refreshStatus()
    }

    private func configureInspector() {
        inspectorModel.onDeleteHistory = { [weak self] in
            self?.confirmDeleteLocalHistory()
        }
        inspectorModel.onTogglePause = { [weak self] in
            guard let self else { return }
            if case .paused = self.writerDocument.recordingState { self.writerDocument.resumeRecording() }
            else { self.writerDocument.stopRecording(pausing: true) }
            self.refreshStatus()
        }
        inspectorModel.onExportRecord = { [weak self] in self?.writerDocument.exportWritingRecord(nil) }
        inspectorModel.onRemoveAnnotation = { [weak self] id in
            self?.writerDocument.removeAnnotation(id); self?.refreshStatus()
        }
        inspectorModel.onToggleDictation = { [weak self] in self?.toggleDictation(nil) }
        inspectorModel.onMarkSource = { [weak self] kind, description, url in
            self?.markExternalSource(kind: kind, description: description, url: url)
        }
    }

    /// Destruction stays honest: the owner sees exactly what is and is not
    /// removed before any history is deleted. Deletion is never one-click.
    private func confirmDeleteLocalHistory() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete this document's detailed writing history?"
        alert.informativeText = """
        This permanently removes the recorded detailed history for this document, \
        including deleted text and timing.

        Your document and its earlier versions are not deleted. Deleting history \
        cannot recall a writing record you already exported or erase backups.
        """
        alert.addButton(withTitle: "Delete History")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            Task { await self.writerDocument.deleteLocalHistory(); self.refreshStatus() }
        }
    }

    // MARK: - Gateways and delegates

    @objc private func nativeUndoCompleted(_ notification: Notification) {
        // Direct UndoManager invocations can update NSTextView without its
        // textDidChange callback. Admit the resulting exact bytes once; the
        // usual callback is harmless because identical bytes do not mutate.
        let origin: EditOrigin = notification.name == .NSUndoManagerDidRedoChange ? .redo(UUID()) : .undo(UUID())
        gateway.commitWhatChanged(as: origin)
        if let storage = editor.textStorage { styler.dressChanges(in: storage) }
        look.textChanged(byHand: false)
        pageChanged()
    }

    @objc private func pageMoved(_ notification: Notification) { look.pageMoved() }

    func undoManager(for view: NSTextView) -> UndoManager? { writerDocument.undoManager }

    func textDidChange(_ notification: Notification) {
        if let storage = editor.textStorage { styler.dressChanges(in: storage) }
        gateway.didChange()
        if !isTakingIn { look.textChanged(byHand: true); chrome?.typing() }
        nextLine.textChanged()
        pageChanged()
    }

    /// Everything a key may set off beyond the text itself.
    private func pageChanged() {
        page.placeholder.isHidden = text.length > 0
        showWords()
        preview?.model.sourceChanged(to: writerDocument.sessionSnapshot)
    }

    /// The number of words, of the selection too while there is one.
    private func showWords() {
        let selection = editor.selectedRange(), all = text.words
        let words = "\(all.formatted()) \(all == 1 ? "word" : "words")"
        let shown = selection.length > 0 && NSMaxRange(selection) <= text.length ? "\(text.words(in: selection).formatted()) of \(words)" : words
        if wordCount.stringValue != shown { wordCount.stringValue = shown }
    }

    // MARK: - Presentation

    private func applyPreferences() {
        let paper = preferences.paper.paper(for: editor.effectiveAppearance), size = CGFloat(preferences.shownSize)
        editor.column = (CGFloat(preferences.measure) * size * 0.5).rounded()
        if styler.use(preferences.face, size: size, isNight: paper.isDark, gutter: editor.gutter) { dress() }
        nextLine.dress(face: preferences.face, colour: paper.quiet.colour)
        look.use(paper, light: preferences.light, ink: preferences.hasFreshInk, keepsLine: preferences.keepsWritingLine, size: size)
        page.placeholder.textColor = paper.quiet.colour
        window?.backgroundColor = paper.paper.colour
        page.view.needsDisplay = true
        if editor.isContinuousSpellCheckingEnabled != preferences.checksSpelling { editor.isContinuousSpellCheckingEnabled = preferences.checksSpelling }
        if editor.isGrammarCheckingEnabled != preferences.checksGrammar { editor.isGrammarCheckingEnabled = preferences.checksGrammar }
    }

    /// The whole text in the chosen face, around what is being read.
    private func dress() {
        let caret = editor.selectedRange().location, anchor = editor.isInSight(caret) ? caret : editor.firstVisible, height = window?.isVisible == true ? editor.height(of: anchor) : nil
        if editor.string.isEmpty { editor.font = styler.font }
        editor.defaultParagraphStyle = styler.paragraphStyle
        editor.typingAttributes = styler.typing
        if let storage = editor.textStorage { styler.restyle(storage) }
        page.showPlaceholder(in: styler.font)
        if let height { editor.put(anchor, at: height) }
    }

    /// A narrow window has a narrow gutter. While the edge is dragged, the text waits.
    private func gutterChanged() {
        resizing?.cancel()
        resizing = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil else { return }
            self?.applyPreferences()
        }
    }

    @discardableResult
    private func exitFocusIfNeeded() -> Bool {
        if let focus, focus.isRunning(in: writerDocument) {
            if focus.state.phase == .exiting { focus.cancelEnd() }
            else if focus.isLocked { focus.explain(.close) }
            else { focus.requestEnd() }
            return true
        }
        return false
    }

    private func setChromeHidden(_ hidden: Bool) {
        guard hidden != isChromeHidden else { return }
        isChromeHidden = hidden
        window?.toolbar?.isVisible = !hidden
        if hidden { sidebarBeforeHiding = stage.showsSidebar; stage.showsSidebar = false }
        else { stage.showsSidebar = sidebarBeforeHiding }
    }

    /// A sentence only when something needs the author. Called when a state
    /// changes: saved, failed, conflict, session. Never for a key.
    func refreshStatus() {
        reviewDraft.isHidden = !writerDocument.nostrStatus.hasConflict
        draftLogin.isHidden = writerDocument.nostrStatus.loginRelay == nil
        let name = writerDocument.nostr?.active?.label ?? ""
        draftLogin.title = name.isEmpty ? "Log In" : "Log In as \(name)"
        publishItem?.title = writerDocument.nostrStatus.article == nil ? "Publish" : "Publish Revision"
        let notice = writerDocument.notice, isRunning = focus?.isRunning == true
        // During a session only a problem may speak.
        if let notice, notice.isProblem || !isRunning { page.show(notice.text, action: notice.action) }
        else { page.show(isRunning ? "" : focus?.notice ?? "", action: nil) }
        // What needs the author is never hidden.
        if notice?.isProblem == true { chrome?.show() }
        page.placeholder.isHidden = text.length > 0
        refreshInspector()
        preview?.model.sourceChanged(to: writerDocument.sessionSnapshot)
    }

    @objc private func actOnNotice(_ sender: Any?) {
        guard let act = writerDocument.notice?.perform else { return }
        act()
        window?.makeFirstResponder(editor)
    }

    // MARK: - Coming back

    var placeOnPage: (WriterMemory.Selection, Int) { (.init(editor.selectedRange()), editor.firstVisible) }

    /// Puts the caret and the page where they were.
    func goBack(to note: WriterMemory.Note) {
        defer { nextLine.use(note.nextLine) }
        guard let selection = note.selection else { return }
        let length = editor.textStorage?.length ?? 0, start = min(max(0, selection.location), length)
        editor.setSelectedRange(NSRange(location: start, length: min(max(0, selection.length), length - start)))
        let first = min(max(0, note.firstVisible ?? start), length)
        // The page has its size only once it is on the screen.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window?.contentView?.layoutSubtreeIfNeeded()
            if first > 0 { editor.put(first, at: 0) }
            if !editor.isInSight(start) { editor.scrollRangeToVisible(NSRange(location: start, length: 0)) }
        }
    }

    // MARK: - Words from elsewhere

    private var clearingMarks: Task<Void, Never>?
    private var isTakingIn = false

    func takeIn(_ text: String, named name: String) -> [NSRange] {
        isTakingIn = true
        let places = PageChange.apply(text, to: editor, gateway: gateway, undo: writerDocument.undoManager, named: name) { places in
            guard let storage = editor.textStorage else { return }
            styler.dressChanges(in: storage)
            for place in places where place.length > 0 && NSMaxRange(place) <= storage.length {
                storage.addAttribute(.backgroundColor, value: WriterColor.mark, range: place)
            }
        }
        isTakingIn = false
        look.textChanged(byHand: false)
        clearingMarks?.cancel()
        clearingMarks = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(600))) != nil, let storage = self?.editor.textStorage else { return }
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
            self?.clearingMarks = nil
        }
        return places
    }

    /// A sentence that has been visited is no news any more.
    private func clearMark() {
        guard clearingMarks != nil, !isTakingIn, let storage = editor.textStorage else { return }
        let caret = editor.selectedRange().location
        guard caret < storage.length else { return }
        var range = NSRange()
        guard storage.attribute(.backgroundColor, at: caret, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) != nil else { return }
        storage.removeAttribute(.backgroundColor, range: range)
    }

    private func refreshInspector() {
        guard stage.showsInspector else { return }
        switch writerDocument.recordingState {
        case .off:
            inspectorModel.recording = "Recording off"
            inspectorModel.recordingDetail = "No detailed revisions or deleted text are stored."
        case .observing:
            inspectorModel.recording = "Recording on"
            inspectorModel.recordingDetail = "Detailed revisions are stored encrypted on this Mac until you delete them."
        case .paused:
            inspectorModel.recording = "Recording paused"
            inspectorModel.recordingDetail = "Earlier history is preserved; new detail is not recorded."
        case .pausedLimit:
            inspectorModel.recording = "Recording paused"
            inspectorModel.recordingDetail = "Detailed history reached its limit. Your writing is unaffected."
        case .gap(let reason):
            inspectorModel.recording = "Recording gap"
            inspectorModel.recordingDetail = "Detail is not continuous (\(reason)). Your writing is unchanged."
        }
        inspectorModel.notice = writerDocument.historyError ?? ""
        let state = writerDocument.recordingState
        inspectorModel.isPaused = state == .paused
        inspectorModel.canPause = state == .paused || state == .observing
        inspectorModel.dictation = dictationStatusText
        inspectorModel.annotations = writerDocument.annotations.map { annotation in
            let kind = annotation.kind.rawValue.capitalized
            let detail = "\(kind) · bytes \(annotation.range.lowerBound)–\(annotation.range.upperBound)"
            return EditorInspectorModel.AnnotationRow(id: annotation.id, title: annotation.description,
                                                      detail: detail, isStale: annotation.isStale)
        }
        updateInspectorSelection()
    }

    private func updateInspectorSelection() {
        guard stage.showsInspector, let text = editor.textStorage?.mutableString else { return }
        let selection = editor.selectedRange()
        let hasSelection = selection.length > 0 && NSMaxRange(selection) <= text.length
        inspectorModel.selectedText = hasSelection ? text.substring(with: selection) : ""
        inspectorModel.canAnnotate = hasSelection && writerDocument.sessionSnapshot != nil
    }

    private var dictationStatusText: String {
        switch dictation.state {
        case .idle: "Off"
        case .listening: "Listening — speak now"
        case .unavailable(let reason): reason
        case .denied(let reason): reason
        }
    }

    // MARK: - Focus sessions

    @objc func setUpFocusSession(_ sender: Any?) {
        guard let focus, !focus.isRunning, let window, window.attachedSheet == nil else { return }
        let words = WordCount.ranges(in: editor.string).count
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: FocusSetup(currentWords: words, plan: focus.plan, onStart: { [weak self] plan in
            guard let self else { return nil }
            if let problem = focus.begin(plan, in: self) { return problem }
            if let sheet = self.window?.attachedSheet { self.window?.endSheet(sheet) }
            self.window?.makeFirstResponder(self.editor)
            return nil
        }, onCancel: { [weak self] in
            if let sheet = self?.window?.attachedSheet { self?.window?.endSheet(sheet) }
        })))
        sheet.styleMask = [.titled]
        window.beginSheet(sheet)
    }

    /// Clears the desk: only the text, and one line above it.
    func prepareForFocus() {
        guard beforeFocus == nil, let focus else { return }
        closePreview()
        dictation.stop()
        beforeFocus = (isChromeHidden, stage.showsSidebar, stage.showsInspector)
        stage.showsInspector = false; stage.showsSidebar = false
        setChromeHidden(true)
        let bar = NSHostingView(rootView: FocusBar(center: focus, sound: focus.sound))
        bar.sizingOptions = []
        page.showBar(bar)
        chrome?.show()
        window?.makeFirstResponder(editor)
    }

    func leaveFocus() {
        applyFocusRules(WriterFoundation.FocusState())
        guard let before = beforeFocus else { return }
        beforeFocus = nil
        page.showBar(nil)
        setChromeHidden(before.chromeHidden)
        stage.showsInspector = before.inspector; stage.showsSidebar = before.sidebar
        refreshStatus()
        window?.makeFirstResponder(editor)
    }

    func applyFocusRules(_ state: WriterFoundation.FocusState) {
        gateway.inputPolicy = WriteInputPolicy(allowsExternalInsertion: state.allows(.externalInsertion))
        editor.allowsServices = state.allows(.externalInsertion)
        editor.allowsClipboard = state.allows(.copy)
        guard let window else { return }
        let ways: NSWindow.StyleMask = [.closable, .miniaturizable]
        let mask = state.isLocked ? window.styleMask.subtracting(ways) : window.styleMask.union(ways)
        if mask != window.styleMask { window.styleMask = mask; window.makeFirstResponder(editor) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let focus, focus.isRunning(in: writerDocument) else { return true }
        return focus.permits(.close)
    }

    // MARK: - Commands

    @objc func toggleSidebar(_ sender: Any?) {
        stage.showsSidebar.toggle()
        ApplicationEnvironment.defaults.set(stage.showsSidebar, forKey: "showsLibrary")
    }

    @objc func toggleInspector(_ sender: Any?) {
        stage.showsInspector.toggle()
        if stage.showsInspector { window?.makeFirstResponder(editor) }
        refreshStatus()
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

    @objc func toggleRecording(_ sender: Any?) {
        switch writerDocument.recordingState {
        case .off where writerDocument.consent.choice == .off: (NSApp.delegate as? AppDelegate)?.showSettings(tab: .privacy)
        case .off, .gap: writerDocument.startRecordingIfConsented()
        case .observing: writerDocument.stopRecording(pausing: true)
        case .paused, .pausedLimit: writerDocument.resumeRecording()
        }
        refreshStatus()
    }

    @objc func toggleDictation(_ sender: Any?) {
        guard focus?.permits(.dictation) ?? true else { return }
        dictation.onStateChange = { [weak self] _ in self?.refreshStatus() }
        dictation.toggle()
        refreshStatus()
    }

    @objc func showPassageInspector(_ sender: Any?) {
        stage.showsInspector = true
        inspectorModel.notice = "Select a passage, choose a category, describe the source, then mark it."
        refreshStatus()
    }

    private func markExternalSource(kind: AnnotationKind, description: String, url: String?) {
        let selection = editor.selectedRange()
        let text = editor.string as NSString
        guard selection.length > 0, NSMaxRange(selection) <= text.length,
              let snapshot = writerDocument.sessionSnapshot,
              let range = try? snapshot.byteRange(for: NativeRange(location: selection.location, length: selection.length)) else {
            inspectorModel.notice = "Select a passage first."
            return
        }
        writerDocument.addAnnotation(kind: kind, range: range, description: description, url: url)
        inspectorModel.annotationDescription = ""
        inspectorModel.annotationURL = ""
        inspectorModel.notice = "Marked the selected passage as \(kind.rawValue)."
        refreshStatus()
    }

    @objc func useHands(_ sender: Any?) {
        guard let command = ((sender as? NSMenuItem)?.representedObject as? String).flatMap(HandCommand.init) else { return }
        hands.perform(command)
    }

    @objc func leaveLine(_ sender: Any?) { window?.makeFirstResponder(editor); nextLine.ask() }

    // MARK: - Preview and export

    @objc func togglePreview(_ sender: Any?) {
        if preview == nil { showPreview() } else { closePreview() }
    }

    @discardableResult
    func showPreview() -> ExportPreviewController? {
        if let preview { return preview }
        guard let window, let root = window.contentView, window.attachedSheet == nil else { return nil }
        dictation.stop()
        let shown = ExportPreviewController(document: writerDocument, window: window) { [weak self] in self?.closePreview() }
        preview = shown
        window.toolbar?.isVisible = false
        root.subviews.forEach { $0.isHidden = true }
        shown.show(in: root)
        return shown
    }

    func closePreview() {
        guard let preview, let window else { return }
        preview.remove()
        self.preview = nil
        window.contentView?.subviews.forEach { $0.isHidden = false }
        window.toolbar?.isVisible = !isChromeHidden
        refreshStatus()
        window.makeFirstResponder(editor)
    }

    @objc func exportPDF(_ sender: Any?) { showPreview()?.export(.pdf) }
    @objc func exportWord(_ sender: Any?) { showPreview()?.export(.word) }
    @objc func printPages(_ sender: Any?) { showPreview()?.printPages() }

    /// Commands that act on the hidden editor rest while the pages are shown.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if focus?.rests(item.action) == true { return false }
        switch item.action {
        case #selector(chooseLight(_:)): item.state = item.representedObject as? String == preferences.light.rawValue ? .on : .off
        case #selector(toggleWritingLine(_:)): item.state = preferences.keepsWritingLine ? .on : .off
        case #selector(toggleFreshInk(_:)): item.state = preferences.hasFreshInk ? .on : .off
        case #selector(choosePaper(_:)): item.state = item.representedObject as? String == preferences.paper.rawValue ? .on : .off
        case #selector(makeLarger(_:)): return preferences.shownSize < WritePreferences.sizes.upperBound
        case #selector(makeSmaller(_:)): return preferences.shownSize > WritePreferences.sizes.lowerBound
        default: break
        }
        if item.action == #selector(togglePreview(_:)) { item.title = preview == nil ? "Preview Pages" : "Back to Writing"; return true }
        let needsEditor: [Selector] = [#selector(useHands(_:)), #selector(leaveLine(_:)), #selector(toggleDictation(_:)), #selector(toggleSidebar(_:)), #selector(toggleInspector(_:)),
                                       #selector(showPassageInspector(_:)), #selector(navigateToHeading(_:))]
        return preview == nil || !needsEditor.contains { $0 == item.action }
    }

    // MARK: - Publishing

    /// Publishes at once where the author allowed that, otherwise asks first.
    @objc func publishDocument(_ sender: Any?) {
        presenter?.publish(writerDocument)
    }

    @objc func reviewAndPublish(_ sender: Any?) { presenter?.review(writerDocument) }

    private var presenter: NostrPresenter? {
        guard let window, let nostr = writerDocument.nostr else { return nil }
        if nostrPresenter == nil { nostrPresenter = NostrPresenter(center: nostr, window: window) }
        return nostrPresenter
    }

    // MARK: - Toolbar

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.init("formatting"), .init("dictation"), .init("inspector"), .space]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.init("sidebar"), .flexibleSpace, .init("focus"), .init("preview"), .init("publish")]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        let details: (String, String)
        switch identifier.rawValue {
        case "sidebar": details = ("Toggle Sidebar", "sidebar.left"); item.target = self; item.action = #selector(toggleSidebar(_:))
        case "inspector": details = ("Toggle Inspector", "sidebar.right"); item.target = self; item.action = #selector(toggleInspector(_:))
        case "focus": details = ("Time to Write", "timer"); item.target = self; item.action = #selector(setUpFocusSession(_:))
        case "dictation":
            details = ("Dictate On This Mac", "mic")
            let button = NSButton(title: "Dictate", image: NSImage(systemSymbolName: "mic", accessibilityDescription: "Dictate")!, target: self, action: #selector(toggleDictation(_:)))
            button.bezelStyle = .rounded; button.imagePosition = .imageLeading
            button.setAccessibilityLabel("Dictate on this Mac")
            item.view = button
        case "formatting":
            details = ("Formatting", "textformat")
            let button = NSPopUpButton(frame: .zero, pullsDown: true)
            button.bezelStyle = .texturedRounded
            let header = NSMenuItem(title: "Formatting", action: nil, keyEquivalent: "")
            header.image = NSImage(systemSymbolName: "textformat", accessibilityDescription: "Formatting")
            button.menu?.addItem(header)
            for command in [HandCommand.bold, .italic, .link, .heading1, .heading2, .quotation, .bullets, .numbers] {
                let entry = NSMenuItem(title: command.title, action: #selector(useHands(_:)), keyEquivalent: "")
                entry.representedObject = command.rawValue; entry.target = self
                button.menu?.addItem(entry)
            }
            item.view = button
        case "preview": details = ("Preview and Export", "doc.richtext"); item.target = self; item.action = #selector(togglePreview(_:))
        case "publish":
            // One button for one act. The rarer ways are in the Publish menu.
            let publish = item
            publish.title = "Publish"; publish.label = "Publish"; publish.paletteLabel = "Publish"
            publish.toolTip = "Publish to Nostr"; publish.isBordered = true
            publish.target = self; publish.action = #selector(publishDocument(_:))
            if #available(macOS 26.0, *) { publish.style = .prominent }
            publishItem = publish
            return publish
        default: return nil
        }
        item.label = details.0; item.paletteLabel = details.0; item.toolTip = details.0
        item.image = NSImage(systemSymbolName: details.1, accessibilityDescription: details.0)
        return item
    }

    // MARK: - Outline

    /// The headings are read when somebody opens the menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        while menu.items.count > 1 { menu.removeItem(at: menu.items.count - 1) }
        let items = text.outline
        if items.isEmpty {
            let empty = NSMenuItem(title: "No headings", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for item in items {
            let title = String(repeating: "  ", count: max(0, item.level - 1)) + item.title
            let entry = NSMenuItem(title: title.isEmpty ? "Heading" : title, action: #selector(navigateToHeading(_:)), keyEquivalent: "")
            entry.representedObject = item.byteRange.lowerBound
            entry.target = self
            menu.addItem(entry)
        }
    }

    @objc private func navigateToHeading(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let byte = item.representedObject as? Int, let place = text.position(atByte: byte) else { return }
        editor.setSelectedRange(NSRange(location: place, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        window?.makeFirstResponder(editor)
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard writerDocument.session?.snapshot.revision.next != nil else { return false }
        guard let replacementString else { return true }
        let text = (textView.textStorage?.mutableString ?? NSMutableString(string: textView.string)) as NSString
        guard text.canReplace(affectedCharRange) else { return false }
        // Nothing is counted before the text comes near what a file may hold.
        if self.text.facts.utf8 + replacementString.utf8.count > 8 * 1024 * 1024 {
            guard self.text.facts.utf8 - text.substring(with: affectedCharRange).utf8.count + replacementString.utf8.count <= 8 * 1024 * 1024 else { return false }
        }
        return gateway.shouldChange(in: affectedCharRange, replacement: replacementString)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        // A key moves the caret before its letters are dressed; the page follows after that.
        if !isTakingIn, !styler.isWaiting { look.caretMoved(whileTyping: editor.isTyping) }
        clearMark()
        writerDocument.caretMoved()
        showWords()
        updateInspectorSelection()
    }

    func windowWillClose(_ notification: Notification) {
        // A closing document invalidates any in-flight dictation callbacks so a
        // late transcript can never land in another document.
        dictation.stop()
        resizing?.cancel(); clearingMarks?.cancel(); look.stop()
        preview?.remove(); preview = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.willSleepNotification,
                                                            object: nil)
    }

    /// Cancel the session even when a permission request is still pending.
    @objc private func systemWillSleep(_ notification: Notification) {
        dictation.stop()
    }

    @objc private func preferencesChanged(_ notification: Notification) { applyPreferences() }

    @objc private func recordingStateChanged(_ notification: Notification) { refreshStatus() }
}

private extension NSString {
    /// Whether a range lies inside the text and cuts no character in half.
    func canReplace(_ range: NSRange) -> Bool {
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0, NSMaxRange(range) <= length else { return false }
        return [range.location, NSMaxRange(range)].allSatisfy { edge in
            edge == 0 || edge == length || !(UTF16.isTrailSurrogate(character(at: edge)) && UTF16.isLeadSurrogate(character(at: edge - 1)))
        }
    }
}
