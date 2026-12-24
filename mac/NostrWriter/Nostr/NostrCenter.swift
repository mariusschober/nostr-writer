import AppKit
import Network
import WriterFoundation
import WriterNostr

/// The app's one connection to Nostr. It opens no file and no socket until the
/// author first uses Nostr, and views reach keys only through it.
@MainActor
final class NostrCenter: ObservableObject {
    struct Services: Sendable {
        let vault: NostrIdentityVault
        let settings: RelaySettingsStore
        let pool: RelayPool
        let publisher: NostrPublisher
        let drafts: PrivateDrafts
    }

    @Published private(set) var identities: [NostrIdentity] = []
    @Published private(set) var active: NostrIdentity?
    @Published private(set) var relays = RelaySettings()
    @Published private(set) var outbox: [OutboxItem] = []
    /// Outbox files this version can't read. They stay on disk.
    @Published private(set) var unreadableCount = 0

    private let make: @Sendable () throws -> Services
    private let hasData: @Sendable () -> Bool
    private var opening: Task<Services, Error>?
    private var watching: Task<Void, Never>?
    private var network: NWPathMonitor?
    private var wasOffline = false
    /// Held while something is on its way, so macOS doesn't end the app in between.
    private var sending: (any NSObjectProtocol)?
    /// Fires after identities, relays or anything in the outbox changed.
    static let didChange = Notification.Name("NostrCenterDidChange")

    /// Things the author sent, not background copies.
    var publications: [OutboxItem] { outbox.filter { [.article, .note, .comment, .deletion].contains($0.purpose) } }
    /// What hasn't reached every relay it was meant for.
    var onTheirWay: [OutboxItem] { publications.filter { !$0.isCancelled && ($0.purpose == .deletion ? $0.accepted : $0.arrived) < $0.deliveries.count } }
    var needsAttention: Int { publications.count { item in
        switch item.state { case .failed, .waitingForKey: true; default: false }
    } }

    init(folder: URL? = nil, keys: (any NostrKeyStoring)? = nil, transport: (any RelayTransport)? = nil) {
        let folder = folder ?? Self.defaultFolder
        make = {
            var keys = keys, transport = transport
            #if DEBUG
            if ApplicationEnvironment.testSuite != nil { keys = keys ?? MemoryKeyStore(); transport = transport ?? RehearsalTransport() }
            #endif
            let root = try DurableFolder(folder)
            let vault = try NostrIdentityVault(folder: root, keys: keys ?? KeychainKeyStore(service: Self.keyService))
            let settings = try RelaySettingsStore(folder: root)
            let pool = RelayPool(transport: transport ?? WebSocketTransport(), authenticator: settings.authenticator(vault: vault))
            let publisher = try NostrPublisher(folder: root, vault: vault, pool: pool)
            return Services(vault: vault, settings: settings, pool: pool, publisher: publisher,
                            drafts: try PrivateDrafts(folder: root, vault: vault, publisher: publisher, pool: pool))
        }
        hasData = { FileManager.default.fileExists(atPath: folder.appending(path: "identities.json").path) }
    }

    private nonisolated static var keyService: String {
        #if DEBUG
        "com.mariusschober.nostrwriter.development.nostr-identity"
        #else
        "com.mariusschober.nostrwriter.nostr-identity"
        #endif
    }

    private static var defaultFolder: URL {
        if let suite = ApplicationEnvironment.testSuite {
            return FileManager.default.temporaryDirectory.appending(path: "nostr-\(suite)", directoryHint: .isDirectory)
        }
        #if DEBUG
        let environment = "Development"
        #else
        let environment = "Release"
        #endif
        return URL.applicationSupportDirectory.appending(path: "NostrWriter/\(environment)/Nostr", directoryHint: .isDirectory)
    }

    // MARK: Lifecycle

    /// False until the author has set up Nostr, so writing alone touches nothing here.
    var isInUse: Bool { opening != nil || hasData() }

    func services() async throws -> Services {
        if let opening {
            do { return try await opening.value } catch { self.opening = nil }
        }
        let make = make
        let task = Task.detached { try make() }
        opening = task
        let services = try await task.value
        if watching == nil {
            watching = Task { [weak self] in
                for await items in await services.publisher.updates() {
                    guard let self else { return }
                    let before = self.publications
                    self.outbox = items
                    // What was found on the relays before is no longer all there is.
                    if self.publications != before { self.ownArticles = [:] }
                    self.followNetworkIfNeeded()
                    self.stayAliveWhileSending()
                    NotificationCenter.default.post(name: Self.didChange, object: self)
                }
            }
        }
        unreadableCount = await services.publisher.unreadableFiles.count
        await refresh(services)
        return services
    }

    /// At launch: finishes what an earlier session started, if there is anything.
    func resumeAtLaunch() {
        guard isInUse else { return }
        resume()
    }

    func resume() {
        Task { [weak self] in
            guard let services = try? await self?.services() else { return }
            await services.publisher.resume()
            await services.drafts.resume()
        }
    }

    func suspend() async {
        guard let opening, let services = try? await opening.value else { return }
        await services.publisher.suspend()
    }

    /// Watches the network only while something is waiting to be sent.
    private func followNetworkIfNeeded() {
        let isWaiting = outbox.contains { item in !item.isCancelled && item.deliveries.contains { $0.status == .waiting || $0.status == .unreachable } }
        if !isWaiting { network?.cancel(); network = nil; return }
        guard network == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            MainActor.assumeIsolated {
                guard let self else { return }
                if isOnline, self.wasOffline { self.resume() }
                self.wasOffline = !isOnline
            }
        }
        monitor.start(queue: .main)
        network = monitor
    }

    var isSending: Bool { sending != nil }

    private func stayAliveWhileSending() {
        let isWaiting = outbox.contains { !$0.isSettled && $0.keyProblem == nil }
        if isWaiting, sending == nil {
            sending = ProcessInfo.processInfo.beginActivity(options: [.suddenTerminationDisabled, .automaticTerminationDisabled],
                                                            reason: "Posts are on their way to relays")
        } else if !isWaiting, let activity = sending {
            ProcessInfo.processInfo.endActivity(activity); sending = nil
        }
    }

    private func refresh(_ services: Services) async {
        identities = await services.vault.identities
        active = await services.vault.active
        relays = if let active { await services.settings.settings(for: active.id) } else { startingRelays }
        await services.drafts.use(privateRelays: relays.draftURLs)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private var startingRelays: RelaySettings {
        #if DEBUG
        if ApplicationEnvironment.testSuite != nil { return RelaySettings(publicRelays: RehearsalTransport.relays) }
        #endif
        return RelaySettings()
    }

    // MARK: Identity

    func add(_ key: NostrSecretKey, label: String) async throws {
        let services = try await services()
        let identity = try await services.vault.add(key, label: label)
        await settle(identity, services)
    }

    func addReadOnly(_ key: NostrPublicKey) async throws {
        let services = try await services()
        let identity = try await services.vault.addReadOnly(key, label: "")
        await settle(identity, services)
    }

    private func settle(_ identity: NostrIdentity, _ services: Services) async {
        #if DEBUG
        if ApplicationEnvironment.testSuite != nil { try? await services.settings.save(startingRelays, for: identity.id) }
        #endif
        await refresh(services)
        await services.publisher.resume()
    }

    /// Finds the public name of an imported key. Failing is fine; the npub is enough.
    func lookUpName() {
        guard let active, active.label.isEmpty else { return }
        Task {
            guard let services = try? await services(), let author = try? active.publicKey else { return }
            let found = await services.pool.fetch(.init(authors: [author], kinds: [0], limit: 5), from: relays.publicURLs, identityID: active.id)
            guard let name = NostrProfile.name(in: found.events) else { return }
            try? await services.vault.rename(active.id, to: name)
            await refresh(services)
        }
    }

    func activate(_ id: UUID) async throws {
        let services = try await services()
        try await services.vault.activate(id)
        await refresh(services)
    }

    func remove(_ id: UUID) async throws {
        let services = try await services()
        try await services.vault.remove(id)
        await refresh(services)
    }

    func exportSecret(_ id: UUID) async throws -> String { try await services().vault.exportSecret(id) }

    // MARK: Relays

    func save(_ settings: RelaySettings) async throws {
        guard let active else { return }
        let services = try await services()
        try await services.settings.save(settings, for: active.id)
        await refresh(services)
    }

    /// Lists published by other Nostr apps, offered as suggestions.
    func proposedRelays() async throws -> (write: [RelayURL], private: [RelayURL]) {
        guard let active else { return ([], []) }
        return try await services().drafts.proposedRelays(identityID: active.id, from: relays.publicURLs)
    }

    /// Lets one relay learn who is connecting, then tries again.
    func allowLogin(relay: String, retrying id: UUID) async throws {
        var settings = relays
        settings.loginRelays.insert(relay)
        try await save(settings)
        let services = try await services()
        await services.pool.closeAll()
        try await services.publisher.retry(id)
    }

    /// A relay that keeps a draft gives it back only after a login.
    func allowDraftLogin(relay: String) async throws {
        var settings = relays
        settings.loginRelays.insert(relay)
        try await save(settings)
        let services = try await services()
        await services.pool.closeAll()
        await services.drafts.loginAllowed()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: Publishing

    /// Reaches picture servers and the addresses people have. Tests put their own here.
    var web: any WebFetching = WebRequests()
    var asker: any RelayAsking = RelayInformation()
    /// What relays say about themselves, asked once a day.
    private var facts: [String: (at: Date, facts: RelayFacts?)] = [:]
    func messageLimits(of relays: [RelayURL]) async -> [String: Int] {
        #if DEBUG
        if ApplicationEnvironment.testSuite != nil { return [:] }
        #endif
        let old = relays.filter { facts[$0.description].map { Date().timeIntervalSince($0.at) > 86_400 } ?? true }, asker = asker
        await withTaskGroup(of: (String, RelayFacts?).self) { group in
            for relay in old { group.addTask { (relay.description, await asker.facts(of: relay)) } }
            for await (relay, found) in group { facts[relay] = (Date(), found) }
        }
        return Dictionary(uniqueKeysWithValues: relays.compactMap { relay in facts[relay.description]?.facts?.messageLimit.map { (relay.description, $0) } })
    }

    private var ownArticles: [String: (at: Date, articles: [FoundArticle])] = [:]
    /// The author's articles, to recognise a text by. Kept for a day.
    func articles(of author: NostrPublicKey, _ services: Services) async -> [FoundArticle] {
        if let known = ownArticles[author.hex], Date().timeIntervalSince(known.at) < 86_400 { return known.articles }
        let found = await ArticlePlaces(pool: services.pool, identityID: active?.id, author: author, relays: relays.publicURLs).own()
        if found.isComplete { ownArticles[author.hex] = (Date(), found.articles) }
        return found.articles
    }

    private var followedPeople: [String: [People.Known]] = [:]
    /// Those the author follows, with their names. Asked once.
    func followed() async -> [People.Known] {
        guard let active, let author = try? active.publicKey, let services = try? await services() else { return [] }
        if let known = followedPeople[author.hex] { return known }
        var people = People.followed(in: await services.pool.fetch(.init(authors: [author], kinds: [3], limit: 5), from: relays.publicURLs, identityID: active.id).events)
        for start in stride(from: 0, to: min(people.count, 1_500), by: 300) {
            let part = Array(people[start..<min(start + 300, people.count)].map(\.key))
            let names = People.names(in: await services.pool.fetch(.init(authors: part, kinds: [0], limit: 600), from: relays.publicURLs, identityID: active.id).events)
            for place in start..<min(start + 300, people.count) { if let found = names[people[place].key] { people[place].name = found.name; people[place].address = found.address } }
        }
        if !people.isEmpty { followedPeople[author.hex] = people }
        return people
    }

    static let pictureServersKey = "pictureServers"
    /// The author's public list, or what they wrote into the settings.
    func pictureServers() async -> [String] {
        let own = (ApplicationEnvironment.defaults.string(forKey: Self.pictureServersKey) ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { PictureServers.normalized(String($0)) }
        guard let active, let author = try? active.publicKey, let services = try? await services() else { return own }
        let listed = PictureServers.servers(in: await services.pool.fetch(.init(authors: [author], kinds: [10063], limit: 5), from: relays.publicURLs, identityID: active.id).events)
        return listed.isEmpty ? own : listed
    }

    // MARK: Outbox

    func item(_ id: UUID) -> OutboxItem? { outbox.first { $0.id == id } }
    func retry(_ id: UUID) { act { try await $0.publisher.retry(id) } }
    func cancel(_ id: UUID) { act { try await $0.publisher.cancel(id) } }
    /// Also asks for what a relay took and hasn't given back.
    func tryNow(_ id: UUID) { act { services in try await services.publisher.retry(id); await services.publisher.readBackAgain(id) } }
    func forget(_ id: UUID) { act { try await $0.publisher.remove(id) } }

    private func act(_ body: @escaping @Sendable (Services) async throws -> Void) {
        Task {
            do { try await body(try await services()) } catch { NSApp.presentError(error) }
        }
    }
}

#if DEBUG
/// Relays that exist only inside a test launch, so interface tests can publish
/// without sending anything anywhere.
struct RehearsalTransport: RelayTransport {
    static let relays = ["wss://accepts.example", "wss://refuses.example", "wss://offline.example"]

    /// What the relay that accepts has, so that it can be asked for it again.
    final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [[String: Any]] = []
        func keep(_ event: [String: Any]) {
            lock.withLock {
                func d(_ event: [String: Any]) -> String? { (event["tags"] as? [[String]])?.first { $0.first == "d" }?.last }
                let kind = event["kind"] as? Int ?? 0
                if (30_000..<40_000).contains(kind) { events.removeAll { $0["kind"] as? Int == kind && $0["pubkey"] as? String == event["pubkey"] as? String && d($0) == d(event) } }
                events.append(event)
            }
        }
        func answers(_ filter: [String: Any]) -> [[String: Any]] {
            lock.withLock {
                events.filter { event in
                    func fits(_ name: String, _ key: String) -> Bool { (filter[name] as? [String]).map { $0.contains(event[key] as? String ?? "") } ?? true }
                    let tags = event["tags"] as? [[String]] ?? []
                    return fits("ids", "id") && fits("authors", "pubkey") && (filter["kinds"] as? [Int]).map { $0.contains(event["kind"] as? Int ?? -1) } ?? true
                        && filter.allSatisfy { name, wanted in !name.hasPrefix("#") || tags.contains { $0.first == String(name.dropFirst()) && (wanted as? [String] ?? []).contains($0.dropFirst().first ?? "") } }
                }
            }
        }
    }
    let shelf = Shelf()

    func connect(to relay: RelayURL) async throws -> any RelayConnection {
        guard relay.host != "offline.example" else { throw RelayTransportError.closed }
        return Connection(accepts: relay.host == "accepts.example", shelf: shelf)
    }

    private final class Connection: RelayConnection, Sendable {
        private let accepts: Bool, shelf: Shelf
        private let messages: AsyncStream<String>
        private let continuation: AsyncStream<String>.Continuation
        init(accepts: Bool, shelf: Shelf) { self.accepts = accepts; self.shelf = shelf; (messages, continuation) = AsyncStream.makeStream() }

        func send(_ text: String) async throws {
            guard let message = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any], let verb = message.first as? String else { return }
            if verb == "EVENT", let event = message[1] as? [String: Any], let id = event["id"] as? String {
                if accepts { shelf.keep(event) }
                continuation.yield("[\"OK\",\"\(id)\",\(accepts),\"\(accepts ? "" : "blocked: this relay is only for members")\"]")
            }
            if verb == "REQ", let subscription = message[1] as? String {
                if accepts, message.count > 2, let filter = message[2] as? [String: Any] {
                    for event in shelf.answers(filter) { if let data = try? JSONSerialization.data(withJSONObject: ["EVENT", subscription, event]) { continuation.yield(String(decoding: data, as: UTF8.self)) } }
                }
                continuation.yield("[\"EOSE\",\"\(subscription)\"]")
            }
        }
        func receive() async throws -> String {
            for await message in messages { return message }
            throw RelayTransportError.closed
        }
        func close() { continuation.finish() }
    }
}
#endif
