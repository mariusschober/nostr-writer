import Foundation
import XCTest
@testable import WriterFoundation

final class NativeTextTests: XCTestCase {
    func testEveryKindOfTextKeepsItsExactBytes() {
        let samples = ["", "a", "Grüße, Cafe\u{301}\r\n", "日本語 한국어 हिन्दी", "👩🏽‍💻🇨🇦", "first\u{0}last\u{2028}", "مرحبا שלום", "a\u{FEFF}b",
                       "\u{FEFF}", "\u{FEFF}first", "\u{FEFF}\u{FEFF}twice",
                       String(repeating: "A line with ümlauts and 👍.\n", count: 5_000)]
        for sample in samples {
            let units = Array(sample.utf16)
            XCTAssertEqual(units.withUnsafeBufferPointer(NativeText.utf8), Data(sample.utf8), String(sample.prefix(20)))
        }
        // The way the page's own text takes.
        XCTAssertEqual(NativeText.utf8(of: NSMutableAttributedString(string: "Grüße 👍").mutableString), Data("Grüße 👍".utf8))
    }

    func testBrokenCharactersBecomeTheReplacementCharacter() {
        for units: [unichar] in [[0xD83D], [0x61, 0xD83D, 0x62], [0xDC4D, 0x61], [0x61, 0xD83D], [0xFFFE, 0x61], [0xFEFF, 0xFFFE, 0x61], [0xFEFF, 0xD83D]] {
            XCTAssertEqual(units.withUnsafeBufferPointer(NativeText.utf8), Data(String(decoding: units, as: UTF16.self).utf8), "\(units)")
        }
    }
}
