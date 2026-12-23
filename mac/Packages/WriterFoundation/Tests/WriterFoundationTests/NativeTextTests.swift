import Foundation
import WriterFoundation
import XCTest

final class NativeTextTests: XCTestCase {
    func testEveryKindOfTextKeepsItsExactBytes() {
        let samples = ["", "a", "Grüße, Cafe\u{301}\r\n", "日本語 한국어 हिन्दी", "👩🏽‍💻🇨🇦", "\u{FEFF}first\u{0}last\u{2028}", "مرحبا שלום",
                       String(repeating: "A line with ümlauts and 👍.\n", count: 5_000)]
        for sample in samples { XCTAssertEqual(NativeText.utf8(of: NSString(string: sample)), Data(sample.utf8), String(sample.prefix(20))) }
    }

    func testHalfASurrogatePairBecomesTheReplacementCharacter() {
        for units: [unichar] in [[0xD83D], [0x61, 0xD83D, 0x62], [0xDC4D, 0x61], [0x61, 0xD83D]] {
            let text = units.withUnsafeBufferPointer { NSString(characters: $0.baseAddress!, length: $0.count) }
            XCTAssertEqual(NativeText.utf8(of: text), Data(String(decoding: units, as: UTF16.self).utf8))
        }
    }
}
