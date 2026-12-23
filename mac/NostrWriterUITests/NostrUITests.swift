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

    @MainActor
    func testFirstArticleFromKeyToRevision() throws {
        let app = launch()
        let editor = app.textViews["markdown-editor"]
        editor.typeText("# On quiet tools\n\nA synthetic article for the interface test.")
        app.typeKey("p", modifierFlags: [.command, .shift])
        let paste = app.buttons.containing(NSPredicate(format: "label CONTAINS 'I have a key'")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 10))
        keep("nostr-identity-choice")
        paste.click()
        let key = app.secureTextFields["identity-key"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.click(); key.typeText(Self.testKey)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'You are npub1'")).firstMatch.waitForExistence(timeout: 5))
        keep("nostr-identity-paste")
        app.buttons["identity-continue"].click()

        let title = app.descendants(matching: .any)["publish-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "On quiet tools")
        keep("nostr-review")
        app.buttons["publish-confirm"].click()

        let headline = app.staticTexts["delivery-headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 10))
        let published = expectation(for: NSPredicate(format: "value == 'Published'"), evaluatedWith: headline)
        wait(for: [published], timeout: 15)
        XCTAssertTrue(app.buttons["Copy Link"].exists)
        keep("nostr-delivery")
        app.buttons["Done"].click()

        // The same document now revises its article instead of starting another.
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Publish Revision"].waitForExistence(timeout: 10))
        keep("nostr-revision")
        app.buttons["Cancel"].click()
        app.typeKey("o", modifierFlags: [.command, .option])
        XCTAssertTrue(app.windows["Outbox"].waitForExistence(timeout: 5))
        keep("nostr-outbox")
        app.terminate()
    }

    @MainActor
    func testNewIdentityMustBeSavedFirst() throws {
        let app = launch(appearance: "dark")
        app.typeKey("p", modifierFlags: [.command, .shift])
        let create = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Create a new one'")).firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.click()
        let next = app.buttons["identity-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        app.checkBoxes["identity-saved"].click()
        XCTAssertTrue(next.isEnabled)
        keep("nostr-identity-create")
        next.click()
        XCTAssertTrue(app.descendants(matching: .any)["publish-title"].firstMatch.waitForExistence(timeout: 10))
        // Without a title there is nothing to publish.
        XCTAssertFalse(app.buttons["publish-confirm"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("n", modifierFlags: [.command, .shift])
        let post = app.descendants(matching: .any)["quick-post"].firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        app.typeText("A short synthetic note.")
        keep("nostr-quick-post")
        app.typeKey(.return, modifierFlags: .command)
        let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: post)
        wait(for: [hidden], timeout: 10)

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.windows["Settings"].waitForExistence(timeout: 5) || app.windows.count > 1)
        keep("settings-writing")
        app.typeKey("w", modifierFlags: .command)
        app.terminate()
    }
}
