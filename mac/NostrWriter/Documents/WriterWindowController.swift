import AppKit
import Combine
import SwiftUI
import WriterFoundation

@MainActor
final class WriterWindowController: NSWindowController, NSToolbarDelegate, NSTextViewDelegate, NSWindowDelegate, NSMenuItemValidation {
    let writerDocument: WriterDocument
    let editor = MarkdownTextView(usingTextLayoutManager: true)
    let gateway: EditorMutationGateway
    private let stage: WriterStage
    private let page: WritingPage
    private let styler = MarkdownStyler()
    private var chrome: QuietChrome?
    private let inspectorModel = EditorInspectorModel()
    private let wordCount = NSTextField(labelWithString: "0 words")
    private let reviewDraft = NSButton(title: "Newer Draft on Relays…", target: nil, action: nil)
    private(set) var preview: ExportPreviewController?
    private var nostrPresenter: NostrPresenter?
    private let retryRecovery = NSButton(title: "Retry Recovery", target: nil, action: nil)
    private let reviewChanges = NSButton(title: "Review Changes", target: nil, action: nil)
    private let history = NSTextField(labelWithString: "Recording off")
    private let headings = NSPopUpButton(frame: .zero, pullsDown: true)
    private let preferences = WritePreferences()
    private var isChromeHidden = false
    private var beforeFocus: (chromeHidden: Bool, sidebar: Bool, inspector: Bool)?
    private var sidebarBeforeHiding = false
    private var focusNotice: AnyCancellable?
    private var focus: FocusCenter? { writerDocument.focus }
    private weak var outlineMenu: NSMenu?
    private weak var publishItem: NSToolbarItem?
    private let dictationGate: DictationGate
    private lazy var dictation = DictationController(editor: editor, gateway: gateway, gate: dictationGate)
    /// Cached product word count. The whole document is counted only on the
    /// coalesced presentation pass, never inside a keystroke.
    private var cachedWordCount = 0
    /// Counts words and reads headings away from the keyboard, so a keystroke
    /// in a long document never waits for a look at the whole text.
    private var presentationWork: Task<Void, Never>?
    private var outline: [OutlineItem]?
    private var showsFocusHighlight = false

    init(writerDocument: WriterDocument, dictationGate: DictationGate = .live) {
        self.writerDocument = writerDocument
        self.dictationGate = dictationGate
        self.gateway = EditorMutationGateway(document: writerDocument)
        let library = (NSApp.delegate as? AppDelegate)?.libraryModel
            ?? WriterLibraryModel(recovery: writerDocument.recoveryLibrary ?? RecoveryLibrary())
        let sidebar = NSHostingController(rootView: WriterLibrarySidebar(model: library, nostr: writerDocument.nostr ?? NostrCenter()))
        let inspector = NSHostingController(rootView: EditorInspectorView(model: inspectorModel))
        sidebar.sizingOptions = []; inspector.sizingOptions = []
        sidebar.view.setAccessibilityLabel("Document sidebar")
        inspector.view.setAccessibilityLabel("Passage inspector")
        page = WritingPage(editor: editor)
        stage = WriterStage(page: page, sidebar: sidebar, inspector: inspector)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Untitled"
        window.tabbingMode = .preferred
        super.init(window: window)
        window.delegate = self
        setupContent(window)
        gateway.attach(editor)
        configureInspector()
        for name in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(nativeUndoCompleted(_:)), name: name, object: writerDocument.undoManager)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged(_:)),
                                               name: WritePreferences.didChangeNotification, object: preferences)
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

    func windowDidBecomeKey(_ notification: Notification) {
        writerDocument.lookForNewerDraft()
        // A window that macOS brings back after a restart never passes `showWindow`.
        DispatchQueue.main.async { [weak self] in self?.nameToolbarMenu(); self?.askForConsentIfNeeded() }
    }

    /// AppKit draws the arrow beside Publish itself and leaves it without a
    /// name, so VoiceOver would only say "menu button".
    func nameToolbarMenu() {
        guard !hasNamedToolbarMenu else { return }
        for part in titleBarParts() {
            // AppKit makes new parts for every question, so a name only stays
            // on parts that are kept.
            guard let cell = part.element as? NSCell, let parts = cell.accessibilityChildren(),
                  let arrow = parts.lazy.compactMap({ $0 as? any NSAccessibilityProtocol })
                      .first(where: { $0.accessibilityRole() == .menuButton && ($0.accessibilityLabel() ?? "").isEmpty }) else { continue }
            arrow.setAccessibilityLabel("More ways to publish")
            cell.setAccessibilityChildren(parts)
            hasNamedToolbarMenu = true
        }
    }
    private var hasNamedToolbarMenu = false

    /// What VoiceOver finds in the title bar. Accessibility children can lead
    /// back to where the search began, so each part is visited once, a few
    /// steps from its view, and never the page itself.
    func titleBarParts() -> [(element: Any, role: NSAccessibility.Role?, label: String, depth: Int)] {
        guard let content = window?.contentView, let frame = content.superview else { return [] }
        var views = frame.subviews.filter { $0 !== content }, next: [(Any, Int)] = []
        while let view = views.popLast() { next.append((view, 0)); views += view.subviews }
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(content), ObjectIdentifier(frame)]
        var found: [(element: Any, role: NSAccessibility.Role?, label: String, depth: Int)] = []
        while let (element, depth) = next.popLast(), found.count < 400 {
            guard seen.insert(ObjectIdentifier(element as AnyObject)).inserted, !(element is NSWindow),
                  let part = element as? any NSAccessibilityProtocol else { continue }
            found.append((element, part.accessibilityRole(), part.accessibilityLabel() ?? "", depth))
            if depth < 4 { next += (part.accessibilityChildren() ?? []).map { ($0, depth + 1) } }
        }
        return found
    }

    func windowDidResignKey(_ notification: Notification) { chrome?.show(); writerDocument.checkpointForInterruption(.interruption) }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeFirstResponder(editor)
        askForConsentIfNeeded()
    }

    private func askForConsentIfNeeded() {
        guard window?.isVisible == true, !writerDocument.consent.hasChosen else { return }
        showRecordingConsent()
    }

    private func setupContent(_ window: NSWindow) {
        window.contentViewController = stage
        window.backgroundColor = WriterColor.paper
        // Toolbar and page are one sheet of paper.
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        chrome = QuietChrome(window: window, strip: page.strip)
        stage.onMouseMove = { [weak self] in self?.chrome?.show() }
        editor.isRichText = false; editor.importsGraphics = false
        editor.allowsUndo = true; editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]; editor.minSize = NSSize(width: 0, height: 0)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textColor = WriterColor.ink; editor.backgroundColor = WriterColor.paper
        editor.insertionPointColor = WriterColor.caret
        editor.isContinuousSpellCheckingEnabled = true
        editor.isGrammarCheckingEnabled = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        if #available(macOS 15.0, *) { editor.writingToolsBehavior = .none }
        editor.usesFindBar = true
        editor.setAccessibilityLabel("Markdown editor")
        editor.setAccessibilityIdentifier("markdown-editor")
        // Bytes were validated on import. The decoding initializer preserves an
        // initial U+FEFF rather than treating the UTF-8 BOM as a removable marker.
        editor.string = String(decoding: writerDocument.sourceBytes, as: UTF8.self)
        editor.textStorage?.delegate = styler
        editor.delegate = self
        editor.onEscape = { [weak self] in self?.exitFocusIfNeeded() ?? false }
        editor.onRefusedCopy = { [weak self] in self?.focus?.explain(.copy) }
        gateway.onRefusal = { [weak self] in self?.focus?.explain(.externalInsertion) }
        retryRecovery.target = writerDocument; retryRecovery.action = #selector(WriterDocument.retryRecovery(_:))
        retryRecovery.bezelStyle = .inline; retryRecovery.isHidden = true
        reviewChanges.target = self; reviewChanges.action = #selector(reviewExternalChanges(_:))
        reviewChanges.bezelStyle = .inline; reviewChanges.isHidden = true
        reviewDraft.target = writerDocument; reviewDraft.action = #selector(WriterDocument.reviewNewerDraft(_:))
        reviewDraft.bezelStyle = .inline; reviewDraft.isHidden = true
        headings.isBordered = false; headings.controlSize = .small
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.image = NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: "Headings")
        headings.menu?.addItem(header)
        headings.toolTip = "Headings"; headings.setAccessibilityLabel("Headings")
        outlineMenu = headings.menu
        for label in [wordCount, history] { label.font = .systemFont(ofSize: 11); label.textColor = WriterColor.quiet }
        wordCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let space = NSView(); space.setContentHuggingPriority(.init(1), for: .horizontal)
        page.strip.setViews([wordCount, space, reviewDraft, reviewChanges, retryRecovery, history, headings], in: .leading)
        // One synchronous pass so the first paint has emphasis, outline and a
        // word count; later edits coalesce through `schedulePresentationRefresh`.
        runPresentationRefresh()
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

        Your document and its encrypted recovery are not deleted. Deleting history \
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
        gateway.commitWholeDocument(origin: origin)
        refreshStatus()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { writerDocument.undoManager }

    func textDidChange(_ notification: Notification) {
        gateway.didChange()
        page.placeholder.isHidden = !editor.string.isEmpty
        chrome?.typing()
        schedulePresentationRefresh()
    }

    // MARK: - Presentation

    private func applyPreferences() {
        let font = preferences.fontChoice.font(ofSize: CGFloat(preferences.fontSize))
        styler.use(font)
        editor.font = font
        editor.defaultParagraphStyle = styler.paragraphStyle
        editor.typingAttributes = [.font: font, .foregroundColor: WriterColor.ink, .paragraphStyle: styler.paragraphStyle]
        if let storage = editor.textStorage { styler.restyle(storage) }
        page.placeholder.font = font
        // An average letter, so that every typeface gives the same number per line.
        let sample = "the quick brown fox jumps over the lazy dog"
        editor.columnWidth = (CGFloat(preferences.measure) * sample.size(withAttributes: [.font: font]).width / CGFloat(sample.count)).rounded()
        applyFocusHighlight()
    }

    private func applyFocusHighlight() {
        // Clearing touches the whole text, so do it once and not on every key.
        guard preferences.focusMode != .off || showsFocusHighlight else { return }
        showsFocusHighlight = preferences.focusMode != .off
        EditorPresentation.applyFocusHighlight(to: editor, mode: preferences.focusMode)
    }

    @discardableResult
    private func exitFocusIfNeeded() -> Bool {
        if let focus, focus.isRunning(in: writerDocument) {
            if focus.state.phase == .exiting { focus.cancelEnd() }
            else if focus.isLocked { focus.explain(.close) }
            else { focus.requestEnd() }
            return true
        }
        guard preferences.focusMode != .off || isChromeHidden else { return false }
        preferences.focusMode = .off
        setChromeHidden(false)
        refreshStatus()
        return true
    }

    private func setChromeHidden(_ hidden: Bool) {
        guard hidden != isChromeHidden else { return }
        isChromeHidden = hidden
        window?.toolbar?.isVisible = !hidden
        if hidden { sidebarBeforeHiding = stage.showsSidebar; stage.showsSidebar = false }
        else { stage.showsSidebar = sidebarBeforeHiding }
    }

    /// Keeps the line being written at the same height.
    private func typewriterScroll() {
        guard let scroll = editor.enclosingScrollView else { return }
        let screenRect = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        guard screenRect.origin.y.isFinite else { return }
        let windowRect = window?.convertFromScreen(screenRect) ?? screenRect
        let viewRect = editor.convert(windowRect, from: nil)
        let visible = scroll.contentView.bounds
        // Reduce Motion: keep the caret visible with the smallest jump instead
        // of continuously recentering the page. The text position is identical;
        // only the amount of on-screen motion changes.
        let plan = TypewriterScrollPlan.plan(
            caret: viewRect,
            visible: visible,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            padding: editor.font?.boundingRectForFont.height ?? 20)
        guard let origin = plan.origin else { return }
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func refreshStatus() {
        let words = cachedWordCount
        let fileState: String
        if writerDocument.fileLifecycle.conflict != nil { fileState = "External changes need review" }
        else if writerDocument.isSavingSource { fileState = "Saving…" }
        else if writerDocument.saveFailed { fileState = "Save failed" }
        // "Saved" is about the file on disk, so compare its exact bytes - not
        // the revision number, which necessarily advances on undo and redo.
        else if let saved = writerDocument.savedFile, let snapshot = writerDocument.session?.snapshot,
                saved.source.documentID == snapshot.documentID, saved.source.utf8 == snapshot.utf8 {
            fileState = "Saved to \(saved.url.deletingLastPathComponent().lastPathComponent)"
        } else { fileState = "Unsaved" }
        let draftState = writerDocument.nostrStatus.draftText.map { " · \($0)" } ?? ""
        wordCount.stringValue = "\(words) \(words == 1 ? "word" : "words") · \(fileState)\(draftState)"
        reviewDraft.isHidden = !writerDocument.nostrStatus.hasConflict
        publishItem?.title = writerDocument.nostrStatus.article == nil ? "Publish" : "Publish Revision"
        wordCount.toolTip = writerDocument.recovery?.message
        let recoveryFailed = writerDocument.recovery?.hasFailure == true || writerDocument.recoveryPreparationError != nil
        retryRecovery.isHidden = !recoveryFailed
        reviewChanges.isHidden = writerDocument.fileLifecycle.conflict == nil
        retryRecovery.toolTip = writerDocument.recovery?.message
        let warning = writerDocument.fileLifecycle.issue ?? (recoveryFailed
            ? "Recovery unavailable. Save your document to a file; your text is still editable."
            : focus?.isRunning == true ? "" : focus?.notice ?? "")
        page.showWarning(warning)
        page.warning.toolTip = writerDocument.recovery?.message
        // What needs the author is never hidden.
        if !warning.isEmpty || writerDocument.saveFailed || writerDocument.fileLifecycle.conflict != nil { chrome?.show() }
        let willPopulate = recordingStatusText
        history.stringValue = willPopulate
        page.placeholder.isHidden = !editor.string.isEmpty
        refreshInspector()
        preview?.model.sourceChanged(to: writerDocument.sessionSnapshot)
    }

    private var recordingStatusText: String {
        switch writerDocument.recordingState {
        case .off:
            return writerDocument.consent.choice == .requested ? "Recording on — starting" : "Recording off"
        case .observing:
            return "Recording on"
        case .paused:
            return "Recording paused"
        case .pausedLimit:
            return "Recording paused — history limit reached"
        case .gap(let reason):
            return "Recording gap — \(reason)"
        }
    }

    private func refreshInspector() {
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
            inspectorModel.recordingDetail = "Detailed history reached its limit. Your writing and recovery are unaffected."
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
        let selection = editor.selectedRange()
        let text = editor.string as NSString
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

    @objc func toggleFocusWriting(_ sender: Any?) {
        let hiding = !isChromeHidden
        setChromeHidden(hiding)
        if hiding { preferences.focusMode = preferences.focusMode == .off ? .paragraph : preferences.focusMode }
        refreshStatus()
    }

    @objc func toggleTypewriterScrolling(_ sender: Any?) { preferences.typewriterScrolling.toggle() }

    @objc func toggleRecording(_ sender: Any?) {
        switch writerDocument.recordingState {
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

    @objc func applyFormatting(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let raw = item.representedObject as? String,
              let formatting = EditorCommands.Formatting(rawValue: raw) else { return }
        EditorCommands.apply(formatting, to: editor, gateway: gateway)
        refreshStatus()
    }

    @objc private func reviewExternalChanges(_ sender: Any?) { writerDocument.fileLifecycle.presentReview() }

    private func showRecordingConsent() {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Store writing history on this Mac?"
        alert.informativeText = "History includes revisions, timing and deleted text. It stays encrypted on this Mac. With it you can later export a writing record that shows how a text came about. Recording is optional."
        alert.addButton(withTitle: "Start Writing with Recording")
        alert.addButton(withTitle: "Write Without Recording")
        alert.addButton(withTitle: "Learn More")
        // No default choice: Return must not silently authorize sensitive history.
        for button in alert.buttons { button.keyEquivalent = "" }
        alert.buttons[1].keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .alertThirdButtonReturn {
                (NSApp.delegate as? AppDelegate)?.showHelp(.history)
                self.showRecordingConsent()
                return
            }
            let choseRecording = response == .alertFirstButtonReturn
            self.writerDocument.consent.choose(choseRecording ? .requested : .off)
            if choseRecording { self.writerDocument.resumeRecording() }
            else { self.writerDocument.stopRecording(pausing: false) }
            self.refreshStatus()
            self.window?.makeFirstResponder(self.editor)
        }
    }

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
        if item.action == #selector(togglePreview(_:)) { item.title = preview == nil ? "Preview Pages" : "Back to Writing"; return true }
        let needsEditor: [Selector] = [#selector(applyFormatting(_:)), #selector(toggleDictation(_:)), #selector(toggleSidebar(_:)), #selector(toggleInspector(_:)),
                                       #selector(toggleFocusWriting(_:)), #selector(showPassageInspector(_:)), #selector(navigateToHeading(_:))]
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
            for formatting in EditorCommands.Formatting.allCases {
                let entry = NSMenuItem(title: formatting.title, action: #selector(applyFormatting(_:)), keyEquivalent: "")
                entry.representedObject = formatting.rawValue; entry.target = self
                button.menu?.addItem(entry)
            }
            item.view = button
        case "preview": details = ("Preview and Export", "doc.richtext"); item.target = self; item.action = #selector(togglePreview(_:))
        case "publish":
            let publish = NSMenuToolbarItem(itemIdentifier: identifier)
            publish.title = "Publish"; publish.label = "Publish"; publish.paletteLabel = "Publish"
            publish.toolTip = "Publish to Nostr"; publish.isBordered = true; publish.showsIndicator = true
            publish.target = self; publish.action = #selector(publishDocument(_:))
            publish.menu = AppMenus.publishing()
            publish.menu.title = "More ways to publish"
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

    /// Revision-bound outline. A heading click moves the caret; it never edits
    /// source and never reuses a stale parse of an older revision.
    private func showOutline(_ items: [OutlineItem]) {
        guard let menu = outlineMenu, items != outline else { return }
        let hasSameHeadings = outline.map { $0.count == items.count && zip($0, items).allSatisfy { $0.level == $1.level && $0.title == $1.title } } ?? false
        outline = items
        if hasSameHeadings {
            // Only their places moved.
            for (entry, item) in zip(menu.items.dropFirst(), items) { entry.representedObject = item.byteRange.lowerBound }
            return
        }
        while menu.items.count > 1 { menu.removeItem(at: menu.items.count - 1) }
        if items.isEmpty {
            let empty = NSMenuItem(title: "No headings", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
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
        guard let item = sender as? NSMenuItem, let offset = item.representedObject as? Int,
              let snapshot = writerDocument.sessionSnapshot else { return }
        guard let range = try? ByteRange(lowerBound: offset, upperBound: offset),
              let native = try? snapshot.nativeRange(for: range) else { return }
        editor.setSelectedRange(NSRange(location: native.location, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        window?.makeFirstResponder(editor)
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard writerDocument.session?.snapshot.revision.next != nil else { return false }
        guard let replacementString else { return true }
        let text = (textView.textStorage?.mutableString ?? NSMutableString(string: textView.string)) as NSString
        guard text.canReplace(affectedCharRange) else { return false }
        // A text of a million UTF-16 units is within both limits, so nearly
        // every keystroke is settled by its length alone.
        if text.length - affectedCharRange.length + replacementString.utf16.count > 1_000_000 {
            let candidate = text.replacingCharacters(in: affectedCharRange, with: replacementString)
            guard candidate.utf8.count <= 8 * 1024 * 1024 && candidate.unicodeScalars.count <= 1_000_000 else { return false }
        }
        return gateway.shouldChange(in: affectedCharRange, replacement: replacementString)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if preferences.focusMode != .off { applyFocusHighlight() }
        if preferences.typewriterScrolling, editor.window?.firstResponder == editor { typewriterScroll() }
        updateInspectorSelection()
    }

    /// Runs the expensive presentation work once, shortly after the last change.
    private func schedulePresentationRefresh() {
        presentationWork?.cancel()
        presentationWork = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard let self, let source = self.writerDocument.sessionSnapshot else { return }
            let facts = await Task.detached(priority: .userInitiated) { PageFacts(source) }.value
            // A newer keystroke has its own turn coming.
            guard !Task.isCancelled, self.writerDocument.sessionSnapshot?.revision == source.revision else { return }
            self.show(facts)
        }
    }

    private func runPresentationRefresh() {
        presentationWork?.cancel()
        if let source = writerDocument.sessionSnapshot { show(PageFacts(source)) } else { refreshStatus() }
    }

    private func show(_ facts: PageFacts) {
        cachedWordCount = facts.words
        applyFocusHighlight()
        showOutline(facts.outline)
        refreshStatus()
    }

    func windowWillClose(_ notification: Notification) {
        // A closing document invalidates any in-flight dictation callbacks so a
        // late transcript can never land in another document.
        dictation.stop()
        presentationWork?.cancel()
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

    func reloadSource() {
        let selection = editor.selectedRange()
        editor.string = String(decoding: writerDocument.sourceBytes, as: UTF8.self)
        editor.setSelectedRange(NSRange(location: min(selection.location, editor.string.utf16.count), length: 0))
        runPresentationRefresh()
    }
}

/// What the status line and the headings menu say about one version of the text.
private struct PageFacts: Sendable {
    let words: Int
    let outline: [OutlineItem]

    init(_ source: SourceSnapshot) {
        words = source.string.split(whereSeparator: \.isWhitespace).count
        outline = EditorOutline.items(in: source)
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
