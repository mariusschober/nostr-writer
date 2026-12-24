import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class PublishingTests: XCTestCase {
    private func text(_ content: String, title: String = "On light", _ change: (inout PublicText.Side) -> Void = { _ in }) -> PublicText {
        var side = PublicText.Side(); side.title = title; change(&side)
        return PublicText.make(source: content, side: side)
    }
    private func article(_ content: String, _ key: NostrSecretKey, at identifier: String, title: String = "T", createdAt: Int64 = 1000, publishedAt: Int64? = nil) throws -> NostrEvent {
        try UnsignedEvent(author: key.publicKey, createdAt: createdAt, kind: 30023,
                          tags: [["d", identifier], ["title", title]] + (publishedAt.map { [["published_at", String($0)]] } ?? []), content: content).signed(with: key)
    }
    private func settled(_ harness: Harness, _ id: UUID) async throws -> OutboxItem {
        try await eventually("delivery settled") { await harness.publisher.item(id)?.isSettled == true }
        let item = await harness.publisher.item(id)
        return try XCTUnwrap(item)
    }

    // MARK: Addresses

    func testAnAddressCanBeRead() {
        for (title, address) in [("On paying attention", "on-paying-attention"), ("Über das Hören", "ueber-das-hoeren"), ("Straße & Gäßchen", "strasse-gaesschen"), ("  C'est l’été! ", "cest-lete"),
                                 ("“Quoted” — and… more", "quoted-and-more"), ("2026: a year", "2026-a-year"), ("👩‍👩‍👧", ""), ("", ""), ("Ærø", "aeroe"), ("naïve façade", "naive-facade")] {
            XCTAssertEqual(ArticleAddress.readable(title), address, title)
        }
        let long = ArticleAddress.readable(String(repeating: "word ", count: 40))
        XCTAssertLessThanOrEqual(long.count, 60); XCTAssertTrue(long.hasSuffix("word"))
        XCTAssertEqual(ArticleAddress.readable(String(repeating: "x", count: 90)).count, 60)
    }

    func testANewArticleNeverTakesTheAddressOfAnother() async throws {
        let harness = try Harness(), key = NostrSecretKey.generate()
        let places = ArticlePlaces(pool: harness.pool, identityID: nil, author: key.publicKey, relays: harness.urls, patience: .milliseconds(300))
        let free = await places.address(for: "On light")
        XCTAssertEqual(free, .free("on-light"))
        let there = try article("Old words.", key, at: "on-light", createdAt: 500)
        await harness.relay(1).store(there)
        await harness.relay(0).store(try article("Somebody else.", .generate(), at: "on-light", createdAt: 900))
        let taken = await places.address(for: "On light")
        XCTAssertEqual(taken, .taken("on-light", FoundArticle(there)))
        await harness.relay(0).store(try article("Two.", key, at: "on-light-2"))
        let second = await places.address(for: "On light", asNew: true)
        XCTAssertEqual(second, .free("on-light-3"))
        let known = await places.address(for: "On dark", known: ["on-dark"])
        XCTAssertEqual(known, .taken("on-dark", nil))
        let nameless = await places.address(for: "👩‍👩‍👧")
        guard case .free(let name) = nameless else { return XCTFail() }
        XCTAssertEqual(name.count, 11)
    }

    func testSilenceGivesAnAddressNobodyCanHave() async throws {
        let harness = try Harness(), key = NostrSecretKey.generate()
        for index in 0...1 { await harness.relay(index).set { $0.ignoresEndOfStored = true } }
        let places = ArticlePlaces(pool: harness.pool, identityID: nil, author: key.publicKey, relays: harness.urls, patience: .milliseconds(100))
        let start = ContinuousClock.now
        let one = await places.address(for: "On light"), two = await places.address(for: "On light", asNew: true)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        for choice in [one, two] {
            guard case .free(let name) = choice else { return XCTFail() }
            XCTAssertTrue(name.hasPrefix("on-light-")); XCTAssertEqual(name.count, 13)
        }
        XCTAssertNotEqual(one, two)
    }

    func testEveryRelayAnswersForItself() async throws {
        let harness = try Harness(relays: ["new", "old", "none", "silent"]), key = NostrSecretKey.generate()
        let older = try article("Old.", key, at: "a", createdAt: 100), newer = try article("New.", key, at: "a", createdAt: 200, publishedAt: 50)
        await harness.relay(0).store(older); await harness.relay(0).store(newer); await harness.relay(1).store(older)
        await harness.relay(3).set { $0.refusesConnections = true }
        let look = await ArticlePlaces(pool: harness.pool, identityID: nil, author: key.publicKey, relays: harness.urls, patience: .milliseconds(400)).look(at: "a")
        XCTAssertEqual(look.answers.map(\.relay), harness.urls)
        XCTAssertEqual(look.answers[0].answer, .found(try XCTUnwrap(FoundArticle(newer)))); XCTAssertEqual(look.answers[1].answer, .found(try XCTUnwrap(FoundArticle(older))))
        XCTAssertEqual(look.answers[2].answer, .nothing)
        guard case .silent = look.answers[3].answer else { return XCTFail() }
        XCTAssertEqual(look.newest?.content, "New."); XCTAssertEqual(look.newest?.publishedAt, 50); XCTAssertFalse(look.nobodyAnswered)
    }

    func testATextWithoutARecordFindsItsArticle() async throws {
        let harness = try Harness(), key = NostrSecretKey.generate()
        let bees = "They hum. They dance. They never stop. Then it rains.", old = String(repeating: "ab", count: 16)
        await harness.relay(0).store(try article(bees, key, at: old)); await harness.relay(1).store(try article("Nothing here. Nor there.", key, at: "b"))
        await harness.relay(1).store(try article("", key, at: "gone", createdAt: 3000))
        let own = await ArticlePlaces(pool: harness.pool, identityID: nil, author: key.publicKey, relays: harness.urls).own()
        XCTAssertEqual(Set(own.articles.map(\.identifier)), [old, "b"]); XCTAssertTrue(own.isComplete)
        XCTAssertEqual(ArticlePlaces.likely("They hum. They sing. They never stop. A new end.", among: own.articles)?.identifier, old)
        XCTAssertNil(ArticlePlaces.likely("They hum. All else is new. So it is. Quite.", among: own.articles))
        XCTAssertNil(ArticlePlaces.likely("", among: own.articles))
    }

    // MARK: Going out

    func testAnArticleGoesOutComesBackAndIsRevisedOnAnotherMac() async throws {
        let harness = try Harness(), key = NostrSecretKey.generate()
        for index in 0...1 { await harness.relay(index).set { $0.replaces = true } }
        let me = try await harness.vault.add(key, label: "")
        let source = try source("# On light\n\nWords about #light.\n")
        let first = try await harness.publisher.publish(PublicText.make(source: source.string), of: source, location: nil, to: harness.urls, as: me.id, at: .init(identifier: "on-light"), now: 1000)
        let one = try await settled(harness, first.id)
        XCTAssertEqual(one.arrived, 2)
        let event = try XCTUnwrap(one.event)
        XCTAssertEqual(event.content, "Words about #light.\n")
        XCTAssertEqual(event.tags, [["d", "on-light"], ["title", "On light"], ["published_at", "1000"], ["t", "light"]])

        var note = ArticleNote()
        note.remember(.init(author: key.publicKey.hex, identifier: "on-light", publishedAt: 1000, createdAt: event.createdAt, event: event.id.hex, relays: harness.urls.map(\.description), title: "On light"))
        let there = try XCTUnwrap(ArticleNote(note.text)?.article(of: key.publicKey.hex))
        XCTAssertEqual(try NIP19.decode(XCTUnwrap(there.link)), .address(identifier: "on-light", relays: harness.urls.map(\.description), author: key.publicKey, kind: 30023))

        // The other Mac knows only the note.
        let folder = try harness.folder.folder("other"), vault = try NostrIdentityVault(folder: folder, keys: MemoryKeyStore())
        let pool = RelayPool(transport: FakeTransport(relays: harness.relays), timing: .fast), publisher = try NostrPublisher(folder: folder, vault: vault, pool: pool)
        let you = try await vault.add(key, label: "")
        let look = await ArticlePlaces(pool: pool, identityID: you.id, author: key.publicKey, relays: harness.urls).look(at: there.identifier)
        let words = try WriterNostrTests.source("Other words.")
        let second = try await publisher.publish(text("Other words."), of: words, location: nil, to: harness.urls, as: you.id,
                                                 at: .init(identifier: there.identifier, publishedAt: there.publishedAt, after: look.newest?.createdAt), now: 900)
        try await eventually("arrived") { await publisher.item(second.id)?.arrived == 2 }
        for index in 0...1 {
            let stored = await harness.relay(index).stored.values.map { $0 }
            XCTAssertEqual(stored.map(\.content), ["Other words."]); XCTAssertEqual(stored.first?.createdAt, 1001); XCTAssertEqual(stored.first?.unsigned.uniqueTag("published_at"), "1000")
        }
        await pool.closeAll()
    }

    func testOnlyWhatComesBackCounts() async throws {
        let harness = try Harness(relays: ["good", "forgets", "large"])
        let me = try await harness.vault.add(.generate(), label: "")
        await harness.relay(1).set { $0.forgets = true }
        await harness.relay(2).set { $0.fallback = .reject("invalid: event too large") }
        let id = try await harness.publisher.publish(text("Words."), of: source("Words."), location: nil, to: harness.urls, as: me.id, at: .init(identifier: "a")).id
        let item = try await settled(harness, id)
        XCTAssertEqual(item.accepted, 2); XCTAssertEqual(item.arrived, 1)
        XCTAssertEqual(item.deliveries.map(\.readBack), [.returned, .absent, nil])
        XCTAssertEqual(RelayReason(item.deliveries[2].message), .tooLarge)
        await harness.relay(1).set { $0.forgets = false }
        await harness.relay(1).store(try XCTUnwrap(item.event))
        await harness.publisher.readBackAgain(id)
        let again = await harness.publisher.item(id)
        XCTAssertEqual(again?.arrived, 2)
    }

    func testNothingGoesOutBeforeItIsReady() async throws {
        let harness = try Harness(), me = try await harness.vault.add(.generate(), label: "")
        for words in ["![a](b.png)", NIP19.nsec([UInt8](repeating: 9, count: 32))] {
            do {
                _ = try await harness.publisher.publish(text(words), of: source(words), location: nil, to: harness.urls, as: me.id, at: .init(identifier: "a"))
                XCTFail(words)
            } catch { XCTAssertEqual(error as? PublishError, .notReady) }
        }
        let all = await harness.publisher.all
        XCTAssertTrue(all.isEmpty)
    }

    func testTakingDownAndSaying() async throws {
        let harness = try Harness(relays: ["one"]), key = NostrSecretKey.generate(), me = try await harness.vault.add(key, label: "")
        let there = ArticleNote.Published(author: key.publicKey.hex, identifier: "a", publishedAt: 1, createdAt: 5, event: String(repeating: "ab", count: 32), relays: [], title: "T")
        let gone = try await settled(harness, harness.publisher.takeDown(there, relays: harness.urls, as: me.id).id)
        XCTAssertEqual(gone.event?.kind, 5)
        XCTAssertEqual(gone.event?.tags, [["a", "30023:\(key.publicKey.hex):a"], ["e", there.event], ["k", "30023"]])
        let said = try await settled(harness, harness.publisher.say(.note("Hum #bees"), to: harness.urls, as: me.id).id)
        XCTAssertEqual(said.event?.tags, [["t", "bees"]]); XCTAssertEqual(said.event?.kind, 1); XCTAssertEqual(said.arrived, 1)
        let other = ArticleNote.Published(author: NostrSecretKey.generate().publicKey.hex, identifier: "a", publishedAt: 1, createdAt: 5, event: there.event, relays: [], title: "T")
        do { _ = try await harness.publisher.takeDown(other, relays: harness.urls, as: me.id); XCTFail() } catch {}
    }

    func testReasonsInPlainWords() {
        for (message, reason) in [("invalid: event too large", .tooLarge), ("auth-required: log in", .login), ("restricted: pay for access", .strangers), ("blocked: payment required", .payment),
                                  ("rate-limited: slow down", .tooMany), ("blocked: pubkey not in web of trust", .strangers), ("blocked: no", .other("no")), ("", .other("")), ("error:", .other("error:"))] as [(String, RelayReason)] {
            XCTAssertEqual(RelayReason(message), reason, message)
        }
        XCTAssertEqual(RelayReason("blocked: no").sentence("nos.lol"), "nos.lol did not take it: “no”.")
    }

    func testTheNoteOfAnotherVersionStaysReadable() {
        XCTAssertEqual(ArticleNote("{\"summary\":\"S\",\"later\":1}")?.summary, "S")
        XCTAssertNil(ArticleNote("no"))
        var note = ArticleNote(); note.people = ["tomas": .init(key: "k")]; note.leftOut = ["wss://a.b"]
        XCTAssertEqual(ArticleNote(note.text), note)
    }

    // MARK: Pictures

    private final class Web: WebFetching, @unchecked Sendable {
        let answer: @Sendable (WebRequest) throws -> WebAnswer
        private let lock = NSLock()
        private var asked: [WebRequest] = []
        var requests: [WebRequest] { lock.withLock { asked } }
        init(_ answer: @escaping @Sendable (WebRequest) throws -> WebAnswer) { self.answer = answer }
        func send(_ request: WebRequest) async throws -> WebAnswer { lock.withLock { asked.append(request) }; return try answer(request) }
    }

    func testAPictureCountsOnlyOnceItCameBackTheSame() async throws {
        let key = NostrSecretKey.generate(), picture = Data("picture".utf8), digest = Hex.encode(Digests.sha256(picture))
        func send(_ web: Web, _ servers: [String] = ["https://one.example", "two.example"]) async throws -> (address: String, digest: String, copies: Int) {
            try await PictureServers(web: web).send(picture, type: "image/png", to: servers, author: key.publicKey, now: 1000) { try $0.signed(with: key) }
        }
        @Sendable func answer(_ host: String, _ digest: String, scheme: String = "https") -> WebAnswer { .init(status: 201, body: Data("{\"url\":\"\(scheme)://\(host)/\(digest).png\",\"sha256\":\"\(digest)\"}".utf8)) }
        let good = Web { $0.method == "PUT" ? answer($0.url.host()!, digest) : .init(status: 200, body: picture) }
        let sent = try await send(good)
        XCTAssertEqual(sent.address, "https://one.example/\(digest).png"); XCTAssertEqual(sent.copies, 2); XCTAssertEqual(sent.digest, digest)
        let put = try XCTUnwrap(good.requests.first)
        XCTAssertEqual(put.url.absoluteString, "https://one.example/upload"); XCTAssertEqual(put.headers["X-SHA-256"], digest)
        let header = try XCTUnwrap(put.headers["Authorization"])
        XCTAssertTrue(header.hasPrefix("Nostr ")); XCTAssertFalse(header.contains { "+/=".contains($0) })
        var base = header.dropFirst(6).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        let login = try NostrEvent(verifying: String(decoding: XCTUnwrap(Data(base64Encoded: base)), as: UTF8.self))
        XCTAssertEqual(login.kind, 24242); XCTAssertEqual(login.tags, [["t", "upload"], ["x", digest], ["expiration", "1300"], ["server", "one.example"], ["server", "two.example"]])

        let second = try await send(Web { $0.url.host() == "one.example" ? .init(status: 413, body: Data()) : $0.method == "PUT" ? answer("two.example", digest) : .init(status: 200, body: picture) })
        XCTAssertTrue(second.address.hasPrefix("https://two.example/")); XCTAssertEqual(second.copies, 1)

        func fails(_ web: Web, _ servers: [String] = ["https://one.example"]) async -> PictureServers.Problem? { do { _ = try await send(web, servers); return nil } catch { return error as? PictureServers.Problem } }
        let other = await fails(Web { _ in answer("one.example", String(repeating: "0", count: 64)) }); XCTAssertEqual(other, .otherPicture)
        let plain = await fails(Web { _ in answer("one.example", digest, scheme: "http") }); XCTAssertEqual(plain, .notSecure)
        let changed = await fails(Web { $0.method == "PUT" ? answer("one.example", digest) : .init(status: 200, body: Data("other".utf8)) }); XCTAssertEqual(changed, .otherPicture)
        let refused = await fails(Web { _ in .init(status: 401, body: Data()) }); XCTAssertEqual(refused, .refused(401))
        let away = await fails(Web { _ in throw RelayTransportError.closed }); XCTAssertEqual(away, .unreachable)
        let none = await fails(good, ["http://plain.example", "nonsense"]); XCTAssertEqual(none, .noServer)
        let list = try note("", key, kind: 10063, tags: [["server", "https://One.example/"], ["server", "http://no.example"], ["server", "https://one.example"], ["server", "https://two.example:8443/x"]])
        XCTAssertEqual(PictureServers.servers(in: [list]), ["https://one.example", "https://two.example:8443"])
    }

    // MARK: People

    func testFindingPeople() async throws {
        let me = NostrSecretKey.generate(), tomas = NostrSecretKey.generate(), ines = NostrSecretKey.generate()
        let follows = try note("", me, kind: 3, tags: [["p", tomas.publicKey.hex, "wss://r.example"], ["p", "bad"], ["p", ines.publicKey.hex, "", "Ines K"], ["p", tomas.publicKey.hex]])
        var people = People.followed(in: [follows])
        XCTAssertEqual(people.map(\.key), [tomas.publicKey, ines.publicKey]); XCTAssertEqual(people[0].relay, "wss://r.example"); XCTAssertEqual(people[1].name, "Ines K")
        let names = People.names(in: [try note("{\"name\":\"tf\",\"display_name\":\"Tomás Ferreira\",\"nip05\":\"tomas@example.com\"}", tomas, kind: 0, createdAt: 2), try note("{\"name\":\"old\"}", tomas, kind: 0, createdAt: 1)])
        people[0].name = names[tomas.publicKey]?.name; people[0].address = names[tomas.publicKey]?.address
        XCTAssertEqual(People.matches("@tomas", in: people).map(\.key), [tomas.publicKey]); XCTAssertEqual(People.matches("ferr", in: people).count, 1); XCTAssertEqual(People.matches("zz", in: people), [])
        XCTAssertEqual(People.person(from: tomas.publicKey.npub)?.key, tomas.publicKey.hex); XCTAssertNil(People.person(from: "tomas"))

        let hex = tomas.publicKey.hex
        let web = Web { request in
            XCTAssertEqual(request.url.absoluteString, "https://example.com/.well-known/nostr.json?name=tomas")
            return .init(status: 200, body: Data("{\"names\":{\"tomas\":\"\(hex)\"},\"relays\":{\"\(hex)\":[\"wss://r.example\"]}}".utf8))
        }
        let found = await People.find(address: "Tomas@example.com", web: web)
        XCTAssertEqual(found, .init(key: hex, relay: "wss://r.example", name: "tomas"))
        for address in ["tomas", "a b@example.com", "x@y", "tomas@example.com/evil", "t@example.com?x"] { let none = await People.find(address: address, web: web); XCTAssertNil(none, address) }
    }

    // MARK: Readers

    func testWordsOfReadersAreDataAndNothingElse() async throws {
        let harness = try Harness(relays: ["one"]), author = NostrSecretKey.generate(), reader = NostrSecretKey.generate()
        let there = ArticleNote.Published(author: author.publicKey.hex, identifier: "a", publishedAt: 1, createdAt: 5, event: String(repeating: "ab", count: 32), relays: [], title: "T")
        let relay = harness.relay(0)
        let mark = try note("A page is\u{202E} too big\u{200B}", reader, kind: 9802, createdAt: 1, tags: [["a", there.address]])
        let comment = try note("“A page is too big” I think so too.", reader, kind: 1111, createdAt: 2, tags: [["A", there.address], ["K", "30023"], ["a", there.address], ["e", there.event], ["k", "30023"]])
        for event in [mark, comment,
                      try note(String(repeating: "x", count: 1 << 20), reader, kind: 1111, createdAt: 3, tags: [["A", there.address], ["e", comment.id.hex], ["k", "1111"]]),
                      try note("Elsewhere", reader, kind: 9802, tags: [["a", there.address + "b"]]), try note("Not about it", reader, kind: 1111, tags: [["a", there.address]]),
                      try note("\u{200B}", reader, kind: 1111, tags: [["A", there.address]])] { await relay.store(event) }
        let forged = comment.json.replacingOccurrences(of: "I think so too", with: "I do not")
        await relay.set { $0.injected = [forged] }
        // Checking the event of a megabyte takes a debug build most of a second.
        var patient = RelayTiming.fast; patient.query = .seconds(20)
        let pool = RelayPool(transport: FakeTransport(relays: harness.relays), timing: patient)
        let words = await Readers(pool: pool, identityID: nil, relays: harness.urls).words(for: there)
        await pool.closeAll()
        XCTAssertEqual(words.map(\.kind), [.mark, .comment, .comment])
        guard words.count == 3 else { return }
        XCTAssertEqual(words[0].words, "A page is too big"); XCTAssertEqual(words[1].words, "A page is too big"); XCTAssertNil(words[1].answers)
        XCTAssertEqual(words[2].text.count, 2_000); XCTAssertEqual(words[2].answers, comment.id)
        XCTAssertEqual(Readers.tags(answering: words[1], in: there, relay: "wss://one.example").map(\.first), ["A", "K", "P", "e", "k", "p"])
        XCTAssertEqual(Readers.tags(answering: words[1], in: there, relay: nil)[4], ["k", "1111"])
    }

    func testWhereMarkedWordsStand() {
        let text = "She said “no”.\nA page is\ntoo big  to love."
        for (words, place) in [("A page is too big to love", "A page is\ntoo big  to love"), ("said \"no\"", "said “no”"), (" too big ", "too big"), ("not there", nil), ("", nil)] as [(String, String?)] {
            XCTAssertEqual(ReaderWord.place(of: words, in: text).map { (text as NSString).substring(with: $0) }, place, words)
        }
    }

    // MARK: What a picture tells

    func testAPictureLosesItsPlaceAndItsCamera() throws {
        for (type, code) in [
            ("jpeg", "/9j/4AAQSkZJRgABAQAAAQABAAD/4QDARXhpZgAATU0AKgAAAAgABAEPAAIAAAAKAAAAPgESAAMAAAABAAEAAIglAAQAAAABAAAASKQxAAIAAAAKAAAArgAAAABTZWNyZXRDYW0AAAQAAQACAAAAAk4AAAAAAgAFAAAAAwAAAH4AAwACAAAAAlcAAAAABAAFAAAAAwAAAJYAAAAAAAAAHAAAAAEAAAAHAAAAAQAAACEAAAABAAAADwAAAAEAAAAZAAAAAQAAAAAAAAABU0VSSUFMMTIzAP/iAlxJQ0NfUFJPRklMRQABAQAAAkxsY21zBEAAAG1udHJSR0IgWFlaIAfqAAwAGAACACgAFmFjc3BBUFBMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD21gABAAAAANMtbGNtcwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAC2Rlc2MAAAEIAAAANmNwcnQAAAFAAAAATHd0cHQAAAGMAAAAFGNoYWQAAAGgAAAALHJYWVoAAAHMAAAAFGJYWVoAAAHgAAAAFGdYWVoAAAH0AAAAFHJUUkMAAAIIAAAAIGdUUkMAAAIIAAAAIGJUUkMAAAIIAAAAIGNocm0AAAIoAAAAJG1sdWMAAAAAAAAAAQAAAAxlblVTAAAAGgAAABwAcwBSAEcAQgAgAGIAdQBpAGwAdAAtAGkAbgAAbWx1YwAAAAAAAAABAAAADGVuVVMAAAAwAAAAHABOAG8AIABjAG8AcAB5AHIAaQBnAGgAdAAsACAAdQBzAGUAIABmAHIAZQBlAGwAeVhZWiAAAAAAAAD21gABAAAAANMtc2YzMgAAAAAAAQxCAAAF3v//8yUAAAeTAAD9kP//+6H///2iAAAD3AAAwG5YWVogAAAAAAAAb6AAADj1AAADkFhZWiAAAAAAAAAknwAAD4QAALbDWFlaIAAAAAAAAGKXAAC3hwAAGNlwYXJhAAAAAAADAAAAAmZmAADypwAADVkAABPQAAAKW2Nocm0AAAAAAAMAAAAAo9cAAFR7AABMzQAAmZoAACZmAAAPXP/+ABBTZWNyZXRDYW0gbm90Zf/bAEMADQkKCwoIDQsKCw4ODQ8TIBUTEhITJxweFyAuKTEwLiktLDM6Sj4zNkY3LC1AV0FGTE5SU1IyPlphWlBgSlFST//bAEMBDg4OExETJhUVJk81LTVPT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT//CABEIABAAGAMBIgACEQEDEQH/xAAWAAEBAQAAAAAAAAAAAAAAAAAEBQD/xAAWAQEBAQAAAAAAAAAAAAAAAAADAQX/2gAMAwEAAhADEAAAAYiXLE52s66X/8QAGBAAAwEBAAAAAAAAAAAAAAAAAAEDAhH/2gAIAQEAAQUCUxTFIzMzMWOH/8QAGREAAgMBAAAAAAAAAAAAAAAAAAQBAgMR/9oACAEDAQE/AcmSjM8P/8QAGREBAAIDAAAAAAAAAAAAAAAAAQACAxES/9oACAECAQE/AavUXEOln//EABQQAQAAAAAAAAAAAAAAAAAAACD/2gAIAQEABj8CX//EABgQAQEAAwAAAAAAAAAAAAAAAABhASFB/9oACAEBAAE/IZJpIIsPG3//2gAMAwEAAgADAAAAEKMf/8QAGBEAAgMAAAAAAAAAAAAAAAAAAAERIUH/2gAIAQMBAT8Qi0Yof//EABgRAAIDAAAAAAAAAAAAAAAAAAABMXGx/9oACAECAQE/EDzpU3iP/8QAGBABAQEBAQAAAAAAAAAAAAAAADEBIVH/2gAIAQEAAT8QmSJEyZoZnXh//9n/2FNlY3JldENhbSBwcmV2aWV3/9k="),
            ("png", "iVBORw0KGgoAAAANSUhEUgAAABgAAAAQCAIAAACDRijCAAAAEHRFWHRBdXRob3IAU2VjcmV0Q2FtIBudbgAAABFpVFh0WE1MAAAAAABTZWNyZXRDYW01FglWAAAAuGVYSWZNTQAqAAAACAAEAQ8AAgAAAAoAAAA+ARIAAwAAAAEAAQAAiCUABAAAAAEAAABIpDEAAgAAAAoAAACuAAAAAFNlY3JldENhbQAABAABAAIAAAACTgAAAAACAAUAAAADAAAAfgADAAIAAAACVwAAAAAEAAUAAAADAAAAlgAAAAAAAAAcAAAAAQAAAAcAAAABAAAAIQAAAAEAAAAPAAAAAQAAABkAAAABAAAAAAAAAAFTRVJJQUwxMjMApUDhtAAAAGNJREFUeJyt0rkOgCAQRdGH4i5SaPz/T7UjExGYxeQUb5pbjQOw/sEjAnB2KdQZ0VBv8Qp5tTw06HyGRoVSaJKqhGaRemjha4a4v80JbRzM0N7ED4WyGwii0JG50paGInHS8wHVWQqwOuZjBAAAAABJRU5ErkJggg=="),
            ("gif", "R0lGODlhGAAQAIYAAAAAADMAAGYAAJkAAMwAAP8AAAAzADMzAGYzAJkzAABmADNmAACZADOZAP+ZAADMADPMAMzMAAD/AJkAM8wAM/8AMwAzMzMzM2YzM5kzM8wzM/8zMwBmMzNmM2ZmM5lmMwCZMzOZM2aZMwDMMzPMM5nMM8zMM//MMzP/M8z/M2YzZpkzZswzZv8zZmZmZplmZsxmZjOZZmaZZpmZZjPMZmbMZszMZmb/Zv//Zplmmcxmmf9mmWaZmZmZmcyZmf+ZmTPMmWbMmZnMmcxmzJmZzMyZzP+ZzGbMzJnMzMzMzJn/zMyZ//+Z/5nM/8zM/5n//wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh/glTZWNyZXRDYW0ALAAAAAAYABAAAAj/AAEIDECQoICDBwcoVEigYcMCAwEUDCCAooABFxVOIDCAQsMKBkIeGHkAQ0kEGDBkUJkhgYaXL0EaOGDgwgGbKFEmwJAgQwYNP2FuCDnz5s2USH0qZZGBhdMWBhQcsLDApoeSHlJ+UJHhxQoWMJzCaKGgbIcFHdJ66ODBwwu3L17AkAsDho4dZRdwQIu2rQsPLuIKhpFDx10dZfemZdvhb+DAL3IUNqxjyA8GDBqAaBCiswwRMkLP6NFjtI8eRVIbwby5s+cYonmMJp269moGIUC4lgE7NI8ev4kUEZ56CZMHDB6QCEGCRogaNWQEEcJDCBIiSJIQceLEQYQHykeQPBhfg0aNIOitI1nPPUIEEyfAj4DQnIb5IOeDIDnCvol7E/A9IAEJI6BQ3w1AoKcEf0g84V8JKZhgAw4BAQAh+QQBAABKACwAAAAAGAAQAIYAAAAzAABmAACZAADMAAD/AAAAMwAzMwBmMwCZMwDMMwAAZgAzZgAAmQD/mQAAzACZzADMzAAA/wCZADPMADP/ADMAMzMzMzNmMzOZMzPMMzP/MzMAZjMzZjNmZjOZZjMzmTNmmTMAzDMzzDPMzDP/zDMz/zPM/zOZM2bMM2b/M2ZmZmaZZmbMZmYzmWZmmWaZmWYzzGZmzGbMzGZm/2aZZpnMZpn/ZplmmZmZmZnMmZlmzJmZzJlm/5n/ZsyZmczMmcz/mcyZzMzMzMxm/8zMmf//mf+ZzP/MzP+Z//8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAI/wBnnCBB4gSEI0mECCHCY0ePHTFoxBhhQsQICQ9KEIwQAckRhQp3iJQRo+SIkw9SkijB0eMQkCJHkhwx0WJKBxGKIAEi5IeQHDxy7MAh40WMFyNAJH3Q4EERI0CiAvmRgyoOGC+yvgDhAgSIBl8bBCkS9QeQHGhzvMCh1UUIr14byJWqQ0cOuzlgYMX6tmvcsD5sCLZRowYLFjWUsFCywsOKDh46MOCwoLKNG4NbGD7cuDHkDpIlL2CwAHOL0yxaHP7AwoPryJEZdFgwe0GKFC1us0CRgUUGDB8wYPCA4UCHAxcYGDCwQMXtFBo0ZJj+W7jwCwguHDhggLsBDRuiS02XTh1DBgTFtWs3YGH5BgriJ1AfgCEBBgQCEGw/EGC7AQAEVEDAgAoMYGACAiQowAUCBNDgAQBECEABAxIwgIUGGqhgggF02CEAAQAQEAA7"),
            ("webp", "UklGRjIBAABXRUJQVlA4WAoAAAAMAAAAFwAADwAAVlA4TDsAAAAvF8ADALkyRPQ/FuNf/+h/JA4jbSPVwft3fPDh4CgobhtJzS3vHn/5YgIS1wfB9ReQRmj8DYVZEwavCgBFWElGuAAAAE1NACoAAAAIAAQBDwACAAAACgAAAD4BEgADAAAAAQABAACIJQAEAAAAAQAAAEikMQACAAAACgAAAK4AAAAAU2VjcmV0Q2FtAAAEAAEAAgAAAAJOAAAAAAIABQAAAAMAAAB+AAMAAgAAAAJXAAAAAAQABQAAAAMAAACWAAAAAAAAABwAAAABAAAABwAAAAEAAAAhAAAAAQAAAA8AAAABAAAAGQAAAAEAAAAAAAAAAVNFUklBTDEyMwBYTVAgEAAAADx4PlNlY3JldENhbTwveD4="),
        ] {
            let picture = try XCTUnwrap(Data(base64Encoded: code)), secret = Data("SecretCam".utf8)
            XCTAssertNotNil(picture.range(of: secret))
            let clean = try XCTUnwrap(PictureStrip.clean(picture), type)
            XCTAssertEqual(clean.type, "image/" + type)
            for told in ["SecretCam", "SERIAL", "Exif", "http://ns.adobe.com"] { XCTAssertNil(clean.data.range(of: Data(told.utf8)), "\(type) \(told)") }
            XCTAssertLessThan(clean.data.count, picture.count)
            XCTAssertEqual(PictureStrip.clean(clean.data), clean, "nothing more to take")
            try? ProcessInfo.processInfo.environment["PICTURES_OUT"].map { try clean.data.write(to: URL(filePath: "\($0).\(type)")) }
            // Cut anywhere, it never comes out as if it were whole, and never breaks the app.
            for end in stride(from: 0, to: picture.count, by: 7) { if let cut = PictureStrip.clean(picture.prefix(end)) { XCTAssertNil(cut.data.range(of: secret)) } }
        }
        XCTAssertNil(PictureStrip.clean(Data("no picture".utf8))); XCTAssertNil(PictureStrip.clean(Data()))
    }
}
