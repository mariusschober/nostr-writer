import XCTest

final class ExportUITests: XCTestCase {
    override class func setUp() { super.setUp(); WindowServer.connect() }

    @MainActor
    func testPreviewShowsPagesAndReturnsToWriting() throws {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchEnvironment["NW_TEST_APPEARANCE"] = "light"
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let editor = app.textViews["markdown-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.typeText("# On quiet tools\n\nA synthetic page for the interface test, with *emphasis* and a [link](https://example.com).\n\n> A quotation.\n\n1. One\n2. Two")
        app.typeKey("p", modifierFlags: [.command, .option])
        let status = app.staticTexts["preview-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let ready = expectation(for: NSPredicate(format: "value BEGINSWITH '1 page'"), evaluatedWith: status)
        wait(for: [ready], timeout: 15)
        keep("export-editorial")
        app.radioButtons["Manuscript"].click()
        XCTAssertTrue(app.menuButtons["preview-export"].firstMatch.waitForExistence(timeout: 5) || app.popUpButtons["preview-export"].exists)
        sleep(1)
        keep("export-manuscript")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(try XCTUnwrap(editor.value as? String).hasPrefix("# On quiet tools"))
        app.terminate()
    }

    @MainActor
    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIApplication().windows.firstMatch.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
}
