import Foundation
import XCTest
@testable import WriterNostr

/// Stands in for the Mac's two Keychains. No test ever touches the real ones.
private final class PretendKeychain: KeychainCalls, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [KeychainPlace: [String: [UInt8]]] = [:]
    private var entitled: Bool
    private var problem: NostrKeyAccessError?

    init(entitled: Bool) { self.entitled = entitled }
    func resign(entitled: Bool) { lock.withLock { self.entitled = entitled } }
    func fail(_ error: NostrKeyAccessError?) { lock.withLock { problem = error } }
    func item(_ account: String, _ place: KeychainPlace) -> [UInt8]? { lock.withLock { items[place]?[account] } }

    private func enter(_ place: KeychainPlace) throws {
        if place == .protected, !entitled { throw KeychainProblem.unentitled }
        if let problem { throw KeychainProblem.access(problem) }
    }
    func read(_ account: String, from place: KeychainPlace) throws -> [UInt8] {
        try lock.withLock {
            try enter(place)
            guard let key = items[place]?[account] else { throw KeychainProblem.access(.missing) }
            return key
        }
    }
    func add(_ key: [UInt8], _ account: String, to place: KeychainPlace) throws {
        try lock.withLock {
            try enter(place)
            guard items[place]?[account] == nil else { throw KeychainProblem.duplicate }
            items[place, default: [:]][account] = key
        }
    }
    func delete(_ account: String, from place: KeychainPlace) throws {
        try lock.withLock {
            try enter(place)
            guard items[place]?.removeValue(forKey: account) != nil else { throw KeychainProblem.access(.missing) }
        }
    }
}

final class KeychainKeyStoreTests: XCTestCase {
    private let key = [UInt8](repeating: 7, count: 32)

    func testAKeyOutlivesANewSignature() throws {
        let keychain = PretendKeychain(entitled: false), store = KeychainKeyStore(calls: keychain)
        try store.save(key, account: "me")
        XCTAssertEqual(try store.read(account: "me"), key)
        XCTAssertEqual(keychain.item("me", .login), key)
        keychain.resign(entitled: true)
        XCTAssertEqual(try store.read(account: "me"), key)
        XCTAssertEqual(keychain.item("me", .protected), key)
        XCTAssertEqual(keychain.item("me", .login), key, "the old copy stays for older builds")
        try store.save(key, account: "me")
        XCTAssertThrowsError(try store.save([UInt8](repeating: 8, count: 32), account: "me")) { XCTAssertEqual($0 as? NostrKeyAccessError, .corrupt) }
        try store.remove(account: "me")
        XCTAssertNil(keychain.item("me", .protected)); XCTAssertNil(keychain.item("me", .login))
        XCTAssertThrowsError(try store.read(account: "me")) { XCTAssertEqual($0 as? NostrKeyAccessError, .missing) }
        XCTAssertNoThrow(try store.remove(account: "me"))
    }

    func testALockedKeychainIsNotAMissingKey() throws {
        for entitled in [true, false] {
            let keychain = PretendKeychain(entitled: entitled), store = KeychainKeyStore(calls: keychain)
            try store.save(key, account: "me")
            keychain.fail(.locked)
            XCTAssertThrowsError(try store.read(account: "me")) { XCTAssertEqual($0 as? NostrKeyAccessError, .locked) }
            XCTAssertThrowsError(try store.remove(account: "me")) { XCTAssertEqual($0 as? NostrKeyAccessError, .locked) }
        }
    }

    func testADamagedItemIsReported() throws {
        let keychain = PretendKeychain(entitled: true)
        try keychain.add([1, 2], "me", to: .protected)
        XCTAssertThrowsError(try KeychainKeyStore(calls: keychain).read(account: "me")) { XCTAssertEqual($0 as? NostrKeyAccessError, .corrupt) }
    }
}
