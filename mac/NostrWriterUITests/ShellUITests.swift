import AppKit
import XCTest

final class ShellUITests: XCTestCase {
    override class func setUp() { super.setUp(); WindowServer.connect() }

    @MainActor
    func testOfflineWritingAndKeyboardUndo() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        // First launch must accept typing immediately, without a click that
        // would mask an incorrect initial responder in the sidebar.
        editor.typeText("Synthetic writing fixture.")
        XCTAssertEqual(editor.value as? String, "Synthetic writing fixture.")
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Replacement")
        editor.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(editor.value as? String, "Synthetic writing fixture.")
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = "Stage 01 writing shell"; attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
    }

    @MainActor
    func testHelpAndPrivacySettings() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.textViews["markdown-editor"].waitForExistence(timeout: 10))
        app.menuBars.menuBarItems["Help"].click()
        app.menuBars.menuItems["Nostr Writer Help"].click()
        let help = app.windows["Nostr Writer Help"]
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        help.buttons["Sessions"].firstMatch.click()
        XCTAssertTrue(help.staticTexts.matching(NSPredicate(format: "value CONTAINS 'begins a session'")).firstMatch.waitForExistence(timeout: 5))
        keep(help, "help")
        app.typeKey("w", modifierFlags: .command)
        app.choose("Nostr Writer", "Folder, Versions, Keys and Relays…")
        let erase = app.buttons["erase-private-data"]
        XCTAssertTrue(erase.waitForExistence(timeout: 5))
        erase.click()
        let cancel = app.dialogs.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        picture.name = "erase-private-data"; picture.lifetime = .keepAlways
        add(picture)
        cancel.click()
        XCTAssertTrue(erase.exists)
        app.terminate()
    }

    /// Apple's own audit of what VoiceOver and other aids are told, for the page,
    /// a focus setup, the settings and the help.
    @MainActor
    func testAccessibilityAudit() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.typeText("# A page\n\nSynthetic text for the audit.")
        try audit(app, "page")
        app.typeKey("f", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["focus-start"].waitForExistence(timeout: 5))
        try audit(app, "focus setup")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["settings-more"].waitForExistence(timeout: 5))
        try audit(app, "settings beside the page")
        app.buttons["settings-more"].click()
        XCTAssertTrue(app.windows["Folder, Versions, Keys and Relays"].waitForExistence(timeout: 5))
        try audit(app, "settings")
        app.typeKey("w", modifierFlags: .command)
        app.menuBars.menuBarItems["Help"].click()
        app.menuBars.menuItems["Nostr Writer Help"].click()
        XCTAssertTrue(app.windows["Nostr Writer Help"].waitForExistence(timeout: 5))
        try audit(app, "help")
        app.terminate()
    }

    /// Reports everything and fails for controls without a name. Groups are
    /// frames without a meaning of their own, and the Touch Bar is the system's.
    @MainActor
    private func audit(_ app: XCUIApplication, _ screen: String) throws {
        try app.performAccessibilityAudit { issue in
            let element = issue.element.map { "\($0.elementType.rawValue) id=\($0.identifier) label=\($0.label) frame=\($0.frame)" } ?? "no element"
            print("AUDIT \(screen): \(issue.compactDescription) — \(element)")
            let controls: [XCUIElement.ElementType] = [.button, .radioButton, .checkBox, .popUpButton, .menuButton, .slider, .textField, .textView, .searchField, .image, .link]
            guard issue.auditType == .sufficientElementDescription, let element = issue.element else { return true }
            return !controls.contains(element.elementType) || !element.label.isEmpty
        }
    }

    @MainActor
    private func keep(_ window: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testTheFirstLaunchAsksNothing() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launch()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(app.sheets.count + app.dialogs.count, 0)
        editor.typeText("Writing without history.")
        XCTAssertEqual(editor.value as? String, "Writing without history.")
        app.terminate()
    }

    /// Killed in the middle of a sentence, the app comes back to the same words.
    @MainActor
    func testForceQuitKeepsTheWords() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let first = "# Pulled plug\n\nThese words had time to be kept."
        editor.typeText(first)
        // The app promises that at most the last ten seconds are missing.
        Thread.sleep(forTimeInterval: 11)
        editor.typeText(" These did not.")
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.mariusschober.nostrwriter.development" }
        // Never anybody else's Nostr Writer.
        let process = try XCTUnwrap(running.count == 1 ? running.first : nil, "\(running.count) running")
        XCTAssertTrue(process.forceTerminate())
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let back = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(back.hasPrefix(first), back)
        XCTAssertTrue((first + " These did not.").hasPrefix(back), back)
        keep(app.windows.firstMatch, "after-a-force-quit")
        app.terminate()
    }

    /// The drawer, ⌘O, the settings and the three places, each with a picture.
    @MainActor
    func testWhatLiesAroundThePage() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchEnvironment["NW_TEST_APPEARANCE"] = "light"
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let editor = app.textViews["markdown-editor"], window = app.windows.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        keep(window, "first-minute")
        editor.typeText("My grandmother sharpened pencils.\n\nShe did it with a kitchen knife.")
        app.typeKey("s", modifierFlags: .command)
        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(app.buttons["drawer-new"].waitForExistence(timeout: 5))
        keep(window, "library")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["settings-more"].waitForExistence(timeout: 5))
        keep(window, "settings")
        app.typeKey(",", modifierFlags: .command)
        app.typeKey("o", modifierFlags: .command)
        app.typeText("knife")
        Thread.sleep(forTimeInterval: 1)
        keep(window, "open-anything")
        app.typeKey(.return, modifierFlags: [])
        for (key, place) in [("2", "revise"), ("3", "publish"), ("1", "write")] {
            app.typeKey(key, modifierFlags: .command)
            Thread.sleep(forTimeInterval: 0.6)
            keep(window, place)
        }
        app.typeKey("f", modifierFlags: [.command, .control])
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(editor.exists)
        app.typeKey("f", modifierFlags: [.command, .control])
        Thread.sleep(forTimeInterval: 2)
        app.terminate()
    }

    @MainActor
    private func drag(_ window: XCUIElement, from start: CGVector, to end: CGVector) {
        let origin = window.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(start).hover()
        origin.withOffset(start).click(forDuration: 0.3, thenDragTo: origin.withOffset(end), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    @MainActor
    func testShellAppearanceAndWindowSizes() throws {
        for (appearance, size) in [("light", "regular"), ("dark", "regular"), ("light", "narrow"), ("dark", "narrow")] {
            let app = XCUIApplication()
            app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
            app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
            app.launchEnvironment["NW_TEST_APPEARANCE"] = appearance
            app.launch()
            let editor = app.textViews["markdown-editor"]
            XCTAssertTrue(editor.waitForExistence(timeout: 10))
            let regular = app.windows.firstMatch.frame.size
            XCTAssertLessThanOrEqual(regular.width, 1240)
            if size == "narrow" {
                // Exercise the real resize handle instead of a startup override
                // that AppKit's document presentation can subsequently replace.
                let window = app.windows.firstMatch
                // The rounded bottom-right corner is transparent. Resize on
                // the straight edges so the gesture actually hits the window.
                // Beside the status bar, because the editor's scroller claims
                // the last points of the edge further up.
                // macOS 27 moved the strip that takes the drag, so look for it
                // the way a hand does, but never outside our own window. Drag
                // past the smallest size, where the app has to stop it.
                for inset in 1...4 where window.frame.width > 761 {
                    let grip = CGVector(dx: window.frame.width - CGFloat(inset), dy: window.frame.height - 36)
                    drag(window, from: grip, to: CGVector(dx: 700, dy: grip.dy))
                }
                for inset in 1...4 where window.frame.height > 521 {
                    let grip = CGVector(dx: window.frame.width / 2, dy: window.frame.height - CGFloat(inset))
                    drag(window, from: grip, to: CGVector(dx: grip.dx, dy: 460))
                }
            }
            editor.click(); editor.typeText("# A quiet place to write\n\nSynthetic interface fixture. Writing stays available without an account.")
            let frame = app.windows.firstMatch.frame
            XCTAssertEqual(frame.width, size == "narrow" ? 760 : regular.width, accuracy: 1)
            XCTAssertEqual(frame.height, size == "narrow" ? 520 : regular.height, accuracy: 1)
            Thread.sleep(forTimeInterval: 0.5)
            let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            attachment.name = "shell-\(appearance)-\(size)"; attachment.lifetime = .keepAlways
            add(attachment)
            app.terminate()
        }
    }
}

extension XCUIApplication {
    /// Picks a command in the menu bar.
    @MainActor
    func choose(_ menu: String, _ item: String) {
        menuBars.menuBarItems[menu].click()
        menuBars.menuItems[item].firstMatch.click()
    }
}

/// A fresh test runner has no connection to the screen yet, and taking a
/// window's picture before it has one stops the runner.
enum WindowServer {
    static func connect() {
        _ = CGMainDisplayID()
        MainActor.assumeIsolated { _ = NSApplication.shared; _ = NSScreen.screens }
    }
}
