import AppKit
import AVFoundation
import WriterFoundation
import XCTest

/// Stands in for the Mac, so a test never takes the runner's screen away.
@MainActor
private final class FakeFocusSystem: FocusSystem {
    var refuses = false
    private(set) var isProtecting = false
    private(set) var releases = 0, putBacks = 0
    func protect(_ window: NSWindow) throws {
        if refuses { throw FocusSystemError.refused }
        isProtecting = true
    }
    func release() { isProtecting = false; releases += 1 }
    func putBack() { putBacks += 1 }
    func displaysChanged() {}
}

/// Sessions with a real document, editor and gateway, and a clock the test moves.
@MainActor
final class FocusTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.focus"
    private var defaults: UserDefaults!
    private var system: FakeFocusSystem!
    private var time = 100.0
    private var center: FocusCenter!
    private var document: WriterDocument!
    private var controller: WriterWindowController!

    override func setUp() async throws {
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        defaults.set("off", forKey: "recordingChoice")
        _ = NSApplication.shared
        system = FakeFocusSystem()
        time = 100
        center = FocusCenter(system: system, defaults: defaults, now: { [unowned self] in self.time })
        center.isWritingOverride = true
        document = WriterDocument()
        document.focus = center
        document.makeWindowControllers()
        controller = try XCTUnwrap(document.windowControllers.first as? WriterWindowController)
    }

    override func tearDown() async throws {
        center.endNow()
        document.close()
        defaults.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
    }

    private func pass(_ seconds: Double) { time += seconds; center.tick() }
    private func type(_ text: String) { controller.editor.insertText(text, replacementRange: controller.editor.selectedRange()) }
    private func paste(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        controller.editor.paste(nil)
    }

    func testTimedSessionCountsOnlyTimeSpentWriting() {
        XCTAssertNil(center.begin(FocusPlan(minutes: 1), in: controller))
        XCTAssertTrue(center.isLocked && system.isProtecting)
        pass(40)
        XCTAssertEqual(center.state.accumulatedActiveSeconds, 40, accuracy: 0.01)
        center.isWritingOverride = false
        pass(500)
        center.isWritingOverride = true
        pass(500)
        XCTAssertEqual(center.state.accumulatedActiveSeconds, 40, accuracy: 0.01, "Time away is not writing time")
        pass(20)
        XCTAssertEqual(center.state.phase, .completed)
        XCTAssertFalse(system.isProtecting, "Reaching the goal opens the lock at once")
        center.afterGoal(.addTenMinutes)
        XCTAssertTrue(center.isLocked && system.isProtecting)
        XCTAssertEqual(center.state.goal, .time(minutes: 10))
    }

    func testEndingEarlyTakesTenSecondsAndCanBeTakenBack() {
        XCTAssertNil(center.begin(FocusPlan(), in: controller))
        type("Kept words")
        center.requestEnd()
        pass(4)
        XCTAssertEqual(center.state.exitCountdownRemaining ?? 0, 6, accuracy: 0.01)
        center.cancelEnd()
        XCTAssertTrue(center.isLocked && center.state.phase == .active)
        center.requestEnd()
        center.tick(); pass(10)
        XCTAssertFalse(center.isRunning || system.isProtecting)
        XCTAssertNil(defaults.string(forKey: "focusSessionIntent"))
        XCTAssertEqual(controller.editor.string, "Kept words")
        XCTAssertTrue(controller.window?.styleMask.contains([.closable, .miniaturizable]) == true)
        paste(" and more")
        XCTAssertEqual(controller.editor.string, "Kept words and more", "Every rule ends with the session")
    }

    func testARefusingMacStartsNothing() {
        system.refuses = true
        XCTAssertNotNil(center.begin(FocusPlan(), in: controller))
        XCTAssertFalse(center.isRunning || center.isLocked)
        XCTAssertNil(defaults.string(forKey: "focusSessionIntent"))
        paste("free")
        XCTAssertEqual(controller.editor.string, "free")
    }

    func testAnInterruptionUnlocksTheMacAndWaitsForTheAuthor() {
        XCTAssertNil(center.begin(FocusPlan(), in: controller))
        pass(5)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertEqual(center.state.phase, .interrupted)
        XCTAssertFalse(system.isProtecting)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        XCTAssertEqual(center.state.phase, .interrupted, "Nothing locks again by itself")
        center.resume()
        XCTAssertTrue(system.isProtecting)
        XCTAssertEqual(center.state.accumulatedActiveSeconds, 5, accuracy: 0.01)
    }

    func testALockNeverSurvivesACrash() {
        XCTAssertNil(center.begin(FocusPlan(), in: controller))
        XCTAssertNotNil(defaults.string(forKey: "focusSessionIntent"))
        let relaunched = FocusCenter(system: FakeFocusSystem(), defaults: defaults)
        relaunched.recoverAtLaunch()
        XCTAssertFalse(relaunched.isRunning)
        XCTAssertNotNil(relaunched.notice)
        XCTAssertNil(defaults.string(forKey: "focusSessionIntent"))
    }

    func testClosingTheDocumentGivesTheMacBack() {
        XCTAssertNil(center.begin(FocusPlan(), in: controller))
        center.documentClosed(document)
        XCTAssertFalse(center.isRunning || system.isProtecting)
    }

    func testWordGoalCountsTypedWordsOnlyAndRefusesText() async throws {
        type("Three old words ")
        XCTAssertNil(center.begin(FocusPlan(isWordGoal: true, words: 50), in: controller))
        paste("pasted text that must not arrive")
        XCTAssertEqual(controller.editor.string, "Three old words ")
        XCTAssertNotNil(center.notice)
        type("two more ")
        try await settle { self.center.state.wordProgress == 2 }
        // The same word typed, deleted and brought back counts once.
        controller.editor.deleteWordBackward(nil)
        controller.editor.undoManager?.undo()
        try await settle { self.controller.editor.string.contains("two") }
        XCTAssertLessThanOrEqual(center.state.wordProgress, 2)
        type(Array(repeating: "word", count: 50).joined(separator: " "))
        try await settle { self.center.state.phase == .completed }
        XCTAssertFalse(system.isProtecting)
    }

    func testEveryRouteForTextFromOutside() {
        XCTAssertNil(center.begin(FocusPlan(clipboard: .blockExternalInsertion), in: controller))
        let editor = controller.editor
        type("Mine")
        paste(" pasted")
        editor.pasteAsPlainText(nil)
        let service = NSPasteboard.withUniqueName()
        service.setString(" from a service", forType: .string)
        _ = editor.readSelection(from: service, type: .string)
        XCTAssertNil(editor.validRequestor(forSendType: nil, returnType: .string))
        editor.insertCompletion("Minestrone", forPartialWordRange: NSRange(location: 0, length: 4), movement: NSTextMovement.return.rawValue, isFinal: true)
        controller.gateway.performProgrammatic(origin: .knownAssistance(.dictation)) { editor.insertText(" dictated", replacementRange: editor.selectedRange()) }
        controller.gateway.performProgrammatic(origin: .findReplace) { editor.insertText(" replaced", replacementRange: editor.selectedRange()) }
        XCTAssertEqual(editor.string, "Mine")
        // Ordinary writing stays whole: input methods, Return, deleting, moving own text.
        editor.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("書", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertNewline(nil)
        XCTAssertEqual(editor.string, "Mine書\n\n")
        editor.deleteBackward(nil)
        editor.selectAll(nil); editor.cut(nil)
        XCTAssertEqual(editor.string, "")
        editor.paste(nil)
        XCTAssertEqual(editor.string, "Mine書")
        service.releaseGlobally()
    }

    func testFullClipboardBlockLeavesTheClipboardAlone() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("untouched", forType: .string)
        XCTAssertNil(center.begin(FocusPlan(clipboard: .blockCopyCutAndPaste), in: controller))
        type("Secret")
        controller.editor.selectAll(nil)
        controller.editor.copy(nil); controller.editor.cut(nil); controller.editor.paste(nil)
        XCTAssertEqual(controller.editor.string, "Secret")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "untouched")
        XCTAssertTrue(center.rests(#selector(NSText.copy(_:))) && center.rests(#selector(AppDelegate.showQuickPost(_:))))
        XCTAssertFalse(center.rests(#selector(NSDocument.save(_:))))
    }

    func testGentleSessionRestrictsNothingAndEndsAtOnce() {
        XCTAssertNil(center.begin(FocusPlan(isLocked: false), in: controller))
        XCTAssertFalse(center.isLocked || system.isProtecting)
        paste("welcome")
        XCTAssertEqual(controller.editor.string, "welcome")
        center.requestEnd()
        XCTAssertFalse(center.isRunning)
    }

    func testAGentleSessionReachesItsGoal() {
        XCTAssertNil(center.begin(FocusPlan(isLocked: false, minutes: 1), in: controller))
        pass(60)
        XCTAssertEqual(center.state.phase, .completed)
        XCTAssertNil(controller.session?.farewell, "The sentence comes first")
        _ = controller.session?.escape()
        XCTAssertNotNil(controller.session?.farewell)
        _ = controller.session?.escape()
        XCTAssertFalse(center.isRunning || controller.frame.isBare)
        XCTAssertEqual(system.putBacks, 1)
    }

    /// The Mac is free at the end of every way a session can end.
    func testEveryEndGivesTheMacBack() {
        let ends: [(String, () -> Void)] = [
            ("early", { self.center.requestEnd(); self.center.tick(); self.pass(10) }),
            ("goal", { self.pass(1_500); _ = self.controller.session?.escape(); _ = self.controller.session?.escape() }),
            ("paused and ended", { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp); self.center.requestEnd() }),
            ("text closed", { self.center.documentClosed(self.document) }),
            ("app ends", { self.center.endNow() }),
        ]
        for (name, end) in ends {
            XCTAssertNil(center.begin(FocusPlan(), in: controller), name)
            XCTAssertTrue(system.isProtecting && controller.frame.isBare && controller.frame.line != nil, name)
            pass(1)
            end()
            XCTAssertFalse(system.isProtecting || center.isRunning || controller.frame.isBare, name)
            XCTAssertTrue(controller.window?.styleMask.contains(.closable) == true, name)
            controller.session?.endFarewell()
            XCTAssertNil(controller.frame.farewell, name); XCTAssertNil(controller.frame.line, name); XCTAssertNil(controller.frame.edge, name)
            XCTAssertNil(defaults.string(forKey: "focusSessionIntent"), name)
        }
    }

    func testWritingThroughTheGoal() async throws {
        XCTAssertNil(center.begin(FocusPlan(minutes: 1), in: controller))
        pass(59)
        let frame = controller.window?.frame
        var written = ""
        for number in 0..<30 {
            let letter = String(UnicodeScalar(UInt8(97 + number % 26)))
            type(letter); written += letter
            if number == 10 { pass(1); XCTAssertEqual(center.state.phase, .completed); XCTAssertFalse(system.isProtecting) }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.editor.string, written)
        XCTAssertEqual(controller.window?.frame, frame)
        XCTAssertEqual(system.putBacks, 0, "The window keeps its size until the end is read")
        XCTAssertNil(controller.session?.farewell, "Nobody is interrupted inside a word")
        type(".")
        try await waitFor("the end", seconds: 6) { self.controller.session?.farewell != nil }
        XCTAssertTrue(controller.nextLine.offers)
    }

    func testTheWayOutComesWhenAsked() {
        XCTAssertNil(center.begin(FocusPlan(), in: controller))
        XCTAssertNil(controller.frame.edge)
        _ = controller.session?.escape()
        XCTAssertNotNil(controller.frame.edge); XCTAssertTrue(controller.frame.places.isHidden)
        type("a")
        XCTAssertNil(controller.frame.edge, "The next key wants the page")
        center.requestEnd()
        XCTAssertEqual(controller.session?.edge?.isAsking, true)
        type("b")
        XCTAssertEqual(center.state.phase, .exiting, "Whoever goes on typing goes on typing")
        _ = controller.session?.escape()
        XCTAssertEqual(center.state.phase, .active)
        XCTAssertNil(controller.frame.edge)
        XCTAssertEqual(controller.editor.string, "ab")
    }

    func testThroughTheKeyhole() async throws {
        let session = try XCTUnwrap(controller.session)
        type("A page.")
        session.ask(for: FocusPlan(), title: "A page")
        let night = try XCTUnwrap(session.night), model = try XCTUnwrap(night.model)
        XCTAssertTrue(model.isFirstLock)
        model.type(5); XCTAssertEqual(model.plan.minutes, 5)
        model.nextRow(); model.move(-1); XCTAssertFalse(model.plan.isLocked); model.move(1); XCTAssertTrue(model.plan.isLocked)
        XCTAssertNil(center.sound.playing, "Nobody chose a sound")
        system.refuses = true
        model.begin()
        try await waitFor("the reason") { model.problem != nil }
        XCTAssertNotNil(session.night); XCTAssertFalse(center.isRunning)
        system.refuses = false
        model.begin()
        try await waitFor("the page") { self.center.isLocked && session.night == nil }
        XCTAssertEqual(controller.frame.pageShift, .zero)
        XCTAssertTrue(center.hasLocked)
        center.endNow()
        session.ask(for: center.plan, title: "")
        XCTAssertEqual(session.night?.model?.plan.minutes, 5, "What was chosen last is chosen again")
        session.leaveNight()
        XCTAssertNil(controller.frame.night)
    }

    func testEveryCommandHasARule() {
        var seen = 0
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { walk(submenu); continue }
                guard let action = item.action, !item.isSeparatorItem else { continue }
                seen += 1
                XCTAssertTrue(FocusCenter.commands[action] != nil || FocusCenter.always.contains(action), "No rule for \(item.title) (\(action))")
            }
        }
        walk(AppMenus.make())
        XCTAssertGreaterThan(seen, 90)
        XCTAssertTrue(FocusCenter.always.isDisjoint(with: FocusCenter.commands.keys))
        XCTAssertNil(center.begin(FocusPlan(clipboard: .blockCopyCutAndPaste), in: controller))
        for (action, command) in FocusCenter.commands where !center.allows(command) {
            XCTAssertTrue(center.saysWhy(action), "\(action) does nothing and says nothing")
            XCTAssertNotNil(center.notice)
        }
    }

    func testRealPresentationIsRestoredExactly() throws {
        let real = MacFocusSystem()
        let window = try XCTUnwrap(controller.window)
        let options = NSApp.presentationOptions, frame = window.frame
        try real.protect(window)
        XCTAssertTrue(NSApp.presentationOptions.contains([.disableProcessSwitching, .disableHideApplication]))
        XCTAssertTrue(NSApp.presentationOptions.isDisjoint(with: [.disableForceQuit, .disableSessionTermination]))
        real.release(); real.release(); real.putBack()
        XCTAssertEqual(NSApp.presentationOptions, options)
        XCTAssertEqual(window.frame, frame)
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition())
    }
}
