import Foundation
import XCTest
@testable import WriterNostr

/// Thousands of damaged messages, the same on every run. A relay can send
/// anything; nothing may crash, and no altered event or secret may be accepted.
final class DamagedInputTests: XCTestCase {
    private var state: UInt64 = 20_261_223

    /// SplitMix64, so a failure can be repeated.
    private func dice(_ sides: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) % UInt64(max(1, sides)))
    }

    private func damage(_ text: String) -> String {
        var bytes = Array(text.utf8)
        for _ in 0..<(1 + dice(3)) {
            let place = dice(bytes.count)
            switch dice(4) {
            case 0: bytes.remove(at: place)
            case 1: bytes.insert(UInt8(dice(256)), at: place)
            case 2: bytes[place] = Array("\"[]{},:\\0e".utf8)[dice(10)]
            default: bytes[place] ^= UInt8(1 << dice(7))
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func testDamagedEventsAreNeverAcceptedAsSomethingElse() throws {
        let key = NostrSecretKey.generate()
        let event = try UnsignedEvent(author: key.publicKey, createdAt: 1_700_000_000, kind: 30023, tags: [["d", "a"], ["title", "Tïtle"]], content: "Synthetic \"text\" 👩‍💻\n").signed(with: key)
        for round in 0..<4_000 {
            let text = damage(event.json)
            if let accepted = try? NostrEvent(verifying: text) { XCTAssertEqual(accepted, event, "round \(round)") }
            _ = RelayMessage(damage("[\"EVENT\",\"sub\",\(event.json)]"))
            _ = RelayMessage(damage("[\"OK\",\"\(event.id)\",true,\"duplicate: \"]"))
        }
        for depth in [10, 1_000, 200_000] { _ = RelayMessage(String(repeating: "[", count: depth)) }
    }

    func testDamagedKeysLinksAndCiphertextsAreRefused() throws {
        let key = NostrSecretKey.generate()
        let secret = "Synthetic draft"
        let payload = try NIP44.encryptToSelf(secret, with: key)
        for round in 0..<1_500 {
            let link = damage(key.publicKey.npub)
            // Capital letters are the same address, so compare in small ones.
            if link.lowercased() != key.publicKey.npub { XCTAssertThrowsError(try NIP19.decode(link), "round \(round)") }
            let changed = damage(payload)
            if changed != payload { XCTAssertThrowsError(try NIP44.decryptFromSelf(changed, with: key), "round \(round)") }
        }
    }
}
