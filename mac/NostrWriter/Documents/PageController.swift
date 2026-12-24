import AppKit
import Combine
import WriterFoundation

/// One text on its page: what the hands do to it, how it looks, and what is said
/// about it. It belongs to its document and lives as long, so that caret, place
/// and every undo step are there when the window shows the text again.
@MainActor
final class PageController: NSViewController, NSTextViewDelegate {
    let writerDocument: WriterDocument
    let editor = MarkdownTextView(usingTextLayoutManager: true)
    let gateway: EditorMutationGateway
    let page: WritingPage
    private let styler = MarkdownStyler()
    /// Words, headings and places of the text on the page.
    let text = PageStorage()
    private let preferences = WritePreferences.shared
    private(set) lazy var look = PageLook(editor: editor)
    private(set) lazy var hands = Hands(editor: editor, gateway: gateway, page: text)
    private(set) lazy var nextLine = NextLineView(editor: editor, page: text)
    private let dictationGate: DictationGate
    private(set) lazy var dictation = DictationController(editor: editor, gateway: gateway, gate: dictationGate)
    private var resizing: Task<Void, Never>?
    private var focus: FocusCenter? { writerDocument.focus }
    var window: NSWindow? { view.window }

    // MARK: What the window wants to know

    /// Ways through the text for VoiceOver.
    private(set) var ears: PageEars?
    /// A key changed the text.
    var onTyping: (() -> Void)?
    /// The text is another one now, by hand or not.
    var onChange: (() -> Void)?
    var onSelection: (() -> Void)?
    /// Saved, failed, renamed, a word to say: everything but keys.
    var onStatus: (() -> Void)?
    /// Returns true if Escape had something to close.
    var onEscape: (() -> Bool)?
    /// Something in the text moved, before anything is drawn.
    var onEdit: ((EditSpan) -> Void)?
    var onPageMoved: (() -> Void)?
    /// More is known about where the words came from.
    var onSources: (() -> Void)?
    var onAside: (() -> Void)?
    var onSetAside: (() -> Void)?

    init(writerDocument: WriterDocument, dictationGate: DictationGate = .live) {
        self.writerDocument = writerDocument
        self.dictationGate = dictationGate
        gateway = EditorMutationGateway(document: writerDocument)
        page = WritingPage(editor: editor)
        super.init(nibName: nil, bundle: nil)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(nativeUndoCompleted(_:)), name: name, object: writerDocument.undoManager)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged(_:)), name: WritePreferences.didChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        addChild(page)
        page.view.frame = view.bounds; page.view.autoresizingMask = [.width, .height]
        view.addSubview(page.view)
        fill()
        applyPreferences()
    }

    private func fill() {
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
        editor.onLeaveLine = { [weak self] in self?.nextLine.takeOffer() ?? false }
        text.onEdit = { [weak self] in self?.nextLine.edited($0); self?.onEdit?($0) }
        editor.carry = { [weak self] in self?.writerDocument.carry($0) }
        editor.usesFindBar = true
        page.scroll.findBarPosition = .belowContent
        editor.setAccessibilityLabel("Text")
        ears = PageEars(editor: editor) { [weak self] in self.map { $0.text.read(0..<$0.text.length) } ?? [] }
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
        editor.onEscape = { [weak self] in self?.onEscape?() ?? false }
        editor.onRefusedCopy = { [weak self] in self?.focus?.explain(.copy) }
        gateway.onRefusal = { [weak self] in self?.focus?.explain(.externalInsertion) }
        page.noticeAction.target = self; page.noticeAction.action = #selector(actOnNotice(_:))
        writerDocument.startRecordingIfConsented()
        refreshStatus()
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

    @objc private func pageMoved(_ notification: Notification) { look.pageMoved(); onPageMoved?() }

    func undoManager(for view: NSTextView) -> UndoManager? { writerDocument.undoManager }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard writerDocument.session?.snapshot.revision.next != nil else { return false }
        guard let replacementString else { return true }
        let text = (textView.textStorage?.mutableString ?? NSMutableString(string: textView.string)) as NSString
        guard text.canReplace(affectedCharRange) else { return false }
        // Nothing is counted before the text comes near what a file may hold.
        if self.text.facts.utf8 + replacementString.utf8.count > 8 * 1024 * 1024 {
            guard self.text.facts.utf8 - text.substring(with: affectedCharRange).utf8.count + replacementString.utf8.count <= 8 * 1024 * 1024 else { return false }
        }
        let mayChange = gateway.shouldChange(in: affectedCharRange, replacement: replacementString)
        if mayChange, !replacementString.isEmpty, !textView.hasMarkedText(), let storage = textView.textStorage, let clothes = MarkdownStyler.clothes(for: affectedCharRange.location, in: storage) { textView.typingAttributes = clothes }
        return mayChange
    }

    func textDidChange(_ notification: Notification) {
        if let storage = editor.textStorage { styler.dressChanges(in: storage) }
        gateway.didChange()
        if !isTakingIn { look.textChanged(byHand: true); onTyping?() }
        nextLine.textChanged()
        pageChanged()
    }

    /// Everything a key may set off beyond the text itself.
    private func pageChanged() {
        showPlaceholder()
        onChange?()
    }

    /// The very first page says what to do with it.
    private func showPlaceholder() { page.placeholder.isHidden = text.length > 0 || !writerDocument.desk.isNew }

    func textViewDidChangeSelection(_ notification: Notification) {
        // A key moves the caret before its letters are dressed; the page follows after that.
        if !isTakingIn, !styler.isWaiting { look.caretMoved(whileTyping: editor.isTyping) }
        clearMark()
        writerDocument.caretMoved()
        onSelection?()
    }

    /// The document closes. Nothing that was still going on may reach another text.
    func end() {
        dictation.stop()
        resizing?.cancel(); clearingMarks?.cancel(); look.stop()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func systemWillSleep(_ notification: Notification) { dictation.stop() }
    @objc private func preferencesChanged(_ notification: Notification) { applyPreferences() }

    // MARK: - What is said about the text

    /// A sentence only when something needs the author. Called when a state
    /// changes: saved, failed, conflict, session. Never for a key.
    func refreshStatus() {
        let notice = writerDocument.notice, isRunning = focus?.isRunning == true
        // During a session only a problem may speak.
        if let notice, notice.isProblem || !isRunning { page.show(notice.text, action: notice.action) }
        else { page.show(focus?.notice ?? "", action: nil) }
        showPlaceholder()
        onStatus?()
    }

    @objc private func actOnNotice(_ sender: Any?) {
        guard let act = writerDocument.notice?.perform else { return }
        act()
        window?.makeFirstResponder(editor)
    }

    // MARK: - Presentation

    /// Who reads over a text looks at all of it, so the light on one sentence waits.
    var isReadOver = false { didSet { if isReadOver != oldValue { applyPreferences() } } }

    func applyPreferences() {
        let paper = preferences.paper.paper(for: editor.effectiveAppearance), size = CGFloat(preferences.shownSize)
        editor.column = (CGFloat(preferences.measure) * size * 0.5).rounded()
        if styler.use(preferences.face, size: size, isNight: paper.isDark, gutter: editor.gutter) { dress() }
        nextLine.dress(face: preferences.face, colour: paper.quiet.colour)
        look.use(paper, light: isReadOver ? .off : preferences.light, ink: preferences.hasFreshInk, keepsLine: preferences.keepsWritingLine, size: size)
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
            // Words from another Mac have a bar beside them.
            if writerDocument.isFromOtherMac { return }
            for place in places where place.length > 0 && NSMaxRange(place) <= storage.length {
                storage.addAttribute(.backgroundColor, value: WriterColor.mark, range: place)
            }
        }
        isTakingIn = false
        look.textChanged(byHand: false)
        if writerDocument.isFromOtherMac { return places }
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

    // MARK: - Commands

    @objc func useHands(_ sender: Any?) {
        guard let command = ((sender as? NSMenuItem)?.representedObject as? String).flatMap(HandCommand.init) else { return }
        hands.perform(command)
    }

    @objc func leaveLine(_ sender: Any?) { window?.makeFirstResponder(editor); nextLine.ask() }

    @objc func toggleDictation(_ sender: Any?) {
        guard focus?.permits(.dictation) ?? true else { return }
        dictation.onStateChange = { [weak self] _ in self?.refreshStatus() }
        dictation.toggle()
        refreshStatus()
    }

    // MARK: - Set aside

    /// Takes a passage out of the text and lays it beside.
    func setAside(_ passage: Range<Int>) {
        let hole = hands.hole(of: NSRange(passage)), words = text.read(passage)
        guard let start = text.byte(at: passage.lowerBound), !words.isEmpty else { return }
        let document = writerDocument, bytes = NativeText.utf8(of: words), source = document.note.sources?.carry(bytes, at: start).marks
        let one = SetAside.Passage(text: String(decoding: words, as: UTF16.self), when: Date().timeIntervalSince1970, how: .parked, after: document.sentence(before: start), source: source?.isEmpty == false ? source : nil)
        document.parking { hands.make(TextMove(range: hole, replacement: "", selection: hole.lowerBound..<hole.lowerBound, name: "Set Aside", cause: .moving), as: .cut) }
        document.changeAside { $0.park(one) }
    }

    /// The selection, or the sentence with the caret.
    @objc func setSelectionAside(_ sender: Any?) {
        guard !editor.hasMarkedText() else { return }
        let selection = editor.selectedRange(), range = selection.length > 0 ? Range(selection)! : SentencePast.range(of: selection.location, in: text.read(0..<text.length))
        guard let range, !range.isEmpty else { return }
        setAside(range)
        onSetAside?()
    }

    /// Shows a stretch of the text, selected, a little above the middle.
    func go(to place: Range<Int>) {
        let length = editor.textStorage?.length ?? 0, range = NSRange(place.clamped(to: 0..<length))
        editor.setSelectedRange(range)
        view.layoutSubtreeIfNeeded()
        editor.put(range.location, at: (page.view.bounds.height * 0.45).rounded())
        window?.makeFirstResponder(editor)
    }

    /// The sentence with this number, counted from the start.
    func go(toSentence number: Int) {
        guard let words = editor.textStorage?.mutableString else { return }
        var left = number, last: Range<Int>?
        words.enumerateSubstrings(in: NSRange(location: 0, length: words.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, stop in
            let row = NativeText.characters(of: words, in: range.location..<NSMaxRange(range)), mark = LineMark(row)
            for one in Sentences.ranges(in: row, from: mark.length) where !one.isEmpty {
                last = (range.location + one.lowerBound)..<(range.location + one.upperBound); left -= 1
                if left == 0 { stop.pointee = true; return }
            }
        }
        if let last { go(to: last) }
    }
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
