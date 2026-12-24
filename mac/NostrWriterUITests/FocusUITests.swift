import XCTest

final class FocusUITests: XCTestCase {
    override class func setUp() { super.setUp(); WindowServer.connect() }

    /// The real lock on the real screen: start, write, change your mind, leave.
    @MainActor
    func testLockedSessionStartsAndEndsSafely() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchEnvironment["NW_TEST_APPEARANCE"] = "light"
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.typeText("Before the session.")
        app.typeKey("f", modifierFlags: [.command, .shift])
        let start = app.buttons["focus-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        keep("focus-setup")
        start.click()
        let end = app.buttons["focus-end"]
        XCTAssertTrue(start.waitForNonExistence(timeout: 5))
        editor.typeText(" Written inside.")
        sleep(2)
        keep("focus-locked")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(editor.exists, "Close rests during a locked session")
        app.typeKey("f", modifierFlags: [.command, .shift])
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        end.click()
        let countdown = app.staticTexts["focus-countdown"]
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))
        keep("focus-ending")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(countdown.waitForNonExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        end.click()
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))
        XCTAssertTrue(countdown.waitForNonExistence(timeout: 20))
        let done = app.buttons["focus-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        keep("focus-farewell")
        done.click()
        XCTAssertFalse(end.exists)
        XCTAssertEqual(editor.value as? String, "Before the session. Written inside.")
        app.terminate()
    }

    @MainActor
    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIApplication().windows.firstMatch.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
}
