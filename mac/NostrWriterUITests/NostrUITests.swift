import XCTest

/// Publishing end to end against relays that exist only inside the test launch.
/// Nothing in here reaches a network.
final class NostrUITests: XCTestCase {
    override class func setUp() { super.setUp(); WindowServer.connect() }

    /// The example key printed in the NIP-19 document, never a real identity.
    private static let testKey = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"

    @MainActor
    private func launch(appearance: String = "light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["NW_TEST_DEFAULTS"] = "com.mariusschober.nostrwriter.tests.\(UUID())"
        app.launchEnvironment["NW_TEST_APPEARANCE"] = appearance
        app.launchArguments = ["-recordingChoice", "off", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.textViews["markdown-editor"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIApplication().windows.firstMatch.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The name is chosen in the settings, once, and the page waits meanwhile.
    @MainActor
    private func setUpName(in app: XCUIApplication, _ choice: String) {
        let button = app.buttons["publish-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertEqual(button.label, "Choose a name first")
        button.click()
        let setUp = app.buttons["Set Up…"].firstMatch
        XCTAssertTrue(setUp.waitForExistence(timeout: 5))
        setUp.click()
        let option = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", choice)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        keep("nostr-identity-choice")
        option.click()
    }

    @MainActor
    private func wait(_ element: XCUIElement, _ format: String, _ value: String, _ seconds: TimeInterval = 15) {
        wait(for: [expectation(for: NSPredicate(format: format, value), evaluatedWith: element)], timeout: seconds)
    }

    @MainActor
    func testFirstArticleFromKeyToRevision() throws {
        let app = launch()
        let editor = app.textViews["markdown-editor"]
        editor.typeText("# On quiet tools\n\nA synthetic article for the interface test.")
        app.choose("Publish", "Publish…")
        setUpName(in: app, "I have a key")
        let key = app.secureTextFields["identity-key"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.click(); key.typeText(Self.testKey)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'You are npub1'")).firstMatch.waitForExistence(timeout: 5))
        keep("nostr-identity-paste")
        app.buttons["identity-continue"].click()
        XCTAssertTrue(key.waitForNonExistence(timeout: 10))
        app.typeKey("w", modifierFlags: .command)

        let title = app.descendants(matching: .any)["publish-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "On quiet tools")
        let button = app.buttons["publish-button"]
        wait(button, "label == %@", "Publish")
        XCTAssertTrue(button.isEnabled)
        keep("nostr-review")
        button.click()

        // One rehearsal relay takes it, one refuses, one never answers.
        let arrival = app.staticTexts["publish-arrival"]
        XCTAssertTrue(arrival.waitForExistence(timeout: 15))
        wait(arrival, "value BEGINSWITH %@", "Published on", 30)
        XCTAssertTrue(app.buttons["Copy link"].exists)
        keep("nostr-delivery")

        // The same text now revises its article instead of starting another.
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText(" One more sentence.")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        wait(button, "label == %@", "Publish the revision")
        keep("nostr-revision")
        app.choose("Publish", "What Is Still on Its Way")
        let way = app.descendants(matching: .any)["on-its-way"].firstMatch
        XCTAssertTrue(way.waitForExistence(timeout: 5))
        keep("nostr-on-its-way")
        app.buttons["Done"].firstMatch.click()
        XCTAssertTrue(way.waitForNonExistence(timeout: 5))
        app.terminate()
    }

    @MainActor
    func testNewIdentityMustBeSavedFirst() throws {
        let app = launch(appearance: "dark")
        app.choose("Publish", "Publish…")
        setUpName(in: app, "Create a new one")
        let next = app.buttons["identity-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        app.descendants(matching: .any)["identity-saved"].firstMatch.click()
        XCTAssertTrue(next.isEnabled)
        keep("nostr-identity-create")
        next.click()
        XCTAssertTrue(next.waitForNonExistence(timeout: 10))
        keep("settings-window")
        app.typeKey("w", modifierFlags: .command)
        // Without a title there is nothing to publish.
        let button = app.buttons["publish-button"]
        wait(button, "label == %@", "Publish")
        XCTAssertFalse(button.isEnabled)

        app.typeKey("n", modifierFlags: [.command, .shift])
        let say = app.buttons["say-it"]
        XCTAssertTrue(say.waitForExistence(timeout: 5))
        XCTAssertFalse(say.isEnabled)
        app.typeText("A short synthetic note.")
        XCTAssertTrue(say.isEnabled)
        keep("nostr-say")
        app.typeKey(.return, modifierFlags: .command)
        let said = app.staticTexts["say-said"]
        XCTAssertTrue(said.waitForExistence(timeout: 30))
        wait(said, "value BEGINSWITH %@", "Said at", 30)
        app.terminate()
    }
}
