import AppKit
import NaturalLanguage
import WriterFoundation

/// Counts words the way a dictionary would, in any language.
enum WordCount {
    static func ranges(in text: String) -> [Range<Int>] {
        var text = text
        text.makeContiguousUTF8()
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var result: [Range<Int>] = [], position = text.startIndex, offset = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            offset += text.utf8.distance(from: position, to: range.lowerBound)
            let length = text.utf8.distance(from: range.lowerBound, to: range.upperBound)
            result.append(offset..<(offset + length))
            offset += length; position = range.upperBound
            return !Task.isCancelled
        }
        return result
    }
}

/// What the author asks for before a session starts.
struct FocusPlan: Equatable {
    var isLocked = true
    var isWordGoal = false
    var minutes = 25
    var words = 500
    var clipboard = ClipboardPolicy.off
    var sound: Soundscape?

    var goal: FocusGoal? { !isLocked ? nil : isWordGoal ? .words(target: words) : .time(minutes: minutes) }
    /// A word goal only means something if pasting can't reach it.
    var restrictions: FocusRestrictions {
        guard isLocked else { return FocusRestrictions() }
        return FocusRestrictions(clipboard: isWordGoal && clipboard == .off ? .blockExternalInsertion : clipboard)
    }
}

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
    private(set) var plan = FocusPlan()
    private static let intentKey = "focusSessionIntent"

    init(system: (any FocusSystem)? = nil, sound: SoundPlayer? = nil, defaults: UserDefaults? = nil,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.system = system ?? MacFocusSystem()
        self.sound = sound ?? SoundPlayer(defaults: defaults)
        self.defaults = defaults ?? ApplicationEnvironment.defaults
        self.now = now
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(appResigned(_:)), name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(displaysChanged(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(otherWindowCameForward(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
        workspace.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenOff(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenOff(_:)), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(spaceChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    var isRunning: Bool { state.phase.isRunning || state.phase == .completed }
    var isLocked: Bool { state.isLocked }
    func isRunning(in document: WriterDocument) -> Bool { isRunning && controller?.writerDocument === document }

    /// A lock never survives a crash. The remnant is cleared and explained.
    func recoverAtLaunch() {
        guard defaults.string(forKey: Self.intentKey) != nil else { return }
        defaults.removeObject(forKey: Self.intentKey)
        show("Your last focus session was interrupted. Nothing is locked, and your text was kept.", for: 12)
    }

    // MARK: Beginning and ending

    /// Returns what stands in the way, or nil once the session runs.
    func begin(_ plan: FocusPlan, in controller: WriterWindowController) -> String? {
        guard !isRunning else { return "A session is already running." }
        let document = controller.writerDocument
        guard let snapshot = document.sessionSnapshot else { return "The document isn't ready yet." }
        self.controller = controller
        self.plan = plan
        controller.prepareForFocus()
        // Another try later must not begin with this one's leftovers.
        fresh = plan.isWordGoal && plan.isLocked ? FreshWords(startingAt: snapshot.digest) : nil
        let baseline = fresh == nil ? nil : WordCount.ranges(in: snapshot.string).count
        document.onReceipt = { [weak self] in self?.textChanged($0) }
        let presentation = FocusPresentation(priorOptionsToken: "", shieldsOtherDisplays: plan.isLocked, soundEnabled: plan.sound != nil)
        let problem = send(.begin(sessionID: FocusSessionID(), mode: plan.isLocked ? .locked : .normal, documentID: snapshot.documentID, goal: plan.goal,
                                  restrictions: plan.restrictions, baselineWordCount: baseline,
                                  preflight: FocusPreflight(hasUnresolvedFileConflict: false, hasUnsavedDiskFailure: document.saveFailed),
                                  presentation: presentation, recordedAtEpochSeconds: Date().timeIntervalSince1970))
        if let problem {
            document.onReceipt = nil
            controller.leaveFocus()
            return problem
        }
        return nil
    }

    func requestEnd() {
        // Nothing has looked at the time since the last change on the screen.
        tick()
        send(.requestEnd)
        // Starts the countdown now and not with the next full second.
        tick()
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
        if isRunning {
            reducer.send(.recoverStaleSession).forEach { _ = perform($0) }
            state = reducer.state
            finish()
        }
        system.release()
        defaults.removeObject(forKey: Self.intentKey)
    }

    func documentClosed(_ document: WriterDocument) { if isRunning(in: document) { endNow() } }

    // MARK: Rules

    func allows(_ command: FocusCommand) -> Bool { state.allows(command) }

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
        default: "This waits until your session is over. You can end it early above."
        }
        show(reason)
    }

    private static let commands: [Selector: FocusCommand] = [
        #selector(NSWindow.performClose(_:)): .close,
        #selector(NSDocumentController.newDocument(_:)): .newDocument,
        #selector(NSDocumentController.openDocument(_:)): .openDocument,
        #selector(NSDocument.saveAs(_:)): .openDocument,
        #selector(WriterDocument.duplicateWriting(_:)): .newDocument,
        #selector(WriterDocument.goBackToYesterday(_:)): .crossDocumentImport,
        #selector(WriterDocument.moveSourceToTrash(_:)): .close,
        #selector(WriterDocument.revealInFinder(_:)): .close,
        #selector(WriterDocument.insertImage(_:)): .openDocument,
        #selector(WriterDocument.exportArchive(_:)): .openDocument,
        #selector(WriterDocument.exportWritingRecord(_:)): .openDocument,
        #selector(WriterDocument.exportPrivateHistory(_:)): .openDocument,
        #selector(WriterDocument.toggleEncryptedDraft(_:)): .settingsChange,
        #selector(WriterDocument.removeEncryptedDraft(_:)): .settingsChange,
        #selector(AppDelegate.importTextCopy(_:)): .openDocument,
        #selector(AppDelegate.openArchive(_:)): .openDocument,
        #selector(AppDelegate.openPrivateHistory(_:)): .openDocument,
        #selector(AppDelegate.checkWritingRecord(_:)): .openDocument,
        #selector(AppDelegate.showSettings(_:)): .settingsChange,
        #selector(AppDelegate.showWriterHelp(_:)): .openDocument,
        #selector(AppDelegate.showQuickPost(_:)): .quickPost,
        #selector(AppDelegate.showOutbox(_:)): .publish,
        #selector(AppDelegate.showRemoteDrafts(_:)): .openDocument,
        #selector(WriterWindowController.publishDocument(_:)): .publish,
        #selector(WriterWindowController.reviewAndPublish(_:)): .publish,
        #selector(WriterWindowController.showPublish(_:)): .openDocument,
        #selector(WriterWindowController.openAnything(_:)): .openDocument,
        #selector(WriterWindowController.renameText(_:)): .close,
        #selector(WriterWindowController.moveText(_:)): .close,
        #selector(WriterWindowController.togglePageSettings(_:)): .settingsChange,
        #selector(WriterWindowController.showCopies(_:)): .settingsChange,
        #selector(WriterWindowController.useRecoverySheet(_:)): .settingsChange,
        #selector(WriterWindowController.markSource(_:)): .openDocument,
        #selector(WriterWindowController.showChanges(_:)): .openDocument,
        #selector(AppDelegate.openRecent(_:)): .openDocument,
        #selector(WriterWindowController.exportPDF(_:)): .openDocument,
        #selector(WriterWindowController.exportWord(_:)): .openDocument,
        #selector(WriterWindowController.printPages(_:)): .openDocument,
        #selector(WriterWindowController.toggleDrawer(_:)): .openDocument,
        #selector(PageController.toggleDictation(_:)): .dictation,
        #selector(NSText.paste(_:)): .externalInsertion,
        #selector(NSTextView.pasteAsPlainText(_:)): .externalInsertion,
        #selector(NSTextView.pasteAsRichText(_:)): .externalInsertion,
        #selector(NSText.copy(_:)): .copy,
        #selector(NSText.cut(_:)): .cut,
    ]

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
        let wasRestricted = state.isLocked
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
        if state.isLocked != wasRestricted || state.phase == .active { controller?.applyFocusRules(state) }
        switch state.phase {
        case .preparing, .active, .interrupted, .exiting: windClock()
        case .completed: stopClock()
        case .idle, .ended: finish()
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
                system.release(); sound.stop()
                defaults.removeObject(forKey: Self.intentKey)
                return .problem(error.localizedDescription)
            }
        case .releaseShields, .restorePresentation: system.release()
        case .startSound: if let wanted = plan.sound { sound.play(wanted) }
        case .stopSound: sound.stop()
        case .beginExitCountdown: break
        case .finalizeRecovery(let reason):
            defaults.removeObject(forKey: Self.intentKey)
            if reason == .goalReached { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: "Goal reached", .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
        case .rejected(let error): return .problem(Self.text(for: error))
        }
        return .none
    }

    private func finish() {
        stopClock()
        counting?.cancel(); counting = nil; fresh = nil
        controller?.writerDocument.onReceipt = nil
        let ended = controller
        controller = nil
        ended?.leaveFocus()
    }

    /// Sets the one timer for the next moment something on the screen changes:
    /// the next second of a countdown. Where only words count, it stays still.
    private func windClock() {
        guard isTimed else { isTimed = true; tick(); return }
        clock?.invalidate(); clock = nil
        let left: Double? = switch state.phase {
        case .exiting: state.exitCountdownRemaining
        case .active where !state.isUnlockedContinuation: if case .time(let minutes) = state.goal { Double(minutes * 60) - state.accumulatedActiveSeconds } else { nil }
        default: nil
        }
        guard let left else { return }
        let part = left - left.rounded(.down)
        let timer = Timer(timeInterval: isWriting ? (part < 0.05 ? part + 1 : part) : 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = 0.1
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

    @objc private func appResigned(_ notification: Notification) { interrupt(.appDeactivation) }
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
        guard fresh != nil else { return }
        fresh?.apply(receipt)
        recount(receipt.post)
    }

    private func recount(_ source: SourceSnapshot) {
        guard let fresh else { return }
        counting?.cancel()
        counting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let counts = await Task.detached { () -> (Int, Int) in
                let words = WordCount.ranges(in: source.string)
                return (words.count, fresh.count(of: words))
            }.value
            guard !Task.isCancelled else { return }
            self?.send(.updateWordProgress(currentWordCount: counts.0, eligibleNewWordCount: counts.1))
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
        case .unresolvedFileConflict: "The file changed outside Nostr Writer. Review that first, then start the session."
        case .unsavedDiskFailure: "The last save failed. Save your text somewhere safe first."
        case .invalidTimeGoal: "Choose between 1 and 240 minutes."
        case .invalidWordGoal: "Choose between 50 and 20,000 words."
        default: "The session could not start."
        }
    }
}
