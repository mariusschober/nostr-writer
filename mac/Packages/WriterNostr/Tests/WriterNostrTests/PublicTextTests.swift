import XCTest
@testable import WriterNostr

final class PublicTextTests: XCTestCase {
    func testAHeadingThatRepeatsTheTitleGoesOnce() {
        for (source, expected) in [
            ("# On bees\n\nThey hum.\n", "They hum.\n"),
            ("\n\n# On bees #\n\n\nThey hum.", "They hum."),
            ("# On bees\r\n\r\nThey hum.\r\n", "They hum.\r\n"),
            ("On bees\n===\n\nThey hum.", "They hum."),
            ("On bees\r\n=\r\nThey hum.", "They hum."),
            ("\u{FEFF}# On bees\nThey hum.", "They hum."),
            ("# On *bees*\n\n    code stays\n", "    code stays\n"),
            ("# On bees", ""),
        ] { XCTAssertEqual(PublicText.make(source: source, title: " On bees "), expected, source.debugDescription) }
    }

    func testEverythingElseGoesOutAsWritten() {
        for source in ["They hum.", "", "\n\nThey hum.\n", "## On bees\n\nText", "# On wasps\n\nText", "On bees\n\nText", "On bees\n---\n\nText",
                       "    # On bees\n\nText", "#On bees\n\nText", "Text\n\n# On bees\n", "# On bees#\n\nText"] {
            XCTAssertEqual(PublicText.make(source: source, title: "On bees"), source, source.debugDescription)
        }
        XCTAssertEqual(PublicText.make(source: "# \n\nText", title: ""), "# \n\nText")
        XCTAssertEqual(PublicText.make(source: "# C#\nText", title: "C#"), "Text")
    }
}
