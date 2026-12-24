import AppKit
import NaturalLanguage
import WriterFoundation
import WriterNostr
import WriterStorage

/// Everything the page Publish knows about one text: what goes out, where it
/// is already, and what is still open.
@MainActor
final class PublishModel: ObservableObject {
    enum Stage: Equatable { case looking, ready, sending(String), sent(UUID) }
    enum Question: Equatable { case likely(FoundArticle), taken(String, FoundArticle?) }
    enum Mode: Equatable { case nameless, new, revision, settled, sent }

    unowned let document: WriterDocument
    let center: NostrCenter

    @Published private(set) var text = PublicText()
    @Published private(set) var stage = Stage.looking
    @Published private(set) var question: Question?
    @Published private(set) var look: ArticlePlaces.Look?
    @Published private(set) var asNew = false
    @Published var problem: String?
    @Published private(set) var pictures: [String: NSImage] = [:]
    @Published private(set) var needsFolder = false
    @Published private(set) var limits: [String: Int] = [:]
    /// There are pictures and no server they could go to.
    @Published private(set) var needsServer = false
    @Published private(set) var people: [People.Known] = []
    @Published private(set) var readers: [ReaderWord] = []
    @Published private(set) var names: [NostrPublicKey: String] = [:]
    @Published private(set) var note = ArticleNote()
    /// Answers that were begun and not sent.
    static var answers: [EventID: String] = [:]

    private var data: [String: Data] = [:]
    private var ignoresNewer = false
    private var building: Task<Void, Never>?, looking: Task<Void, Never>?, sending: Task<Void, Never>?, listening: Task<Void, Never>?
    private var lookedAt: ContinuousClock.Instant?
    private var isOpen = true
    var now: () -> Date = Date.init

    init(document: WriterDocument, center: NostrCenter) { self.document = document; self.center = center }

    // MARK: Opening

    func open() {
        note = document.note.article.flatMap(ArticleNote.init) ?? ArticleNote()
        askedAs = author?.hex
        rebuild()
        lookAgain()
    }

    func close() { isOpen = false; for one in [building, looking, listening] { one?.cancel() } }

    var author: NostrPublicKey? { center.active.flatMap { $0.canSign ? try? $0.publicKey : nil } }
    var published: ArticleNote.Published? { asNew ? nil : author.flatMap { note.article(of: $0.hex) } }
    var item: OutboxItem? { if case .sent(let id) = stage { center.item(id) } else { nil } }

    var mode: Mode {
        if case .sent = stage { return .sent }
        guard author != nil else { return .nameless }
        guard published != nil else { return .new }
        guard let there = look?.newest else { return .revision }
        return isSame(as: there) ? .settled : .revision
    }

    private func isSame(as there: FoundArticle) -> Bool {
        there.content == text.content && text.tags(identifier: there.identifier, publishedAt: there.publishedAt) == there.tags
    }

    /// Relays have a version that didn't come from this Mac.
    var newer: FoundArticle? {
        guard let there = look?.newest, let published, !ignoresNewer, there.createdAt > published.createdAt, there.event.hex != published.event, !isSame(as: there) else { return nil }
        return there
    }

    // MARK: What goes out

    /// The text has changed.
    func textChanged() {
        if case .sent = stage { stage = .ready; lookAgain() }
        rebuild(after: 0.25)
    }

    func rebuild(after pause: Double = 0) {
        building?.cancel()
        building = Task { [weak self] in
            if pause > 0 { guard (try? await Task.sleep(for: .seconds(pause))) != nil else { return } }
            await self?.build()
        }
    }

    private func build() async {
        guard let source = document.sessionSnapshot else { return }
        await readPictures(source)
        let made = await make(source)
        guard !Task.isCancelled else { return }
        if made != text { text = made }
    }

    private func readPictures(_ source: SourceSnapshot) async {
        var found = await document.assets.exportImages(for: source)
        if let cover = note.cover?.path, found.images[cover] == nil { found.images.merge(await document.assets.read([cover]).images) { one, _ in one } }
        guard !Task.isCancelled else { return }
        needsFolder = found.needsFolder
        guard found.images != data else { return }
        data = found.images
        pictures = data.compactMapValues(NSImage.init(data:))
    }

    private func side() -> PublicText.Side {
        var side = PublicText.Side()
        side.name = document.fileURL?.deletingPathExtension().lastPathComponent ?? ""
        side.summary = note.summary; side.topics = note.topics; side.people = note.people
        for (path, picture) in note.pictures where data[path].map({ Hex.encode(SourceSnapshot.sha256($0)) }) == picture.source { side.pictures[path] = picture.sent }
        if let cover = note.cover?.path { side.cover = side.pictures[cover]?.address }
        side.articles = ownLinks()
        return side
    }

    private func make(_ source: SourceSnapshot) async -> PublicText {
        let side = side()
        return await Task.detached(priority: .userInitiated) {
            let words = source.string
            return PublicText.make(source: words, side: side, language: Self.language(of: words))
        }.value
    }

    nonisolated static func language(of words: String) -> String? {
        guard words.count > 80 else { return nil }
        let reader = NLLanguageRecognizer()
        reader.processString(String(words.prefix(6_000)))
        guard let found = reader.dominantLanguage, (reader.languageHypotheses(withMaximum: 1)[found] ?? 0) > 0.8, found.rawValue.count == 2 else { return nil }
        return found.rawValue
    }

    private static let link = try! NSRegularExpression(pattern: #"\]\(<?([^)<>\n]+\.(?:md|markdown|txt))(?:#[^)>\s]*)?>?(?:\s+"[^"\n]*")?\)"#, options: .caseInsensitive)

    /// Other texts of the author this one links to, if they are published under the same name.
    private func ownLinks() -> [String: String] {
        guard let author, let folder = document.folderOfText, let words = document.sessionSnapshot?.string else { return [:] }
        var found: [String: String] = [:]
        for match in Self.link.matches(in: words, range: NSRange(words.startIndex..., in: words)) {
            guard let range = Range(match.range(at: 1), in: words) else { continue }
            let written = String(words[range]), path = written.removingPercentEncoding ?? written
            guard found[path] == nil, !path.contains("://"), let number = TextNumber.read(at: folder.appending(path: path)),
                  let link = document.desk.note(number).article.flatMap(ArticleNote.init)?.article(of: author.hex)?.link else { continue }
            found[path] = link
        }
        return found
    }

    /// Names for people and posts, as the page shows them.
    var mentions: [String: String] {
        var said: [String: String] = [:]
        for person in text.people { if let key = person.person.flatMap({ try? NostrPublicKey(hex: $0.key) }) { said[key.hex] = "@" + person.name } }
        for person in people { if let name = person.name { said[person.key.hex] = said[person.key.hex] ?? "@" + name } }
        var out: [String: String] = [:]
        for match in Self.code.matches(in: text.content, range: NSRange(text.content.startIndex..., in: text.content)) {
            let code = (text.content as NSString).substring(with: match.range(at: 1))
            switch try? NIP19.decode(code) {
            case .publicKey(let key): out[code] = said[key.hex]
            case .profile(let key, _): out[code] = said[key.hex]
            default: break
            }
        }
        return out
    }
    private static let code = try! NSRegularExpression(pattern: "nostr:((?:npub|nprofile)1[a-z0-9]+)")

    /// Pictures by what stands for them in the article.
    var shownPictures: [String: NSImage] {
        var out: [String: NSImage] = [:]
        for picture in text.pictures { if let image = pictures[picture.path] { out[picture.sent?.address ?? picture.stand] = image } }
        return out
    }
    var coverImage: NSImage? { note.cover.flatMap { pictures[$0.path] } }

    // MARK: What the author settles here

    private func change(_ body: (inout ArticleNote) -> Void) {
        // Another Mac may have written something down meanwhile.
        var new = document.note.article.flatMap(ArticleNote.init) ?? note
        body(&new)
        guard new != note || document.note.article == nil else { return }
        note = new
        document.note.article = new.text; document.note.articleAt = now().timeIntervalSince1970
        if document.hasFile { document.keepNote(); document.desk.secondCopy.changed(document.documentID.rawValue) }
        rebuild()
    }

    func set(summary: String) { change { $0.summary = summary.isEmpty ? nil : summary } }
    func add(topic: String) {
        let new = ArticleMetadata.topics(from: topic)
        guard !new.isEmpty else { return }
        let had = ownTopics
        change { $0.topics = had + new.filter { !had.contains($0) } }
    }
    func remove(topic: String) { let left = ownTopics.filter { $0 != topic }; change { $0.topics = left } }
    /// Those that don't stand in the text itself.
    var ownTopics: [String] { text.topics.filter { !text.topicsInText.contains($0) } }

    func connect(_ name: String, to person: PublicText.Person) {
        var person = person
        person.name = person.name ?? name
        change { $0.people[name] = person }
        Self.remember(name, person)
    }
    func disconnect(_ name: String) { change { $0.people[name] = nil } }

    private static let knownKey = "knownPeople"
    /// Offered first when the same `@name` stands in another text.
    static func known(_ name: String) -> PublicText.Person? {
        ApplicationEnvironment.defaults.data(forKey: knownKey).flatMap { try? JSONDecoder().decode([String: PublicText.Person].self, from: $0) }?[name.lowercased()]
    }
    private static func remember(_ name: String, _ person: PublicText.Person) {
        var all = ApplicationEnvironment.defaults.data(forKey: knownKey).flatMap { try? JSONDecoder().decode([String: PublicText.Person].self, from: $0) } ?? [:]
        all[name.lowercased()] = person
        ApplicationEnvironment.defaults.set(try? JSONEncoder().encode(all), forKey: knownKey)
    }
    func lookUpPeople() { if people.isEmpty { Task { people = await center.followed() } } }
    /// An address or a key somebody typed.
    func find(_ typed: String) async -> PublicText.Person? {
        if let person = People.person(from: typed) { return person }
        return typed.contains("@") ? await People.find(address: typed, web: center.web) : nil
    }

    func setCover(_ picture: Hands.Picture) {
        Task {
            do { let path = try await document.assets.keepBeside(picture); change { $0.cover = .init(path: path) } }
            catch let error as CocoaError where error.code == .userCancelled {}
            catch { problem = "The picture couldn’t be taken. Your text is unchanged." }
        }
    }
    func removeCover() { change { $0.cover = nil } }
    func allowPictures() {
        guard let source = document.sessionSnapshot else { return }
        Task { if (try? await document.assets.allowImages(for: source)) != nil { rebuild() } }
    }

    func isLeftOut(_ relay: String) -> Bool { note.leftOut.contains(relay) }
    func toggle(_ relay: String) { change { if $0.leftOut.contains(relay) { $0.leftOut.removeAll { $0 == relay } } else { $0.leftOut.append(relay) } } }
    var goesTo: [RelayURL] { center.relays.publicURLs.filter { !isLeftOut($0.description) } }

    /// The new title goes into the text itself.
    func set(title: String) {
        guard let page = document.pageController, let words = page.editor.textStorage?.mutableString else { return }
        let range: Range<Int>, new: String
        if let heading = page.text.firstHeading, let start = page.text.position(atByte: heading.byteRange.lowerBound), start <= words.length {
            let line = words.paragraphRange(for: NSRange(location: start, length: 0)), row = words.substring(with: line) as NSString
            var from = 0, to = row.length
            func isSign(_ place: Int, _ signs: String) -> Bool { signs.utf16.contains(row.character(at: place)) }
            while from < to, isSign(from, "# \t") { from += 1 }
            while to > from, isSign(to - 1, "# \t\n\r") { to -= 1 }
            range = (line.location + from)..<(line.location + to); new = title
        } else { range = 0..<0; new = "# \(title)\n\n" }
        let end = range.lowerBound + new.utf16.count
        page.hands.make(TextMove(range: range, replacement: new, selection: end..<end, name: "Change the Title", cause: .moving), as: .directNativeInput)
    }

    /// A title from the head of the file isn't changed here.
    var isTitleInText: Bool {
        document.pageController?.text.firstHeading != nil || document.sessionSnapshot?.string.hasPrefix("---\n") != true
    }

    // MARK: Remarks

    var remarks: [PublicText.Remark] {
        var all = text.remarks
        if document.note.twice?.contains(where: \.isChoice) == true { all.append(.init(text: "A sentence was written on both Macs. Choose one first.", words: nil, stops: true)) }
        if needsFolder { all.append(.init(text: "The pictures beside this text can’t be read yet.", words: nil)) }
        if let author {
            let size = UnsignedEvent(author: author, createdAt: 1_700_000_000, kind: 30023, tags: text.tags(identifier: published?.identifier ?? "a-readable-address", publishedAt: 1_700_000_000), content: text.content).json.utf8.count + 300
            for relay in goesTo { if let most = limits[relay.description], size > most { all.append(.init(text: PublishWords.tooLarge(relay.description, most: most, this: size), words: nil)) } }
        }
        return all.filter(\.stops) + all.filter { !$0.stops }
    }

    // MARK: Looking at what is out there

    func lookAgain() {
        looking?.cancel()
        looking = Task { [weak self] in await self?.lookNow() }
    }

    private func lookNow() async {
        if case .sent = stage {} else { stage = .looking }
        defer { if stage == .looking { stage = .ready } }
        // Reading one's page sets nothing up.
        guard center.isInUse else { return }
        guard let services = try? await center.services(), !Task.isCancelled, let identity = center.active, let author else { return }
        if note.article(of: author.hex) == nil, !asNew { await takeOverOldRecord(services, identity, author) }
        let relays = center.relays.publicURLs
        Task { let found = await center.messageLimits(of: relays); if found != limits { limits = found } }
        guard let published else {
            await recognise(services, author)
            return
        }
        let places = ArticlePlaces(pool: services.pool, identityID: identity.id, author: author, relays: relays)
        let found = await places.look(at: published.identifier)
        guard !Task.isCancelled else { return }
        look = found; lookedAt = .now
        // The old record didn't know which event it was.
        if published.event.isEmpty, let there = found.newest, there.createdAt <= published.createdAt { change { note in if var one = note.article(of: author.hex) { one.event = there.event.hex; note.remember(one) } } }
        await building?.value
        guard !Task.isCancelled else { return }
        // What went out a while ago may still be on its way.
        if found.newest?.event.hex != published.event, let waiting = center.onTheirWay.first(where: { $0.event?.id.hex == published.event && $0.event?.content == text.content }) { stage = .sent(waiting.id) }
        listen()
    }

    private var askedAs: String?
    /// Another name was chosen, or the first one.
    func nameMayHaveChanged() {
        guard askedAs != author?.hex else { return }
        askedAs = author?.hex
        guard !isSending else { return }
        look = nil; question = nil; asNew = false; readers = []; people = []; limits = [:]; stage = .ready
        rebuild(); lookAgain()
    }

    /// Articles from before the side file knew them.
    private func takeOverOldRecord(_ services: NostrCenter.Services, _ identity: NostrIdentity, _ author: NostrPublicKey) async {
        guard let source = document.sessionSnapshot,
              let old = await services.publisher.article(documentID: source.documentID.rawValue, location: document.nostrLocation, digest: source.digestHex, identityID: identity.id), !Task.isCancelled else { return }
        let last = center.outbox.first { $0.purpose == .article && $0.identifier == old.identifier && $0.identityID == identity.id }?.event
        change { note in
            note.remember(.init(author: author.hex, identifier: old.identifier, publishedAt: old.publishedAt, createdAt: old.lastCreatedAt, event: last?.id.hex ?? "", relays: old.relays, title: old.metadata.title))
            if note.summary == nil, !old.metadata.summary.isEmpty { note.summary = old.metadata.summary }
            if note.topics.isEmpty { note.topics = old.metadata.topics }
        }
    }

    /// A text without a record may still be one of the author's articles.
    private func recognise(_ services: NostrCenter.Services, _ author: NostrPublicKey) async {
        guard !asNew, question == nil else { return }
        await building?.value
        let content = text.content
        guard content.utf8.count > 200 else { return }
        let own = await center.articles(of: author, services)
        let found = await Task.detached { ArticlePlaces.likely(content, among: own) }.value
        guard !Task.isCancelled, let found, published == nil else { return }
        question = .likely(found)
    }

    /// "This is a revision of it."
    func isRevision(of there: FoundArticle) {
        question = nil; asNew = false
        change { $0.remember(.init(author: there.author.hex, identifier: there.identifier, publishedAt: there.publishedAt, createdAt: there.createdAt, event: there.event.hex, relays: [], title: there.title)) }
        lookAgain()
    }
    func isNewOne() { question = nil; asNew = true; look = nil }
    func isRevisionAfterAll() { asNew = false; lookAgain() }

    /// The words of the newer version join this text. What was written here stays.
    func bringIn() {
        guard let there = newer, let source = document.sessionSnapshot, let published else { return }
        let base = center.outbox.lazy.compactMap(\.event).first { $0.id.hex == published.event }?.content
            ?? look?.answers.lazy.compactMap { if case .found(let one) = $0.answer, one.event.hex == published.event { one } else { nil } }.first?.content
        document.keepVersion(.elsewhere)
        let joined = TextMerge.merge(base: base, source.string, there.content)
        document.takeIn(Data(joined.text.utf8), named: "Bring in the Newer Version")
        let choices = joined.places.filter(\.isChoice)
        if !choices.isEmpty { document.note.twice = (document.note.twice ?? []) + choices }
        change { note in
            guard var one = note.article(of: there.author.hex) else { return }
            one.createdAt = there.createdAt; one.event = there.event.hex
            note.remember(one)
        }
        rebuild()
    }
    /// The page is shown during a locked session, but nothing leaves it.
    private var mayLeave: Bool { (NSApp.delegate as? AppDelegate)?.focus.permits(.publish) ?? true }

    func publishMineAnyway() { ignoresNewer = true; objectWillChange.send() }

    // MARK: Publishing

    var isSending: Bool { if case .sending = stage { true } else { false } }

    var canPublish: Bool {
        guard case .ready = stage, author != nil, question == nil, newer == nil, !goesTo.isEmpty else { return false }
        return !text.title.isEmpty && text.content.contains { !$0.isWhitespace } && !remarks.contains(where: \.stops) && mode != .settled
    }

    func publish() {
        guard mayLeave, canPublish else { return }
        problem = nil; stage = .sending("On its way")
        sending = Task {
            do { try await send() }
            catch is CancellationError { stage = .ready }
            catch { if stage != .ready { stage = .ready }; problem = problem ?? (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }

    private struct Stopped: Error {}

    private func send() async throws {
        let services = try await center.services()
        guard let identity = center.active, let author else { throw NostrKeyAccessError.missing }
        _ = await document.saveNow()
        await document.awaitNumber()
        guard let source = document.sessionSnapshot else { throw PublishError.emptyText }
        let relays = goesTo, places = ArticlePlaces(pool: services.pool, identityID: identity.id, author: author, relays: center.relays.publicURLs)

        // The address first: nothing goes to a server for an article that has no place.
        let place: NostrPublisher.Place
        if let published {
            if lookedAt.map({ .now - $0 > .seconds(60) }) ?? true { look = await places.look(at: published.identifier); lookedAt = .now }
            guard newer == nil else { stage = .ready; return }
            place = .init(identifier: published.identifier, publishedAt: published.publishedAt, after: max(published.createdAt, look?.newest?.createdAt ?? 0))
        } else {
            switch await places.address(for: text.title, known: await services.publisher.addresses(of: identity.id), asNew: asNew) {
            case .free(let free): place = .init(identifier: free)
            case .taken(let taken, let there): question = .taken(taken, there); stage = .ready; return
            }
        }

        try await sendPictures(services, identity, author)
        await readPictures(source)
        let made = await make(source)
        text = made
        document.keepVersion(.published, of: source)
        let item = try await services.publisher.publish(made, of: source, location: document.nostrLocation, to: relays, as: identity.id, at: place)
        let (event, createdAt): (String, Int64) = switch item.payload {
        case .unsigned(let event): (event.id.hex, event.createdAt)
        case .signed: (item.event?.id.hex ?? "", item.event?.createdAt ?? Int64(now().timeIntervalSince1970))
        }
        stage = .sent(item.id); asNew = false; ignoresNewer = false
        change { $0.remember(.init(author: author.hex, identifier: place.identifier, publishedAt: place.publishedAt ?? createdAt, createdAt: createdAt, event: event, relays: relays.map(\.description), title: made.title)) }
        document.note.published = Array(Set((document.note.published ?? []) + ["30023:\(event)"])).sorted()
        if document.hasFile { document.keepNote() }
        // Whatever was written meanwhile is a revision already.
        if document.sessionSnapshot?.hasIdenticalBytes(to: source) == false { textChanged() } else { listen() }
    }

    /// Pictures go out before the article, and each only once.
    private func sendPictures(_ services: NostrCenter.Services, _ identity: NostrIdentity, _ author: NostrPublicKey) async throws {
        var waiting: [String] = text.waitingPictures.map(\.path)
        if let cover = note.cover?.path, side().pictures[cover] == nil { waiting.append(cover) }
        var seen: Set<String> = []
        waiting = waiting.filter { seen.insert($0).inserted }
        guard !waiting.isEmpty else { return }
        let servers = await center.pictureServers()
        guard !servers.isEmpty else { needsServer = true; stage = .ready; problem = "Choose where your pictures go first. Nothing is published yet."; throw Stopped() }
        needsServer = false
        let sender = PictureServers(web: center.web)
        for (number, path) in waiting.enumerated() {
            stage = .sending(waiting.count == 1 ? "Sending the picture" : "Sending picture \(number + 1) of \(waiting.count)")
            guard let original = data[path], let copy = await Task.detached(priority: .userInitiated, operation: { PictureCopy.make(original) }).value else {
                stage = .ready; problem = "One picture can’t be read. Nothing is published yet."; throw Stopped()
            }
            do {
                let sent = try await sender.send(copy.data, type: copy.type, to: servers, author: author) { try await services.vault.sign($0, as: identity.id) }
                change { $0.pictures[path] = .init(sent: .init(address: sent.address, type: copy.type, width: copy.width, height: copy.height, digest: sent.digest), source: Hex.encode(SourceSnapshot.sha256(original))) }
            } catch {
                stage = .ready
                problem = (waiting.count == 1 ? "The picture" : "One picture") + " didn’t reach its server. Nothing is published yet."
                throw Stopped()
            }
        }
        stage = .sending("On its way")
    }

    func use(server: String) {
        guard let good = PictureServers.normalized(server) else { return }
        ApplicationEnvironment.defaults.set(good, forKey: NostrCenter.pictureServersKey)
        needsServer = false; problem = nil
    }

    // MARK: Afterwards

    /// Relays that are known to have it, at most three.
    private var haveIt: [String] {
        if let item { return Array(item.deliveries.filter { $0.readBack == .returned }.map(\.relay).prefix(3)) }
        let found = look?.answers.compactMap { answer -> String? in if case .found = answer.answer { answer.relay.description } else { nil } } ?? []
        return Array((found.isEmpty ? published?.relays ?? [] : found).prefix(3))
    }

    var naddr: String? {
        guard let published, let author = try? NostrPublicKey(hex: published.author) else { return nil }
        return NIP19.naddr(identifier: published.identifier, author: author, kind: 30023, relays: haveIt)
    }
    var link: String? { naddr.flatMap { code in published.map { PublishWords.link(code, identifier: $0.identifier, pattern: ApplicationEnvironment.defaults.string(forKey: PublishWords.patternKey)) } } }

    func copyLink(asNostr: Bool) { if let words = asNostr ? naddr.map({ "nostr:" + $0 }) : link { Pasteboard.copy(words) } }

    func takeDown() async {
        guard mayLeave, let published, let identity = center.active, let services = try? await center.services() else { return }
        let relays = RelaySettings.urls(Array(Set(published.relays + center.relays.publicRelays)).sorted())
        do {
            _ = try await services.publisher.takeDown(published, relays: relays, as: identity.id)
            stage = .ready; look = nil; readers = []
            change { $0.published.removeAll { $0.author == published.author } }
        } catch { problem = error.localizedDescription }
    }

    // MARK: Readers

    /// Once when the page opens, and once more after a minute.
    private func listen() {
        listening?.cancel()
        guard published != nil else { return }
        listening = Task { [weak self] in
            await self?.hear()
            guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
            await self?.hear()
        }
    }

    private func hear() async {
        guard let published, let services = try? await center.services() else { return }
        let hearer = Readers(pool: services.pool, identityID: center.active?.id, relays: center.relays.publicURLs)
        let words = await hearer.words(for: published).filter { $0.author.hex != published.author }
        guard !Task.isCancelled else { return }
        if !words.isEmpty {
            let new = Set(words.map(\.author)).subtracting(names.keys)
            names.merge(await hearer.names(of: new)) { $1 }
            if people.isEmpty { people = await center.followed() }
        }
        guard !Task.isCancelled else { return }
        if words != readers { readers = words }
    }

    /// Those the author follows, and the others.
    var heard: (near: [ReaderWord], far: [ReaderWord]) {
        let followed = Set(people.map(\.key))
        return (readers.filter { followed.contains($0.author) }, readers.filter { !followed.contains($0.author) })
    }
    func name(of reader: NostrPublicKey) -> String { names[reader] ?? people.first { $0.key == reader }?.name ?? "Somebody" }

    func answer(_ word: ReaderWord, with said: String) async -> Bool {
        guard mayLeave, let published, let identity = center.active, let services = try? await center.services() else { return false }
        let relay = haveIt.first
        do {
            _ = try await services.publisher.say(PublicText.note(said, people: note.people), tags: Readers.tags(answering: word, in: published, relay: relay), isComment: true, to: center.relays.publicURLs, as: identity.id)
            return true
        } catch { problem = error.localizedDescription; return false }
    }
}

/// Four seconds in which something can be taken back. Until they are over,
/// nothing is signed.
@MainActor
final class Soon: ObservableObject {
    @Published private(set) var began: Date?
    private var waiting: Task<Void, Never>?
    let seconds: Double
    init(seconds: Double = 4) { self.seconds = seconds }

    func start(_ then: @escaping @MainActor () -> Void) {
        guard began == nil else { return }
        began = Date()
        waiting = Task { [seconds] in
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil, !Task.isCancelled, self.began != nil else { return }
            self.began = nil
            then()
        }
    }
    /// True if it was still in time.
    @discardableResult
    func takeBack() -> Bool {
        guard began != nil else { return false }
        waiting?.cancel(); waiting = nil; began = nil
        return true
    }
    var isRunning: Bool { began != nil }
}
