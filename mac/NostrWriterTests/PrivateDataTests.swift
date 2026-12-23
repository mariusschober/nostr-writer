import XCTest

@MainActor
final class PrivateDataTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "private-data-\(UUID())")
        try FileManager.default.createDirectory(at: folder.appending(path: "Nostr"), withIntermediateDirectories: true)
        for name in ["bootstrap.json", "recovery.sqlite", "library.json", "Quick note.md", "Nostr/identities.json"] {
            try Data("synthetic".utf8).write(to: folder.appending(path: name))
        }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func testErasingKeepsNostrUnlessAsked() throws {
        var deleted: [String] = []
        let data = PrivateData(folder: folder, recoveryService: "recovery", versionsService: "versions", nostrService: "nostr", deleteKeys: { deleted.append($0) })
        try data.erase(includingNostr: false)
        XCTAssertEqual(deleted, ["recovery", "versions"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Nostr"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "Nostr/identities.json").path))
        try data.erase(includingNostr: true)
        XCTAssertEqual(deleted, ["recovery", "versions", "recovery", "versions", "nostr"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try data.erase(includingNostr: true)
    }

    /// A Keychain that refuses must not keep the files, nor be passed over in silence.
    func testOneFailureDoesNotStopTheRest() throws {
        struct Refused: Error {}
        let data = PrivateData(folder: folder, recoveryService: "recovery", nostrService: "nostr", deleteKeys: { _ in throw Refused() })
        XCTAssertThrowsError(try data.erase(includingNostr: true)) { XCTAssertTrue($0 is Refused) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testHelpIsCompleteAndSearchable() {
        for topic in HelpTopic.allCases {
            XCTAssertFalse(topic.text.isEmpty)
            XCTAssertNotNil(NSImage(systemSymbolName: topic.symbol, accessibilityDescription: nil), topic.symbol)
        }
        XCTAssertTrue(HelpTopic.identity.matches("nsec"))
        XCTAssertTrue(HelpTopic.focus.matches("force quit"))
        XCTAssertFalse(HelpTopic.sound.matches("nsec"))
    }
}
