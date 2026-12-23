import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class RelaySettingsTests: XCTestCase {
    func testTypedAddressesAreNormalizedAndUnsafeOnesRefused() throws {
        XCTAssertEqual(try RelaySettings.normalized(" Nos.Lol/ "), "wss://nos.lol")
        XCTAssertEqual(try RelaySettings.normalized("wss://a.example/Path?Q=1"), "wss://a.example/Path?Q=1")
        for bad in ["", "ws://a.example", "https://a.example", "wss://me:pw@a.example"] { XCTAssertThrowsError(try RelaySettings.normalized(bad), bad) }
    }

    func testLoginIsSignedOnlyForAllowedRelaysAndTheRightIdentity() async throws {
        let harness = try Harness()
        let one = try await harness.vault.add(.generate(), label: ""), two = try await harness.vault.add(.generate(), label: "")
        let store = try RelaySettingsStore(folder: harness.folder)
        var settings = RelaySettings()
        settings.loginRelays = [harness.urls[0].description]
        try await store.save(settings, for: one.id)
        let make = store.authenticator(vault: harness.vault)
        let allowed = await make(one.id)(harness.urls[0], "c")
        XCTAssertEqual(allowed?.author.hex, one.publicKeyHex)
        XCTAssertEqual(allowed?.kind, 22242)
        let otherRelay = await make(one.id)(harness.urls[1], "c"), otherIdentity = await make(two.id)(harness.urls[0], "c")
        XCTAssertNil(otherRelay)
        XCTAssertNil(otherIdentity)
        let reopened = try await RelaySettingsStore(folder: harness.folder).settings(for: one.id)
        XCTAssertEqual(reopened, settings)
    }

    func testAnUntitledDocumentKeepsItsArticleAfterTheFirstSave() async throws {
        let harness = try Harness(relays: ["one"]), old = DocumentID(), new = DocumentID()
        let identity = try await harness.vault.add(.generate(), label: "")
        let first = try await harness.publisher.publishArticle(source("x", id: old), location: nil, metadata: .init(title: "x"), relays: harness.urls, identityID: identity.id)
        try await harness.publisher.documentWasSaved(old.rawValue, as: new.rawValue, location: "file:///x.md")
        let second = try await harness.publisher.publishArticle(source("y", id: new), location: "file:///x.md", metadata: .init(title: "x"), relays: harness.urls, identityID: identity.id)
        XCTAssertEqual(first.identifier, second.identifier)
    }

    func testProfileNames() throws {
        let key = NostrSecretKey.generate()
        let old = try note(#"{"name":"old"}"#, key, kind: 0, createdAt: 1), new = try note(#"{"name":"n","display_name":" Ada\u0007 "}"#, key, kind: 0, createdAt: 2)
        XCTAssertEqual(NostrProfile.name(in: [new, old]), "Ada")
        XCTAssertNil(NostrProfile.name(in: [try note("nonsense", key, kind: 0)]))
    }
}
