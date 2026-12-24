import AppKit
import WriterFoundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Says that this folder is in use. Held until the process ends.
    static var mark: RunningMark?
    /// The app before this one didn't come to an orderly end.
    static var endedBadly = false

    let desk = WriterDesk.current
    let nostr = NostrCenter()
    lazy var focus = FocusCenter()
    lazy var quickPost = SayController(center: nostr, desk: desk)
    lazy var doors = Doors(desk: desk, focus: focus)
    private var settings: SettingsWindowController?
    private var help: HelpWindowController?
    private var textImporter: TextImportController?
    private var terminating = false
    private var hasLaunched = false
    /// The app was started to open something, so what was open last stays closed.
    var wasAskedForAFile = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        WritePreferences.shared.paper.adopt()
        NSApp.mainMenu = AppMenus.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ClipboardOrigin.shared.begin()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceWillSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceWillSleep(_:)), name: NSWorkspace.willPowerOffNotification, object: nil)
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
        NSApp.servicesProvider = doors
        NSApp.activate(ignoringOtherApps: true)
        comeBack()
        focus.recoverAtLaunch()
        Task {
            await OldStore.bringOver(to: desk)
            // Once there is nothing else to do, so that the first drawer has something to show.
            try? await Task.sleep(for: .seconds(4))
            if !desk.isQuitting { desk.keeper.begin(); lendName(); desk.secondCopy.begin() }
        }
    }

    /// Opens what was open, where it was. Asked for one file, the app opens only that.
    private func comeBack() {
        let endedBadly = Self.endedBadly, session = desk.lastSession
        hasLaunched = true
        guard !wasAskedForAFile, NSDocumentController.shared.documents.isEmpty else { Task { await desk.bringBackSpares() }; return }
        let places = session.windows.compactMap { window in desk.open(window).map { (window, $0.url, $0.lease) } }
        Task {
            defer { Task { await desk.bringBackSpares() } }
            guard !places.isEmpty else { NSDocumentController.shared.newDocument(nil); return }
            for (window, url, lease) in places {
                guard let (document, _) = try? await NSDocumentController.shared.openDocument(withContentsOf: url, display: true), let document = document as? WriterDocument else { continue }
                if let lease { document.retainSelectedScope(lease) }
                let frame = NSRect(x: window.frame.x, y: window.frame.y, width: window.frame.width, height: window.frame.height)
                if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(frame).width > 200 }) { document.windowControllers.first?.window?.setFrame(frame, display: true) }
            }
            let open = NSDocumentController.shared.documents.compactMap { $0 as? WriterDocument }
            guard let front = open.first(where: { $0.fileURL?.standardizedFileURL == places.last?.1.standardizedFileURL }) ?? open.last else {
                NSDocumentController.shared.newDocument(nil); return
            }
            front.showWindows()
            if endedBadly, let savedAt = session.savedAt { front.notice = PageNotice(text: Self.afterABadEnd(savedAt: Date(timeIntervalSince1970: savedAt))) }
        }
    }

    static func afterABadEnd(savedAt: Date, calendar: Calendar = .current) -> String {
        let time = savedAt.formatted(date: .omitted, time: .shortened)
        let day = calendar.isDateInToday(savedAt) ? "at \(time)" : "on \(FileName.dayName(savedAt, calendar: calendar).replacingOccurrences(of: "Text of ", with: "")) at \(time)"
        return "You are where you were. The app closed by itself \(day), and at most your last ten seconds are missing."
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

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { hasLaunched }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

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
        desk.noteSession()
        // What closes from now on comes back at the next launch.
        desk.isQuitting = true
        // Each document saves itself first. Only words that can't be written
        // anywhere stop the app from quitting.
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
        guard didCloseAll else { desk.isQuitting = false; desk.noteSession(); NSApp.reply(toApplicationShouldTerminate: false); return }
        Task {
            await quickPost.flush()
            await Self.finish(desk)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    /// The last versions and edits reach the disk before the app ends. Three
    /// seconds are plenty for that, and a stuck disk must not keep the Mac on.
    static func finish(_ desk: WriterDesk) async {
        await desk.secondCopy.finish()
        try? await Deadline.run(seconds: 3) {
            await desk.settle()
            await desk.closeKeeper()
            await desk.versions.close()
            await desk.history.close()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        focus.endNow()
        Pasteboard.forgetSecret()
        Self.mark?.end()
    }

    @objc func openArchive(_ sender: Any?) { ArchiveOpening.openArchive() }
    @objc func checkWritingRecord(_ sender: Any?) { ArchiveOpening.checkRecord() }
    @objc func openPrivateHistory(_ sender: Any?) { ArchiveOpening.openPrivateHistory() }

    @objc func importTextCopy(_ sender: Any?) {
        guard textImporter == nil else { textImporter?.showWindow(sender); return }
        textImporter = TextImportController() { [weak self] in self?.textImporter = nil }
        textImporter?.chooseSource()
    }

    func applicationWillResignActive(_ notification: Notification) { stepBack(); desk.secondCopy.stepBack() }
    func applicationDidBecomeActive(_ notification: Notification) { desk.secondCopy.stepForward() }

    @objc private func workspaceWillSleep(_ notification: Notification) {
        stepBack()
        Task { await nostr.suspend() }
    }

    @objc private func workspaceDidWake(_ notification: Notification) { nostr.resumeAtLaunch(); desk.secondCopy.wokeUp() }

    /// A relay may ask whose texts these are. Asked only where the author agreed.
    private func lendName() {
        desk.secondCopy.name = { [weak nostr] relay, challenge in
            guard let nostr, await nostr.isInUse, let services = try? await nostr.services(), let active = await services.vault.active, active.canSign else { return nil }
            return try? await services.vault.login(to: relay, challenge: challenge, as: active.id)
        }
        desk.secondCopy.nameLabel = { [weak nostr] in nostr?.active.flatMap { $0.canSign ? ($0.label.isEmpty ? "your Nostr name" : $0.label) : nil } }
    }

    private func stepBack() {
        for document in NSDocumentController.shared.documents.compactMap({ $0 as? WriterDocument }) { document.stepBack() }
        desk.noteSession()
    }

    @objc func showSettings(_ sender: Any?) {
        guard focus.permits(.settingsChange) else { return }
        if settings == nil { settings = SettingsWindowController(nostr: nostr, sound: focus.sound, keeper: desk.keeper) }
        settings?.showWindow(sender)
    }

    func showRecordSettings() {
        showSettings(nil)
        settings?.show(.record)
    }

    func showNostrSettings() {
        showSettings(nil)
        settings?.show(.name)
    }

    // MARK: Without a window

    @objc func togglePageSettings(_ sender: Any?) { showSettings(sender) }

    @objc func openAnything(_ sender: Any?) {
        NSDocumentController.shared.newDocument(sender)
        Task { (NSApp.mainWindow?.windowController as? WriterWindowController)?.openAnything(sender) }
    }

    @objc func openRecent(_ sender: Any?) {
        guard let url = (sender as? NSMenuItem)?.representedObject as? URL else { return }
        let window = NSApp.mainWindow?.windowController as? WriterWindowController
        Task {
            do {
                guard let document = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: window == nil).0 as? WriterDocument else { return }
                await window?.show(document)
            } catch { NSApp.presentError(error) }
        }
    }

    // MARK: Focus and sound

    @objc func beginOrEndSession(_ sender: Any?) {
        // While one runs, this asks how far it is and shows the way out.
        if focus.isRunning { focus.showWayOut(); return }
        let window = NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.windowController is WriterWindowController }
        (window?.windowController as? WriterWindowController)?.setUpFocusSession(sender)
    }
    @objc func endFocusSession(_ sender: Any?) { focus.requestEnd() }
    @objc func continueFocusSession(_ sender: Any?) { if focus.state.phase == .exiting { focus.cancelEnd() } else { focus.resume() } }
    @objc func toggleSound(_ sender: Any?) {
        guard let name = (sender as? NSMenuItem)?.representedObject as? String, let sound = Soundscape(rawValue: name) else { return }
        focus.sound.toggle(sound)
    }
    @objc func toggleMute(_ sender: Any?) { focus.sound.isMuted.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if focus.rests(item.action) { return false }
        switch item.action {
        case #selector(beginOrEndSession(_:)):
            item.title = focus.state.phase.isRunning ? focus.state.remaining : "Begin a Session…"
        case #selector(endFocusSession(_:)):
            item.title = focus.isLocked ? "End Session Early" : "End Session"
            return focus.isRunning && focus.state.phase != .exiting
        case #selector(continueFocusSession(_:)):
            item.title = focus.state.phase == .exiting ? "Keep Writing" : "Go On with the Session"
            return focus.state.phase == .exiting || focus.state.phase == .interrupted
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

    func showHelp(_ page: HelpPage?) {
        if help == nil { help = HelpWindowController() }
        help?.show(page)
    }
}
