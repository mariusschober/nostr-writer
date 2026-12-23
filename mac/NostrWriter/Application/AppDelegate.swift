import AppKit
import WriterFoundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let recoveryLibrary = RecoveryLibrary()
    lazy var libraryModel = WriterLibraryModel(recovery: recoveryLibrary)
    let nostr = NostrCenter()
    lazy var focus = FocusCenter()
    lazy var quickPost = QuickPostController(center: nostr, recovery: recoveryLibrary)
    private var outbox: OutboxWindowController?
    private var remoteDrafts: NSWindowController?
    private var settings: SettingsWindowController?
    private var help: HelpWindowController?
    private var textImporter: TextImportController?
    private var terminating = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let mode = ProcessInfo.processInfo.environment["NW_TEST_APPEARANCE"] {
            if mode == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }
            if mode == "light" { NSApp.appearance = NSAppearance(named: .aqua) }
        }
        #endif
        NSApp.mainMenu = AppMenus.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceDidWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        #if DEBUG
        if ApplicationEnvironment.testSuite != nil {
            NotificationCenter.default.addObserver(self, selector: #selector(keepTestWindowOnMainDisplay(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        }
        #endif
        #if DEBUG
        // Unit tests run inside the app. They bring their own documents, so the
        // app stays in the background and never takes the keyboard.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            NSApp.setActivationPolicy(.accessory)
            return
        }
        #endif
        nostr.resumeAtLaunch()
        quickPost.start()
        NSApp.activate(ignoringOtherApps: true)
        if NSDocumentController.shared.documents.isEmpty {
            NSDocumentController.shared.newDocument(nil)
        }
        focus.recoverAtLaunch()
    }

    #if DEBUG
    /// The interface tests can only photograph and click reliably on the display
    /// with the menu bar.
    @objc private func keepTestWindowOnMainDisplay(_ notification: Notification) {
        // A window that opens with a sheet, such as the first question, never
        // becomes key itself.
        guard let key = notification.object as? NSWindow, case let window = key.sheetParent ?? key, window.level == .normal,
              let main = NSScreen.screens.first, !main.frame.contains(window.frame) else { return }
        let space = main.visibleFrame, size = window.frame.size
        window.setFrameOrigin(NSPoint(x: space.midX - size.width / 2, y: max(space.minY, space.midY - size.height / 2)))
    }
    #endif

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        if focus.isLocked, !isSystemQuitting {
            // Quitting is the same wish as ending early, so it gets the same way out.
            focus.requestEnd()
            return .terminateCancel
        }
        // The Mac's own shutdown is never held up by a session.
        focus.endNow()
        terminating = true
        // Defer even an empty-document callback until after terminateLater is
        // returned. Native close negotiation retains Save/Discard/Cancel and
        // each WriterDocument's bounded recovery flush.
        Task { @MainActor in
            NSDocumentController.shared.closeAllDocuments(withDelegate: self,
                didCloseAllSelector: #selector(documentsClosed(_:didCloseAll:contextInfo:)), contextInfo: nil)
        }
        return .terminateLater
    }

    /// Logging out, restarting and shutting down say why they ask an app to quit.
    private var isSystemQuitting: Bool {
        let quitReason: AEKeyword = 0x7768_793F // 'why?'
        return NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: quitReason) != nil
    }

    @objc private func documentsClosed(_ controller: NSDocumentController, didCloseAll: Bool, contextInfo: UnsafeMutableRawPointer?) {
        terminating = false
        guard didCloseAll else { NSApp.reply(toApplicationShouldTerminate: false); return }
        Task {
            await Self.finish(recoveryLibrary)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    /// The last edits reach the writing history before the app ends. Three
    /// seconds are plenty for that, and a stuck disk must not keep the Mac on.
    static func finish(_ library: RecoveryLibrary) async {
        try? await RecoveryDeadline.run(seconds: 3) { await library.closeSharedHistoryJournal() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        focus.endNow()
        Pasteboard.forgetSecret()
    }

    @objc func openArchive(_ sender: Any?) { ArchiveOpening.openArchive() }
    @objc func checkWritingRecord(_ sender: Any?) { ArchiveOpening.checkRecord() }
    @objc func openPrivateHistory(_ sender: Any?) { ArchiveOpening.openPrivateHistory() }

    @objc func importTextCopy(_ sender: Any?) {
        guard textImporter == nil else { textImporter?.showWindow(sender); return }
        textImporter = TextImportController(library: recoveryLibrary) { [weak self] in self?.textImporter = nil }
        textImporter?.chooseSource()
    }

    func applicationWillResignActive(_ notification: Notification) { checkpointDocuments(.interruption) }

    @objc private func workspaceWillSleep(_ notification: Notification) {
        checkpointDocuments(.sleep)
        Task { await nostr.suspend() }
    }

    @objc private func workspaceDidWake(_ notification: Notification) { nostr.resumeAtLaunch() }

    private func checkpointDocuments(_ boundary: ObservationBoundary) {
        for document in NSDocumentController.shared.documents.compactMap({ $0 as? WriterDocument }) {
            document.checkpointForInterruption(boundary)
        }
    }

    @objc func showSettings(_ sender: Any?) {
        if settings == nil { settings = SettingsWindowController(nostr: nostr, sound: focus.sound) }
        settings?.showWindow(sender)
    }

    func showNostrSettings() {
        showSettings(nil)
        settings?.show(.nostr)
    }

    // MARK: Focus and sound

    @objc func startFocusSession(_ sender: Any?) {
        let window = NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.windowController is WriterWindowController }
        (window?.windowController as? WriterWindowController)?.setUpFocusSession(sender)
    }
    @objc func endFocusSession(_ sender: Any?) { focus.requestEnd() }
    @objc func continueFocusSession(_ sender: Any?) { focus.resume() }
    @objc func toggleSound(_ sender: Any?) {
        guard let name = (sender as? NSMenuItem)?.representedObject as? String, let sound = Soundscape(rawValue: name) else { return }
        focus.sound.toggle(sound)
    }
    @objc func toggleMute(_ sender: Any?) { focus.sound.isMuted.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if focus.rests(item.action) { return false }
        switch item.action {
        case #selector(startFocusSession(_:)): return !focus.isRunning
        case #selector(endFocusSession(_:)):
            item.title = focus.isLocked ? "End Session Early…" : "End Session"
            return focus.isRunning && focus.state.phase != .exiting
        case #selector(continueFocusSession(_:)): return focus.state.phase == .interrupted
        case #selector(toggleSound(_:)):
            item.state = (item.representedObject as? String) == focus.sound.playing?.rawValue ? .on : .off
        case #selector(toggleMute(_:)):
            item.state = focus.sound.isMuted ? .on : .off
            return focus.sound.playing != nil
        default: break
        }
        return true
    }

    @objc func showQuickPost(_ sender: Any?) { quickPost.show() }

    @objc func showOutbox(_ sender: Any?) {
        if outbox == nil { outbox = OutboxWindowController(center: nostr) }
        outbox?.showWindow(sender)
    }

    @objc func showRemoteDrafts(_ sender: Any?) {
        if remoteDrafts == nil { remoteDrafts = RemoteDraftsWindowController(center: nostr) }
        remoteDrafts?.showWindow(sender)
    }

    /// Shows the shared native Spelling and Grammar panel for the writing view.
    @objc func showSpellingAndGrammar(_ sender: Any?) {
        NSSpellChecker.shared.spellingPanel.orderFront(sender)
    }

    /// Opens the public release page in the browser. The app itself never
    /// looks for or installs updates.
    @objc func checkForUpdates(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://github.com/mariusschober/nostr-writer/releases")!)
    }

    @objc func showWriterHelp(_ sender: Any?) { showHelp(nil) }

    func showHelp(_ topic: HelpTopic?) {
        if help == nil { help = HelpWindowController() }
        help?.show(topic)
    }
}
