import AppKit
import AVFoundation
import WriterFoundation
import XCTest

/// Stands in for the Mac, so a test never takes the runner's screen away.
@MainActor
private final class FakeFocusSystem: FocusSystem {
    var refuses = false
    private(set) var isProtecting = false
    private(set) var releases = 0
    func protect(_ window: NSWindow) throws {
        if refuses { throw FocusSystemError.refused }
        isProtecting = true
    }
    func release() { isProtecting = false; releases += 1 }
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

    func testRealPresentationIsRestoredExactly() throws {
        let real = MacFocusSystem()
        let window = try XCTUnwrap(controller.window)
        let options = NSApp.presentationOptions, frame = window.frame
        try real.protect(window)
        XCTAssertTrue(NSApp.presentationOptions.contains([.disableProcessSwitching, .disableHideApplication]))
        XCTAssertTrue(NSApp.presentationOptions.isDisjoint(with: [.disableForceQuit, .disableSessionTermination]))
        real.release(); real.release()
        XCTAssertEqual(NSApp.presentationOptions, options)
        XCTAssertEqual(window.frame, frame)
    }

    func testWordsInAnyLanguage() {
        XCTAssertEqual(WordCount.ranges(in: "Don’t stop, 3 words?").count, 4)
        XCTAssertGreaterThan(WordCount.ranges(in: "私は毎日文章を書きます").count, 3)
        XCTAssertEqual(WordCount.ranges(in: "אני כותב").count, 2)
        let text = "é a"
        XCTAssertEqual(WordCount.ranges(in: text).last, (text.utf8.count - 1)..<text.utf8.count)
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition())
    }
}
