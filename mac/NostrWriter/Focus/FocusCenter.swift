import AppKit
import WriterFoundation

/// Runs the one focus session of the app and keeps its promises: the way out is
/// always visible, and every ending gives the Mac back.
@MainActor
final class FocusCenter: ObservableObject {
    @Published private(set) var state = FocusState()
    /// One quiet line, such as why a command did nothing.
    @Published private(set) var notice: String?
    let sound: SoundPlayer

    private var reducer = FocusReducer()
    private let system: any FocusSystem
    private let defaults: UserDefaults
    private let now: () -> Double
    private weak var controller: WriterWindowController?
    private var clock: Timer?
    private var isTimed = false
    private var noticeRemoval: Task<Void, Never>?
    private var fresh: FreshWords?
    private var counting: Task<Void, Never>?
    /// The author's last choice, offered again next time.
    private(set) var plan: FocusPlan
    /// Whether somebody has read once what a lock does.
    private(set) var hasLocked: Bool { get { defaults.bool(forKey: "hasLockedOnce") } set { defaults.set(newValue, forKey: "hasLockedOnce") } }
    private static let intentKey = "focusSessionIntent", planKey = "lastSession"
    /// Whether text from outside may come in is set beside the sounds.
    static let clipboardKey = "sessionClipboard"
    static let unsaved = "The last save failed. Save your text somewhere safe first."

    init(system: (any FocusSystem)? = nil, sound: SoundPlayer? = nil, defaults: UserDefaults? = nil,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.system = system ?? MacFocusSystem()
        self.sound = sound ?? SoundPlayer(defaults: defaults)
        self.defaults = defaults ?? ApplicationEnvironment.defaults
        self.now = now
        plan = self.defaults.data(forKey: Self.planKey).flatMap { try? JSONDecoder().decode(FocusPlan.self, from: $0) } ?? FocusPlan()
        if !plan.isPossible { plan = FocusPlan() }
        plan.clipboard = self.defaults.string(forKey: Self.clipboardKey).flatMap(ClipboardPolicy.init) ?? .off
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(appResigned(_:)), name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appReturned(_:)), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(clipboardChosen(_:)), name: UserDefaults.didChangeNotification, object: self.defaults)
        center.addObserver(self, selector: #selector(displaysChanged(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(otherWindowCameForward(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
        workspace.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenOff(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenOff(_:)), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(spaceChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    var isRunning: Bool { state.phase.isRunning || state.phase == .completed }
    /// A paused session holds nothing back, and says so.
    var isLocked: Bool { state.isLocked && state.phase != .interrupted }
    func isRunning(in document: WriterDocument) -> Bool { isRunning && controller?.writerDocument === document }

    /// A lock never survives a crash. The remnant is cleared and explained.
    func recoverAtLaunch() {
        guard defaults.string(forKey: Self.intentKey) != nil else { return }
        defaults.removeObject(forKey: Self.intentKey)
        show("Your last session ended with the app. Nothing is locked, and your text is here.", for: 12)
    }

    // MARK: Beginning and ending

    /// Returns what stands in the way, or nil once the session runs.
    func begin(_ plan: FocusPlan, in controller: WriterWindowController) -> String? {
        guard !isRunning else { return "A session is already running." }
        let document = controller.writerDocument
        guard let snapshot = document.sessionSnapshot else { return "The document isn’t ready yet." }
        self.controller = controller
        self.plan = plan
        defaults.set(try? JSONEncoder().encode(plan), forKey: Self.planKey)
        if plan.isLocked { hasLocked = true }
        isAbrupt = false
        controller.prepareForFocus()
        // Another try later must not begin with this one's leftovers.
        let facts = controller.page.text.facts
        fresh = FreshWords(startingAt: facts.name); counting?.cancel(); counting = nil
        document.onReceipt = { [weak self] in self?.textChanged($0) }
        let presentation = FocusPresentation(priorOptionsToken: "", shieldsOtherDisplays: plan.isLocked, soundEnabled: plan.sound != nil)
        let problem = send(.begin(sessionID: FocusSessionID(), mode: plan.isLocked ? .locked : .normal, documentID: snapshot.documentID, goal: plan.goal,
                                  restrictions: plan.restrictions, baselineWordCount: facts.words,
                                  preflight: FocusPreflight(hasUnresolvedFileConflict: false, hasUnsavedDiskFailure: document.saveFailed),
                                  presentation: presentation, recordedAtEpochSeconds: Date().timeIntervalSince1970))
        if let problem {
            document.onReceipt = nil
            return problem
        }
        return nil
    }

    func requestEnd() {
        // A pause has given everything back already, so there is nothing to wait for.
        if state.phase == .interrupted { send(.recoverStaleSession); return }
        // Nothing has looked at the time since the last change on the screen.
        tick()
        send(.requestEnd)
        // Starts the countdown now and not with the next full second.
        tick()
    }
    /// How far it is, and how to leave.
    func showWayOut() {
        controller?.window?.makeKeyAndOrderFront(nil)
        if state.phase == .completed { _ = controller?.session?.escape() } else { controller?.session?.showEdge(isPinned: state.phase != .active) }
    }
    func cancelEnd() { send(.cancelPendingExit) }

    func resume() {
        tick()
        send(.resume)
        if state.phase == .active, let sound = plan.sound { self.sound.play(sound) }
    }

    func afterGoal(_ action: PostCompletionAction) { send(.completeAfterGoal(action, newSessionID: FocusSessionID())) }

    /// Ends at once, without the countdown: the Mac is shutting down or the
    /// document disappears. Everything is given back first.
    func endNow() {
        isAbrupt = true
        if isRunning {
            reducer.send(.recoverStaleSession).forEach { _ = perform($0) }
            state = reducer.state
            finish()
        }
        system.release(); system.putBack()
        defaults.removeObject(forKey: Self.intentKey)
    }

    /// The window as it was before, once the last word is said.
    func putBack() { system.putBack() }

    func documentClosed(_ document: WriterDocument) { if isRunning(in: document) { endNow() } }

    // MARK: Rules

    func allows(_ command: FocusCommand) -> Bool { state.phase == .interrupted || state.allows(command) }

    /// Says yes, or says no and tells the author why.
    func permits(_ command: FocusCommand) -> Bool {
        if allows(command) { return true }
        explain(command)
        return false
    }

    func explain(_ command: FocusCommand) {
        let reason = switch command {
        case .externalInsertion, .crossDocumentImport: "Text from outside is off for this session."
        case .dictation, .completion: "Only typing counts in this session."
        case .copy, .cut, .exportShare: "Copying is off for this session."
        default: "This waits until your session is over."
        }
        show(reason)
    }

    static let commands: [Selector: FocusCommand] = [
        #selector(NSWindow.performClose(_:)): .close,
        #selector(NSDocumentController.newDocument(_:)): .newDocument,
        #selector(NSDocumentController.openDocument(_:)): .openDocument,
        #selector(NSDocument.saveAs(_:)): .openDocument,
        #selector(WriterDocument.duplicateWriting(_:)): .newDocument,
        #selector(WriterDocument.moveSourceToTrash(_:)): .close,
        #selector(WriterDocument.revealInFinder(_:)): .close,
        #selector(WriterDocument.insertImage(_:)): .openDocument,
        #selector(WriterDocument.exportArchive(_:)): .openDocument,
        #selector(WriterDocument.exportWritingRecord(_:)): .openDocument,
        #selector(WriterDocument.exportPrivateHistory(_:)): .openDocument,
        #selector(WriterDocument.toggleEncryptedDraft(_:)): .settingsChange,
        #selector(AppDelegate.importTextCopy(_:)): .openDocument,
        #selector(AppDelegate.openArchive(_:)): .openDocument,
        #selector(AppDelegate.openPrivateHistory(_:)): .openDocument,
        #selector(AppDelegate.checkWritingRecord(_:)): .openDocument,
        #selector(AppDelegate.showSettings(_:)): .settingsChange,
        #selector(AppDelegate.showWriterHelp(_:)): .openDocument,
        #selector(AppDelegate.showQuickPost(_:)): .quickPost,
        #selector(WriterWindowController.copyArticleLink(_:)): .copy,
        #selector(WriterWindowController.takeArticleDown(_:)): .publish,
        #selector(WriterWindowController.openAnything(_:)): .openDocument,
        #selector(WriterWindowController.renameText(_:)): .close,
        #selector(WriterWindowController.moveText(_:)): .close,
        #selector(WriterWindowController.showCopies(_:)): .settingsChange,
        #selector(WriterWindowController.useRecoverySheet(_:)): .settingsChange,
        #selector(AppDelegate.openRecent(_:)): .openDocument,
        #selector(WriterWindowController.exportPDF(_:)): .openDocument,
        #selector(WriterWindowController.showPages(_:)): .openDocument,
        #selector(WriterWindowController.exportWord(_:)): .openDocument,
        #selector(WriterWindowController.printPages(_:)): .openDocument,
        #selector(WriterWindowController.toggleDrawer(_:)): .openDocument,
        #selector(PageController.toggleDictation(_:)): .dictation,
        #selector(NSText.paste(_:)): .externalInsertion,
        #selector(NSTextView.pasteAsPlainText(_:)): .externalInsertion,
        #selector(NSTextView.pasteAsRichText(_:)): .externalInsertion,
        #selector(NSText.copy(_:)): .copy,
        #selector(NSText.cut(_:)): .cut,
        #selector(NSWindow.performMiniaturize(_:)): .close,
        #selector(NSWindow.toggleFullScreen(_:)): .close,
        #selector(NSApplication.hide(_:)): .close,
        #selector(NSApplication.hideOtherApplications(_:)): .close,
        #selector(NSApplication.unhideAllApplications(_:)): .close,
        #selector(NSApplication.orderFrontStandardAboutPanel(_:)): .openDocument,
        #selector(AppDelegate.checkForUpdates(_:)): .openDocument,
        #selector(WriterWindowController.showOnItsWay(_:)): .openDocument,
    ]

    /// Commands that a locked session never holds back: writing, reading over the
    /// text, the light, the size, the sounds, and every way out. A new command
    /// belongs into one of the two lists.
    static let always: Set<Selector> = [
        #selector(NSApplication.terminate(_:)),
        #selector(NSDocument.save(_:)),
        Selector(("undo:")), Selector(("redo:")),
        #selector(NSText.selectAll(_:)),
        #selector(NSResponder.performTextFinderAction(_:)),
        #selector(AppDelegate.showSpellingAndGrammar(_:)),
        #selector(NSText.checkSpelling(_:)),
        #selector(NSTextView.toggleContinuousSpellChecking(_:)),
        #selector(NSTextView.toggleGrammarChecking(_:)),
        #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)),
        #selector(PageController.useHands(_:)),
        #selector(PageController.setSelectionAside(_:)),
        #selector(PageController.leaveLine(_:)),
        #selector(WriterDocument.goBackToYesterday(_:)),
        #selector(WriterWindowController.showEarlierWording(_:)),
        #selector(WriterWindowController.showLaterWording(_:)),
        #selector(WriterWindowController.sayInOwnWords(_:)),
        #selector(WriterWindowController.toggleAside(_:)),
        #selector(WriterWindowController.listen(_:)),
        #selector(WriterWindowController.markSource(_:)),
        #selector(WriterWindowController.showChanges(_:)),
        #selector(WriterWindowController.togglePageSettings(_:)),
        #selector(WriterWindowController.showWrite(_:)),
        #selector(WriterWindowController.showRevise(_:)),
        #selector(WriterWindowController.showPublish(_:)),
        #selector(WriterWindowController.choosePaper(_:)),
        #selector(WriterWindowController.chooseLight(_:)),
        #selector(WriterWindowController.nextLight(_:)),
        #selector(WriterWindowController.toggleWritingLine(_:)),
        #selector(WriterWindowController.toggleFreshInk(_:)),
        #selector(WriterWindowController.makeLarger(_:)),
        #selector(WriterWindowController.makeSmaller(_:)),
        #selector(WriterWindowController.makeAsSet(_:)),
        #selector(AppDelegate.beginOrEndSession(_:)),
        #selector(AppDelegate.endFocusSession(_:)),
        #selector(AppDelegate.continueFocusSession(_:)),
        #selector(AppDelegate.toggleSound(_:)),
        #selector(AppDelegate.toggleMute(_:)),
        #selector(NSWindow.performZoom(_:)),
        #selector(NSApplication.arrangeInFront(_:)),
    ]

    /// For a key whose command rests. Returns false if it doesn't.
    func saysWhy(_ action: Selector) -> Bool {
        guard rests(action), let command = Self.commands[action] else { return false }
        explain(command)
        return true
    }

    /// Whether a menu item has to rest while the session is locked.
    func rests(_ action: Selector?) -> Bool {
        guard isLocked, let action, let command = Self.commands[action] else { return false }
        // Text moved within the document may still be pasted.
        if command == .externalInsertion { return state.restrictions.clipboard == .blockCopyCutAndPaste }
        return !allows(command)
    }

    // MARK: Machinery

    @discardableResult
    private func send(_ event: FocusEvent) -> String? {
        let wasRestricted = isLocked, before = state.phase
        var problem: String?
        var queue = reducer.send(event)
        while !queue.isEmpty {
            let effect = queue.removeFirst()
            switch perform(effect) {
            case .none: break
            case .more(let effects): queue += effects
            case .problem(let text): problem = text
            }
        }
        state = reducer.state
        if isLocked != wasRestricted || (before != .active && state.phase == .active) { controller?.applyFocusRules() }
        if state.phase != .ended { controller?.session?.changed(state) }
        switch state.phase {
        case .preparing, .active, .interrupted, .exiting: windClock()
        case .completed: stopClock()
        case .idle, .ended: finish(says: problem == nil && !isAbrupt && before != .completed)
        }
        return problem
    }

    private enum Outcome { case none, more([FocusEffect]), problem(String) }

    private func perform(_ effect: FocusEffect) -> Outcome {
        switch effect {
        case .persistSessionIntent(let intent):
            // Written before anything is locked, so a crash can always be explained.
            defaults.set(intent.sessionID.rawValue.uuidString, forKey: Self.intentKey)
            return .more(reducer.send(.intentPersisted(intent.sessionID)))
        case .applyPresentation:
            guard reducer.state.mode == .locked, let window = controller?.window else { return .none }
            do { try system.protect(window) } catch {
                _ = reducer.send(.recoverStaleSession)
                system.release(); system.putBack(); sound.stop()
                defaults.removeObject(forKey: Self.intentKey)
                return .problem(error.localizedDescription)
            }
        case .releaseShields, .restorePresentation: system.release()
        case .startSound: if let wanted = plan.sound { sound.isInBackground = false; sound.play(wanted) }
        case .stopSound: sound.stop(over: reducer.state.phase == .completed ? 0.9 : SoundPlayer.fade)
        case .beginExitCountdown: break
        case .finalizeRecovery: defaults.removeObject(forKey: Self.intentKey)
        case .rejected(let error): return .problem(Self.text(for: error))
        }
        return .none
    }

    /// Nothing is said when the app ends or the text closes.
    private var isAbrupt = false

    private func finish(says: Bool = false) {
        stopClock()
        counting?.cancel(); counting = nil; fresh = nil
        controller?.writerDocument.onReceipt = nil
        let ended = controller
        controller = nil
        ended?.leaveFocus(says ? state : nil)
        if !says, ended?.session?.farewell == nil { system.putBack() }
    }

    /// Sets the one timer for the next moment something on the screen changes: the
    /// line by a whole pixel, or the next second of a countdown. It rests where only
    /// words count and while another app is in front.
    private func windClock() {
        guard isTimed else { isTimed = true; tick(); return }
        clock?.invalidate(); clock = nil
        let wait: Double?
        switch state.phase {
        case .exiting:
            let left = state.exitCountdownRemaining ?? 0, part = left - left.rounded(.down)
            wait = part < 0.05 ? part + 1 : part
        case .active:
            let window = controller?.window
            wait = state.nextStep(width: window.map { Double($0.frame.width) } ?? 1_240, scale: window.map { Double($0.backingScaleFactor) } ?? 2)
        default: wait = nil
        }
        // Somebody who comes back wakes it again.
        guard let wait, isWriting || NSApp.isActive || state.phase == .exiting else { return }
        let timer = Timer(timeInterval: isWriting ? wait : 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = min(wait / 5, 0.2)
        // Common modes keep the clock running while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func stopClock() { clock?.invalidate(); clock = nil; isTimed = false }

    /// Internal so tests can move time without waiting for it.
    func tick() {
        guard state.phase.isRunning else { return }
        send(.tick(monotonic: now(), isForegroundAwake: isWriting))
    }

    /// Replaced in tests, which run without a front window.
    var isWritingOverride: Bool?
    private var isWriting: Bool {
        if let isWritingOverride { return isWritingOverride }
        guard NSApp.isActive, let window = controller?.window else { return false }
        return window.isVisible && !window.isMiniaturized && window.isOnActiveSpace && window.attachedSheet == nil
    }

    private func interrupt(_ reason: FocusInterruptionReason) {
        guard state.phase == .active || state.phase == .exiting, state.mode == .locked, !state.isUnlockedContinuation else {
            // A sound without a lock plays on in the background, but not into a sleeping Mac.
            if reason == .sleep || reason == .screenLock { sound.stop() }
            return
        }
        // Closes the running second, so time away is never counted.
        tick()
        guard state.phase == .active || state.phase == .exiting else { return }
        send(.interruption(reason))
    }

    @objc private func appReturned(_ notification: Notification) { tick() }
    @objc private func clipboardChosen(_ notification: Notification) { plan.clipboard = defaults.string(forKey: Self.clipboardKey).flatMap(ClipboardPolicy.init) ?? .off }
    @objc private func appResigned(_ notification: Notification) {
        interrupt(.appDeactivation)
        // Time doesn't count elsewhere, so the line needs no clock there.
        if state.phase == .active { tick() }
    }
    /// Another document came forward, for example through the Window menu.
    @objc private func otherWindowCameForward(_ notification: Notification) {
        guard isLocked, state.phase == .active || state.phase == .exiting, let window = controller?.window,
              let other = notification.object as? NSWindow, other !== window, other.windowController is WriterWindowController else { return }
        window.makeKeyAndOrderFront(nil)
        explain(.openDocument)
    }
    @objc private func willSleep(_ notification: Notification) { interrupt(.sleep) }
    @objc private func screenOff(_ notification: Notification) { interrupt(.screenLock) }
    @objc private func displaysChanged(_ notification: Notification) { system.displaysChanged() }
    @objc private func spaceChanged(_ notification: Notification) {
        if let window = controller?.window, !window.isOnActiveSpace { interrupt(.protectedEnvironment) }
    }

    // MARK: Words

    private func textChanged(_ receipt: MutationReceipt) {
        guard fresh != nil, let page = controller?.page.text else { return }
        fresh?.apply(receipt, resultingIn: page.facts.name)
        recount()
    }

    /// Three times a second at most, also while the hands never rest.
    private func recount() {
        guard counting == nil else { return }
        counting = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil, let self, let fresh, let page = controller?.page.text else { return }
            counting = nil
            let all = page.words, ranges = fresh.ranges, lines = fresh.lines(of: page.facts, read: page.read), id = state.sessionID
            let typed = await Task.detached { FreshWords.count(ranges, in: lines) }.value
            guard state.sessionID == id, self.fresh != nil else { return }
            send(.updateWordProgress(currentWordCount: all, eligibleNewWordCount: typed))
        }
    }

    // MARK: Words for people

    func show(_ text: String, for seconds: Double = 4) {
        notice = text
        noticeRemoval?.cancel()
        noticeRemoval = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.notice = nil }
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private static func text(for error: FocusError) -> String {
        switch error {
        case .unresolvedFileConflict: "Another app changed this text. Look at that first."
        case .unsavedDiskFailure: unsaved
        case .invalidTimeGoal: "Choose between 1 and 240 minutes."
        case .invalidWordGoal: "Choose between 50 and 20,000 words."
        default: "The session could not start."
        }
    }
}
