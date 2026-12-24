import Foundation
import WriterFoundation

/// One text of the library as it stands on this Mac.
public struct SharedText: Equatable, Sendable {
    public var id: String
    /// Empty if it lies outside the library now.
    public var name: String
    public var text: String
    public var side: TextSide
    /// The author threw it away, by a command in the app. A file that is missing is not that.
    public var isInTrash: Bool
    public init(id: String, name: String, text: String, side: TextSide = TextSide(), isInTrash: Bool = false) { (self.id, self.name, self.text, self.side, self.isInTrash) = (id, name, text, side, isInTrash) }
}

/// The library on this Mac: files and pages. The words are never kept twice.
public protocol SyncedLibrary: Sendable {
    /// The numbers of all texts that go along. Empty if the folder can't be reached.
    func numbers() async -> [String]
    /// Nil if it can't be read right now, for whatever reason. Nothing follows from that.
    func text(_ id: String) async -> SharedText?
    /// Puts a joined version in place of `before`, or makes a new file if that is nil.
    /// False if the author is writing or the words are others by now: it is asked again.
    func put(_ version: SyncedVersion, of id: String, over before: SharedText?) async -> Bool
    /// False for a folder that travels by itself, in iCloud Drive for instance. It only sends.
    func takesIn() async -> Bool
    func ancestors(of id: String) async -> any SyncAncestors
    func card() async -> (called: String, drive: String?)
}

/// How things stand, for the page Copies.
public struct SyncStatus: Equatable, Sendable {
    public struct Relay: Equatable, Sendable, Identifiable {
        public enum State: Equatable, Sendable { case resting, asking, inStep, waiting(until: Date), failing(String), refusing(String), wrongClock(Double) }
        public var relay: SyncRelay
        public var state = State.resting
        /// Texts that were fetched back in the version of this Mac, and when the oldest of these looks was.
        public var kept = 0, checked: Date?
        /// Texts this Mac still has to bring there.
        public var missing = 0
        public var id: String { relay.id }
        public init(relay: SyncRelay, state: State = .resting, kept: Int = 0, checked: Date? = nil, missing: Int = 0) {
            (self.relay, self.state, self.kept, self.checked, self.missing) = (relay, state, kept, checked, missing)
        }
    }
    public var relays: [Relay] = []
    public var texts = 0
    /// Texts that were read back from at least two relays.
    public var twice = 0
    public var macs: [LibraryItem.MacCard] = []
    /// This Mac's own name on the relays.
    public var mac = ""
    /// Somewhere lies something only a newer app can read.
    public var isBehind = false
    /// Texts whose file is gone though nobody threw them away.
    public var lost: [String] = []
    /// What they are called, where they lay.
    public var lostNames: [String: String] = [:]
    /// In the Trash on every Mac, for thirty days.
    public var trash: [String: String] = [:]

    public init() {}
}

/// Keeps the library in step with the author's other Macs, through relays that
/// see nothing but sealed envelopes. Nothing here stands between the author and
/// the file: if no relay answers, nothing is different.
public actor LibrarySync {
    public struct Timing: Sendable {
        /// After a change, and at the latest after the first unsent one.
        public var pause: Duration = .seconds(3), latest: Duration = .seconds(30)
        /// How long the others are waited for once the first relay has shown everything.
        public var others: Duration = .seconds(4)
        public var readBack: Duration = .seconds(4)
        public var retries: [Duration] = [.seconds(5), .seconds(15), .seconds(60), .seconds(300), .seconds(900)]
        public var burst = 50, perMinute = 40
        public init() {}
    }

    /// What this Mac remembers of a text besides its words.
    struct State: Codable, Equatable {
        /// Without its words.
        var version: SyncedVersion
        /// SHA-256 of the words, and of everything together.
        var words: String, digest: String
        var trashedAt: Double?
        init(_ version: SyncedVersion, trashedAt: Double? = nil) { words = Shelf.digest(version.text); digest = version.digest; self.version = version; self.version.text = ""; self.trashedAt = trashedAt }
    }

    /// What lies in one drawer of a relay. Never the words.
    struct Held: Codable, Equatable {
        var event: String, at: Int64
        var mac: String, text: String
        /// 0 for a head.
        var number: Int
        /// Of a piece its words, of a head its version.
        var digest: String
        var clock: SyncClock?
        var pieces: [Int]?
        /// When it was last fetched on a connection of its own and compared.
        var checked: Double?
    }
    struct Memory: Codable, Equatable {
        var held: [String: Held] = [:]
        var newest: Int64 = 0
        var looked: Double?
        var cards: [String: LibraryItem.MacCard] = [:]
        var cardSent: Double = 0
        var isBehind = false
    }

    private final class Link {
        var relay: SyncRelay, memory: Memory
        var session: RelaySession?, listening: Task<Void, Never>?
        var isLive = false, failures = 0, waits: Date?, state = SyncStatus.Relay.State.resting
        var ahead: Double?, tried: [String: Int64] = [:]
        var tokens = 0.0, filled = Date(), hasBegun = false
        /// Looks in a row that didn't find what the relay had said yes to.
        var broken = 0
        var isFresh = false
        init(_ relay: SyncRelay, _ memory: Memory) { (self.relay, self.memory) = (relay, memory) }
    }

    public nonisolated let key: LibraryKey
    private let folder: DurableFolder, library: any SyncedLibrary, connections: LibraryConnections, asking: any RelayAsking, timing: Timing
    private let machine: String, now: @Sendable () -> Date
    private var writer: SyncWriter
    private var states: [String: State] = [:]
    private var links: [String: Link] = [:]
    /// Versions that were seen and not taken in yet, by text.
    private var waiting: [String: [SyncedVersion]] = [:]
    private var changed: Set<String> = [], firstChange: Date?
    private var lost: Set<String> = []
    private var isFront = false, isRunning = false, isAsked = false, isStopped = false
    private var pausing: Task<Void, Never>?, retrying: Task<Void, Never>?, checking: Task<Void, Never>?
    private var finished: [CheckedContinuation<Void, Never>] = []
    private let updates: AsyncStream<SyncStatus>.Continuation
    public nonisolated let status: AsyncStream<SyncStatus>

    /// - Parameter machine: something that is different on every Mac
    public init(key: LibraryKey, folder: DurableFolder, library: any SyncedLibrary, connections: LibraryConnections, asking: any RelayAsking = RelayInformation(), machine: String, timing: Timing = .init(), now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.key = key; self.folder = folder; self.library = library; self.connections = connections; self.asking = asking; self.timing = timing; self.now = now
        self.machine = Hex.encode(Digests.sha256(Data(machine.utf8)))
        (status, updates) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        for name in try folder.names(withExtension: "json") where UUID(uuidString: String(name.dropLast(5))) != nil {
            if let one = try? folder.load(State.self, from: name) { states[String(name.dropLast(5))] = one }
        }
        // Everything that was sent under another key is another library.
        let owner = try? folder.load(String.self, from: "Owner.json")
        if owner != key.publicKey.hex {
            for name in try folder.names(withExtension: "relay") { try folder.remove(name) }
            try folder.save(key.publicKey.hex, to: "Owner.json")
        }
        let known = try? folder.load(SyncWriter.self, from: "Mac.json")
        if let known, known.isStillValid(on: self.machine, known: states.values.map { $0.version.clock.counts[known.name, default: 0] }.max() ?? 0) { writer = known } else { writer = SyncWriter(machine: self.machine) }
        try Self.keep(writer, in: folder)
    }

    /// A backup must never bring this file back: its numbers would be given twice.
    private static func keep(_ writer: SyncWriter, in folder: DurableFolder) throws {
        try folder.save(writer, to: "Mac.json")
        #if canImport(Darwin)
        var file = folder.url.appending(path: "Mac.json"), values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
        #endif
    }

    // MARK: - From outside

    public func use(_ relays: [SyncRelay]) async {
        for (id, link) in links where !relays.contains(where: { $0.id == id }) { await close(link); links[id] = nil; try? folder.remove(Self.file(id)) }
        for relay in relays {
            if let link = links[relay.id] { if link.relay != relay { await close(link); link.relay = relay } }
            else { links[relay.id] = Link(relay, (try? folder.load(Memory.self, from: Self.file(relay.id))) ?? Memory()) }
        }
        tell()
        if isFront { ask() }
    }
    public var relays: [SyncRelay] { links.values.map(\.relay).sorted { $0.address < $1.address } }

    /// The app is in front: connect and look. Before that nothing is sent anywhere.
    public func stepForward() { isFront = true; for link in links.values { link.waits = nil }; ask() }

    /// What is unsent goes out at once. The connections close when nothing is left.
    public func stepBack() async { isFront = false; pausing?.cancel(); await exchange() }
    public func rest() async { guard !isFront else { return }; for link in links.values { await close(link) }; tell() }

    /// The Mac woke up, or has another network.
    public func lookAgain() async { for link in links.values { link.waits = nil; link.failures = 0; await close(link) }; ask() }

    public func stop() async {
        isStopped = true
        for task in [pausing, retrying, checking] { task?.cancel() }
        for link in links.values { await close(link) }
        updates.finish()
    }

    /// A file or a page changed here.
    public func textChanged(_ id: String) {
        changed.insert(id)
        guard isFront, !links.isEmpty else { return }
        let first = firstChange ?? now()
        firstChange = first
        pausing?.cancel()
        let left = max(.zero, timing.latest - .seconds(now().timeIntervalSince(first))), pause = min(timing.pause, left)
        pausing = Task { [weak self] in guard (try? await Task.sleep(for: pause)) != nil else { return }; await self?.exchange() }
    }

    /// The author rests, so what waits can come in.
    public func rested() { if !waiting.isEmpty { ask() } }

    /// Fetches everything back and compares it, whenever that was done last.
    public func checkEverything() async {
        for link in links.values { link.memory.looked = nil; for at in link.memory.held.keys { link.memory.held[at]?.checked = nil } }
        startsAnew = true
        await exchange()
    }
    /// The next round begins with new connections. To close one under a round would look like a lost one.
    private var startsAnew = false

    private func ask() { pausing?.cancel(); pausing = Task { [weak self] in await self?.exchange() } }

    // MARK: - One round

    /// Everything is read before anything is sent. Rounds never overlap; whoever
    /// asks during one waits for the next.
    public func exchange() async {
        guard !isStopped else { return }
        if isRunning { isAsked = true; await withCheckedContinuation { finished.append($0) }; return }
        isRunning = true
        repeat {
            isAsked = false
            // Who asked before this round has its answer after it, however many follow.
            let all = finished; finished = []
            await round()
            for one in all { one.resume() }
        } while isAsked && !isStopped
        isRunning = false
        let rest = finished; finished = []
        for one in rest { one.resume() }
        tell()
    }

    private func round() async {
        firstChange = nil
        if startsAnew { startsAnew = false; for link in links.values { await close(link) } }
        await seeWhatChanged()
        let reached = await look()
        await takeIn()
        await withTaskGroup(of: Void.self) { group in for id in reached { group.addTask { await self.bring(to: id) } } }
        scheduleRetry(); scheduleCheck()
    }

    /// Texts that changed get their number. The number is on the disk before it is used.
    private func seeWhatChanged() async {
        let all = await library.numbers()
        // Once after the start every text is compared; later only those that spoke up.
        let new = Set(all).subtracting(hasCompared ? Set(states.keys) : [])
        hasCompared = true
        for id in new.union(changed) { changed.remove(id); _ = await current(id) }
        var missing: Set<String> = []
        // What was moved out of the library is somewhere else and not lost.
        for id in Set(states.filter { !$0.value.version.isInTrash && !$0.value.version.isGone }.keys).subtracting(all) where await library.text(id) == nil { missing.insert(id) }
        lost = missing
        for (id, state) in states where state.version.isInTrash && !state.version.isGone {
            guard let since = state.trashedAt, now().timeIntervalSince1970 - since > 30 * 86_400 else { continue }
            var text = SyncedText(state.version)
            text.edit { $0.isGone = true; $0.text = ""; $0.side = TextSide(); $0.places = [] }
            await settle(&text, id)
        }
    }
    private var hasCompared = false

    /// The version of this Mac, with its words, or nil if they can't be read now.
    private func current(_ id: String) async -> (SharedText, SyncedVersion)? {
        guard states[id]?.version.isGone != true, var here = await library.text(id) else { return nil }
        // A text that lies outside the library keeps the name it had there.
        if here.name.isEmpty, let known = states[id]?.version.name { here.name = known }
        guard LibraryName.isSafe(here.name) else { return nil }
        var version = states[id]?.version ?? SyncedVersion(name: here.name, text: "")
        let old = states[id]
        (version.name, version.text, version.isInTrash) = (here.name, here.text, here.isInTrash)
        var side = here.side
        // Names of what was taken out of the margin live here and not in the page's own notes.
        side.asideGone = version.side.asideGone.merging(side.asideGone, uniquingKeysWith: max)
        for one in version.side.aside where !side.aside.contains(where: { $0.id == one.id }) { side.asideGone[one.id] = side.asideGone[one.id] ?? now().timeIntervalSince1970 }
        side.article = side.article ?? version.side.article
        side.published = Set(side.published).union(version.side.published).sorted()
        version.side = side
        let isEdited = old == nil || old!.words != Shelf.digest(here.text) || old!.version.name != here.name || old!.version.isInTrash != here.isInTrash || !old!.version.side.isSame(as: side)
        guard isEdited else { return (here, version) }
        version.side.tidy(now: now().timeIntervalSince1970)
        version.places.removeAll { !$0.isOpen(in: version.text) }
        var text = SyncedText(version, isEdited: true)
        await settle(&text, id)
        return (here, text.version)
    }

    private func settle(_ text: inout SyncedText, _ id: String) async {
        let ancestors = await library.ancestors(of: id)
        var next = writer
        let version = await text.current(&next, ancestors)
        if next != writer { guard (try? Self.keep(next, in: folder)) != nil else { return }; writer = next }
        keep(version, id)
    }

    private func keep(_ version: SyncedVersion, _ id: String) {
        let since = version.isInTrash ? states[id]?.trashedAt ?? now().timeIntervalSince1970 : nil
        states[id] = State(version, trashedAt: since)
        try? folder.save(states[id], to: "\(id).json")
    }

    // MARK: - Looking

    private func look() async -> [String] {
        let open = links.values.filter { !late.contains($0.relay.id) && $0.waits.map { $0 <= now() } ?? true }
        guard !open.isEmpty else { return [] }
        var reached: Set<String> = []
        let (answers, answer) = AsyncStream<(String, Bool)?>.makeStream()
        for link in open {
            let id = link.relay.id
            Task { let isThere = await self.look(at: id); await self.looked(at: id, isThere); answer.yield((id, isThere)) }
        }
        // The slowest never holds up the others.
        var asked = Set(open.map(\.relay.id)), timer: Task<Void, Never>?
        for await one in answers {
            guard let one else { break }
            asked.remove(one.0)
            if one.1 { reached.insert(one.0); if timer == nil { let others = timing.others; timer = Task { try? await Task.sleep(for: others); answer.yield(nil) } } }
            if asked.isEmpty { break }
        }
        timer?.cancel()
        for id in asked { if let isThere = looks.removeValue(forKey: id) { if isThere { reached.insert(id) } } else { late.insert(id) } }
        looks = [:]
        return Array(reached)
    }
    /// Relays that are still being asked although the round went on. Nobody asks them twice.
    private var late: Set<String> = []
    private var looks: [String: Bool] = [:]

    /// Whoever answers later is a new look.
    private func looked(at id: String, _ isThere: Bool) {
        guard late.remove(id) != nil else { looks[id] = isThere; return }
        guard isThere else { return }
        links[id]?.isFresh = true
        if isRunning { isAsked = true } else { ask() }
    }

    /// True if this Mac knows now what lies there.
    private func look(at id: String) async -> Bool {
        guard let link = links[id], let url = link.relay.url else { return false }
        // Looked at just now, only too late for the round before.
        if link.isLive || link.isFresh { link.isFresh = false; return true }
        if link.broken < 2 { link.state = .asking; tell() }
        let facts = await asking.facts(of: url)
        link.ahead = facts?.ahead ?? link.ahead
        if let ahead = link.ahead, ahead < -600 { fail(link, .wrongClock(-ahead)); return false }
        let session = link.session ?? connections.session(url, link.relay.login)
        link.session = session
        // The first time, and once a week, everything. A complete look replaces every
        // memory: relays lose things, and only what can be read back is there.
        let isWhole = link.memory.looked.map { now().timeIntervalSince1970 - $0 > 7 * 86_400 } ?? true
        let since = isWhole ? nil : link.memory.newest - 600
        var until: Int64?, seen: Set<EventID> = [], events: [NostrEvent] = []
        while true {
            let page = min(500, facts?.pageLimit ?? 500)
            let answer = await session.fetch(RelayFilter(authors: [key.publicKey], kinds: [LibraryItem.kind], since: since, until: until, limit: page))
            guard answer.isComplete else {
                await close(link)
                let why = answer.problem ?? ""
                fail(link, why.hasPrefix("restricted") || why.hasPrefix("auth-required") ? .refusing(why) : .failing(why)); return false
            }
            let new = answer.events.filter { seen.insert($0.id).inserted }
            events += new
            guard let oldest = answer.events.map(\.createdAt).min() else { break }
            if new.isEmpty { if answer.events.count < page { break }; until = oldest - 1 } else { until = oldest }
        }
        let before = link.memory.held
        if isWhole { link.memory.held = [:]; link.memory.looked = now().timeIntervalSince1970 }
        await ingest(events, link)
        // The very same event is as well compared as it was.
        for (address, old) in before where link.memory.held[address]?.event == old.event && link.memory.held[address]?.checked == nil { link.memory.held[address]?.checked = old.checked }
        link.failures = 0; link.waits = nil
        // Until something was read back again, its yes means nothing.
        link.state = link.broken > 1 ? .failing(Self.keepsNothing) : .inStep
        listen(link, session)
        remember(link)
        return true
    }

    private func listen(_ link: Link, _ session: RelaySession) {
        guard isFront else { return }
        link.isLive = true
        let filter = RelayFilter(authors: [key.publicKey], kinds: [LibraryItem.kind], since: max(0, link.memory.newest - 5), limit: 500), id = link.relay.id
        link.listening = Task { [weak self] in
            for await event in await session.listen(filter) { await self?.heard(event, id) }
            guard !Task.isCancelled else { return }
            await self?.lostTouch(id)
        }
    }

    private func heard(_ event: NostrEvent, _ id: String) async {
        guard let link = links[id] else { return }
        await ingest([event], link)
        if !waiting.isEmpty, !isRunning { textChanged(waiting.keys.first!) }
    }

    private func lostTouch(_ id: String) {
        guard let link = links[id], link.isLive else { return }
        link.isLive = false; link.listening = nil; link.session = nil
        guard isFront else { link.state = .resting; tell(); return }
        fail(link, .failing("The connection was lost.")); scheduleRetry()
    }

    /// Opens what came and says which texts have something new. Heads whose pieces
    /// aren't all there are asked for them, and until then don't exist.
    private func ingest(_ events: [NostrEvent], _ link: Link) async {
        var heads: [String: (text: String, mac: String, head: Shelf.Head)] = [:]
        for event in events {
            link.memory.newest = max(link.memory.newest, event.createdAt)
            guard let address = event.unsigned.uniqueTag("d") else { continue }
            if let there = link.memory.held[address] {
                if there.event == event.id.hex { if link.isLive { continue } }
                else if there.at > event.createdAt || there.at == event.createdAt && there.event < event.id.hex { continue }
            }
            let item: LibraryItem
            do { item = try LibraryItem(event, key) } catch { if error as? LibraryItem.Problem == .newer { link.memory.isBehind = true }; continue }
            switch item {
            case .head(let text, let mac, let head, _):
                // Its digest is known when all of it is.
                link.memory.held[address] = Held(event: event.id.hex, at: event.createdAt, mac: mac, text: text, number: 0, digest: "", clock: head.version.clock, pieces: head.numbers.sorted())
                heads[address] = (text, mac, head)
            case .piece(let text, let mac, let number, let words):
                link.memory.held[address] = Held(event: event.id.hex, at: event.createdAt, mac: mac, text: text, number: number, digest: Shelf.digest(words))
                seenWords[address] = words
            case .card(let card): link.memory.cards[card.mac] = card
            case .test: break
            }
        }
        // What is still needed.
        var needed: Set<String> = []
        for (_, one) in heads { for number in one.head.numbers { let address = LibraryItem.piece(number, of: one.text, one.mac, key); if seenWords[address] == nil { needed.insert(address) } } }
        // Asked for in small bundles, as every relay allows.
        let list = needed.sorted()
        for start in stride(from: 0, to: list.count, by: 40) {
            guard let session = link.session else { break }
            for event in await session.fetch(RelayFilter(authors: [key.publicKey], kinds: [LibraryItem.kind], identifiers: Array(list[start..<min(start + 40, list.count)]), limit: 200)).events {
                guard case .piece(let text, let mac, let number, let words)? = try? LibraryItem(event, key), let address = event.unsigned.uniqueTag("d") else { continue }
                if let there = link.memory.held[address], there.at > event.createdAt { continue }
                link.memory.held[address] = Held(event: event.id.hex, at: event.createdAt, mac: mac, text: text, number: number, digest: Shelf.digest(words))
                seenWords[address] = words
            }
        }
        for (address, one) in heads {
            guard let version = Shelf.read(one.head, piece: { seenWords[LibraryItem.piece($0, of: one.text, one.mac, key)] }) else { link.memory.held[address]?.clock = nil; continue }
            let digest = version.digest
            link.memory.held[address]?.digest = digest
            if let state = states[one.text] { if state.version.clock.includes(version.clock), state.version.clock != version.clock || state.digest == digest { continue } }
            if waiting[one.text]?.contains(version) != true { waiting[one.text, default: []].append(version) }
        }
        seenWords = [:]
        remember(link)
    }
    /// Words of pieces, only while a look is put together.
    private var seenWords: [String: String] = [:]

    // MARK: - Taking in

    private func takeIn() async {
        guard !waiting.isEmpty else { return }
        if await !library.takesIn() {
            // Only what the author asked back, and only what isn't here.
            let here = Set(await library.numbers())
            waiting = waiting.filter { wanted.contains($0.key) || wantsMissing && !here.contains($0.key) }
        }
        wanted = []; wantsMissing = false
        for (id, found) in waiting {
            if lost.contains(id) { continue }
            let mine = await current(id)
            // A text that is known here but can't be read stays as it is.
            if mine == nil, let state = states[id], !state.version.isGone, !state.version.isInTrash { continue }
            let ancestors = await library.ancestors(of: id)
            guard let mine else {
                // New here, or back from being gone.
                var own = states[id]?.version
                // What was thrown away here has its words among the earlier versions. Without them it says the same as the others: an empty one would delete.
                if let state = own, !state.isGone { own?.text = await ancestors.base(of: state.clock, state.clock)?.text ?? found[0].text }
                var newest = SyncedVersion.newest(found + (own.map { [$0] } ?? [])), next = newest.removeFirst()
                for one in found { await ancestors.keep(one) }
                for one in newest { next = next.joined(with: one, base: await ancestors.base(of: next.clock, one.clock)) }
                if next.isGone || next.isInTrash { if next.isGone || states[id] == nil { keep(next, id); waiting[id] = nil }; if next.isGone { continue } }
                if await library.put(next, of: id, over: nil) { keep(next, id); waiting[id] = nil }
                continue
            }
            var text = SyncedText(mine.1), next = writer
            let change = await text.take(found, &next, ancestors)
            if change != .nothing || text.version.side.caret != mine.1.side.caret {
                guard await library.put(text.version, of: id, over: mine.0) else { continue }
            }
            if text.version != mine.1 { keep(text.version, id) }
            waiting[id] = nil
        }
    }

    // MARK: - Bringing

    private func bring(to id: String) async {
        guard let link = links[id] else { return }
        for (text, state) in states.sorted(by: { $0.key < $1.key }) {
            guard waiting[text] == nil, !state.version.clock.isEmpty, !holds(link, text, state) else { continue }
            let version: SyncedVersion
            if state.version.isGone { version = state.version } else {
                if let (_, now) = await current(text) { version = now }
                // In the Trash, and its file is gone already: its last words are among the earlier versions.
                else if state.version.isInTrash, let last = await library.ancestors(of: text).base(of: state.version.clock, state.version.clock), Shelf.digest(last.text) == state.words {
                    var whole = state.version; whole.text = last.text; version = whole
                } else { continue }
            }
            guard await send(version, text, link) else { break }
        }
        await sendCard(link)
        remember(link)
    }

    private func holds(_ link: Link, _ text: String, _ state: State) -> Bool {
        link.memory.held.values.contains { $0.number == 0 && $0.text == text && $0.clock == state.version.clock && $0.digest == state.digest }
    }

    /// False if this relay has had enough for now.
    private func send(_ version: SyncedVersion, _ text: String, _ link: Link) async -> Bool {
        while true {
            let own = link.memory.held.values.filter { $0.text == text && $0.mac == writer.name }
            var shelf = Shelf(size: link.relay.size, stored: Dictionary(own.filter { $0.number > 0 }.map { ($0.number, $0.digest) }, uniquingKeysWith: { $1 }), used: Set(own.first { $0.number == 0 }?.pieces ?? []))
            let out = shelf.delivery(of: version)
            var isTooLarge = false
            for (piece, words) in out.pieces {
                shelf.willSend(piece)
                let answer = await send(.piece(text: text, mac: writer.name, number: piece.number, words: words), link)
                if answer == .tooLarge { isTooLarge = true; break }
                guard answer == .taken else { return answer == .refused }
                link.memory.held[LibraryItem.piece(piece.number, of: text, writer.name, key)]?.digest = piece.digest
            }
            if !isTooLarge {
                let answer = await send(.head(text: text, mac: writer.name, out.head, saved: Int64(now().timeIntervalSince1970)), link)
                if answer == .taken {
                    let address = LibraryItem.head(of: text, writer.name, key)
                    link.memory.held[address]?.clock = version.clock; link.memory.held[address]?.digest = version.digest; link.memory.held[address]?.pieces = out.head.numbers.sorted()
                    if version.isGone { await sweep(text, link) }
                    return true
                }
                guard answer == .tooLarge else { return answer == .refused }
            }
            // This relay takes only smaller ones.
            guard let less = link.relay.size.smaller else { link.state = .refusing("It takes only very short texts."); return true }
            link.relay.size = less
        }
    }

    private enum Answer { case taken, refused, tooLarge, enough }

    private func send(_ item: LibraryItem, _ link: Link) async -> Answer {
        guard let session = link.session else { return .enough }
        await pace(link)
        let address = item.address(key), before = max(link.memory.held[address]?.at ?? 0, link.tried[address] ?? 0)
        // Later than the one before, also when this Mac's clock was set back, and never from the future.
        let time = max(Int64(now().timeIntervalSince1970 + min(0, link.ahead ?? 0)), before + 1)
        guard let event = try? item.event(key, at: time) else { return .refused }
        let old = link.tried[address]
        link.tried[address] = time
        if case .piece = item { link.memory.held[address]?.digest = "" }
        switch await session.publish(event) {
        case .accepted:
            var one = Held(event: event.id.hex, at: time, mac: writer.name, text: "", number: 0, digest: "")
            switch item {
            case .head(let text, _, _, _): one.text = text
            case .piece(let text, _, let number, _): one.text = text; one.number = number
            default: return .taken
            }
            link.memory.held[address] = one
            return .taken
        case .rejected(let why, let isForNow):
            link.tried[address] = old
            if RelayTrial.isTooLarge(why) { return .tooLarge }
            if isForNow { fail(link, .failing(why)); return .enough }
            if ["restricted", "auth-required", "blocked"].contains(where: { why.hasPrefix($0) }) { fail(link, .refusing(why)); return .enough }
            link.state = .refusing(why); return .refused
        case .authenticationRequired(let why): fail(link, .refusing(why)); return .enough
        case .unreachable(let why): await close(link); fail(link, .failing(why)); return .enough
        case .timedOut: await close(link); fail(link, .failing("It doesn’t answer.")); return .enough
        case .cancelled: return .enough
        }
    }

    /// A few at once, then slowly. A relay is a guest house, not a warehouse.
    private func pace(_ link: Link) async {
        let speed = Double(timing.perMinute) / 60
        link.tokens = min(Double(timing.burst), link.tokens + Date().timeIntervalSince(link.filled) * speed)
        if !link.hasBegun { link.tokens = Double(timing.burst) }
        link.hasBegun = true; link.filled = Date()
        if link.tokens < 1 { try? await Task.sleep(for: .seconds((1 - link.tokens) / speed)); link.tokens = 1; link.filled = Date() }
        link.tokens -= 1
    }

    /// The text is over: its pieces may go, on every Mac's shelf.
    private func sweep(_ text: String, _ link: Link) async {
        let addresses = link.memory.held.filter { $0.value.text == text && $0.value.number > 0 }.map(\.key)
        await delete(addresses, link)
    }

    private func delete(_ addresses: [String], _ link: Link) async {
        guard let session = link.session else { return }
        for start in stride(from: 0, to: addresses.count, by: 200) {
            await pace(link)
            let some = Array(addresses[start..<min(start + 200, addresses.count)]), latest = some.compactMap { link.memory.held[$0]?.at }.max() ?? 0
            guard let event = try? LibraryDeletion.event(some, key, at: max(Clock.now(), latest)), case .accepted = await session.publish(event) else { continue }
            for one in some { link.memory.held[one] = nil }
        }
    }

    /// "Take my texts off this relay": deletions, never the word that a text is over.
    public func takeEverythingOff(_ id: String) async -> Bool {
        guard let link = links[id], let url = link.relay.url else { return false }
        await close(link)
        link.memory.looked = nil
        let session = connections.session(url, link.relay.login)
        link.session = session
        for _ in 0..<20 {
            let answer = await session.fetch(RelayFilter(authors: [key.publicKey], kinds: [LibraryItem.kind], limit: 500))
            guard answer.isComplete else { await close(link); return false }
            if answer.events.isEmpty { link.memory = Memory(); remember(link); await close(link); return true }
            for event in answer.events { if let address = event.unsigned.uniqueTag("d") { link.memory.held[address] = Held(event: event.id.hex, at: event.createdAt, mac: "", text: "", number: 1, digest: "") } }
            await delete(answer.events.compactMap { $0.unsigned.uniqueTag("d") }, link)
        }
        await close(link)
        return false
    }

    private func sendCard(_ link: Link) async {
        let time = now().timeIntervalSince1970, wrote = link.memory.held.values.filter { $0.mac == writer.name }.map(\.at).max() ?? 0
        guard time - link.memory.cardSent > 3_600, link.memory.cardSent == 0 || Double(wrote) > link.memory.cardSent, link.session != nil else { return }
        let about = await library.card(), card = LibraryItem.MacCard(mac: writer.name, called: about.called, wrote: wrote, texts: states.values.filter { !$0.version.isInTrash && !$0.version.isGone }.count, drive: about.drive)
        if await send(.card(card), link) == .taken { link.memory.cardSent = time; link.memory.cards[card.mac] = card }
    }

    // MARK: - Reading back

    /// A relay's "true" is not a copy. Only what was fetched on a new connection,
    /// opened and compared counts as kept.
    private func scheduleCheck() {
        guard checking == nil, links.values.contains(where: { !unchecked($0).isEmpty && $0.session != nil }) else { return }
        let pause = timing.readBack
        checking = Task { [weak self] in guard (try? await Task.sleep(for: pause)) != nil else { return }; await self?.readBack() }
    }

    private static let keepsNothing = "It takes texts, but doesn’t give them back."
    private func unchecked(_ link: Link) -> [String] { link.memory.held.filter { $0.value.checked == nil && states[$0.value.text] != nil }.map(\.key) }

    /// - Parameter all: also what was compared before
    public func readBack(all: Bool = false) async {
        defer { checking = nil; tell() }
        await withTaskGroup(of: Void.self) { group in for id in links.keys { group.addTask { await self.readBack(id, all) } } }
    }

    private func readBack(_ id: String, _ all: Bool) async {
        guard let link = links[id], let url = link.relay.url, link.waits == nil else { return }
        let addresses = (all ? link.memory.held.filter { states[$0.value.text] != nil }.map(\.key) : unchecked(link)).sorted()
        guard !addresses.isEmpty else { return }
        let session = connections.session(url, link.relay.login)
        var isMissing = false, isThere = false
        for start in stride(from: 0, to: addresses.count, by: 40) {
            let some = Array(addresses[start..<min(start + 40, addresses.count)])
            let expected = link.memory.held
            let answer = await session.fetch(RelayFilter(authors: [key.publicKey], kinds: [LibraryItem.kind], identifiers: some, limit: 200))
            guard answer.isComplete else { break }
            for address in some {
                guard let one = expected[address], link.memory.held[address] == one else { continue }
                let there = answer.events.filter { $0.unsigned.uniqueTag("d") == address }.max { ($0.createdAt, $1.id.hex) < ($1.createdAt, $0.id.hex) }
                if let there, there.id.hex == one.event, isWhole(there, one) { link.memory.held[address]?.checked = now().timeIntervalSince1970; isThere = true }
                else { link.memory.held[address] = nil; isMissing = true; if let there { await ingest([there], link) } }
            }
        }
        await session.shutDown()
        remember(link)
        guard isMissing else { if isThere { link.broken = 0 }; return }
        link.broken += 1
        // Once can happen. A relay that does it again gets everything anew, but later and later.
        if link.broken > 1 { link.failures = max(link.failures, link.broken); fail(link, .failing(Self.keepsNothing)); scheduleRetry() } else { ask() }
    }

    private func isWhole(_ event: NostrEvent, _ held: Held) -> Bool {
        switch try? LibraryItem(event, key) {
        case .head(_, _, let head, _): head.version.clock == held.clock && head.numbers.sorted() == held.pieces ?? []
        case .piece(_, _, _, let words): Shelf.digest(words) == held.digest
        default: false
        }
    }

    /// Everything once a week, what is younger than that once a day.
    public func checkIfDue() async {
        let time = now().timeIntervalSince1970
        for link in links.values { for (at, one) in link.memory.held where time - (one.checked ?? 0) > (time - Double(one.at) < 7 * 86_400 ? 86_400 : 7 * 86_400) { link.memory.held[at]?.checked = nil } }
        if links.values.contains(where: { !unchecked($0).isEmpty }) { await readBack() }
    }

    // MARK: - Trouble

    private func fail(_ link: Link, _ state: SyncStatus.Relay.State) {
        link.state = state
        let pause = timing.retries[min(link.failures, timing.retries.count - 1)]
        link.failures += 1
        // Not all Macs of the world at the same second.
        link.waits = now().addingTimeInterval(pause.seconds * Double.random(in: 1...1.2))
    }

    private func scheduleRetry() {
        retrying?.cancel(); retrying = nil
        guard isFront, let next = links.values.compactMap(\.waits).min() else { return }
        let pause = max(0.05, next.timeIntervalSince(now()))
        retrying = Task { [weak self] in guard (try? await Task.sleep(for: .seconds(pause))) != nil else { return }; await self?.exchange() }
    }

    private func close(_ link: Link) async {
        link.isLive = false
        link.listening?.cancel(); link.listening = nil
        let session = link.session; link.session = nil
        if link.state == .inStep { link.state = .resting }
        await session?.shutDown()
    }

    private static func file(_ id: String) -> String { Hex.encode(Digests.sha256(Data(id.utf8)).prefix(8)) + ".relay" }
    private func remember(_ link: Link) { try? folder.save(link.memory, to: Self.file(link.relay.id)) }

    // MARK: - Saying how it stands

    private func tell() {
        guard !isStopped else { return }
        updates.yield(current)
    }

    public var current: SyncStatus {
        var out = SyncStatus()
        let texts = states.filter { !$0.value.version.isInTrash && !$0.value.version.isGone }
        out.texts = texts.count; out.mac = writer.name
        var copies: [String: Int] = [:]
        for link in links.values.sorted(by: { $0.relay.address < $1.relay.address }) {
            var one = SyncStatus.Relay(relay: link.relay, state: link.state)
            let heads = Dictionary(grouping: link.memory.held.values.filter { $0.number == 0 }, by: \.text)
            let pieces = Dictionary(link.memory.held.values.filter { $0.number > 0 }.map { ("\($0.text) \($0.mac) \($0.number)", $0) }, uniquingKeysWith: { $1 })
            for (id, state) in texts {
                let same = (heads[id] ?? []).filter { $0.clock == state.version.clock && $0.digest == state.digest }
                if same.isEmpty { one.missing += 1; continue }
                let dates = same.compactMap { head -> Double? in
                    var oldest = head.checked
                    for number in head.pieces ?? [] { guard let mine = oldest, let its = pieces["\(id) \(head.mac) \(number)"]?.checked else { return nil }; oldest = min(mine, its) }
                    return oldest
                }
                guard let date = dates.max() else { continue }
                one.kept += 1; copies[id, default: 0] += 1
                one.checked = min(one.checked ?? .distantFuture, Date(timeIntervalSince1970: date))
            }
            out.relays.append(one)
            out.isBehind = out.isBehind || link.memory.isBehind
            for card in link.memory.cards.values where !out.macs.contains(where: { $0.mac == card.mac && $0.wrote >= card.wrote }) { out.macs.removeAll { $0.mac == card.mac }; out.macs.append(card) }
        }
        out.macs.sort { ($0.called, $0.mac) < ($1.called, $1.mac) }
        out.twice = copies.values.filter { $0 > 1 }.count
        out.lost = lost.sorted(); out.lostNames = states.filter { lost.contains($0.key) }.mapValues(\.version.name)
        out.trash = states.filter { $0.value.version.isInTrash && !$0.value.version.isGone }.mapValues(\.version.name)
        return out
    }

    /// Open places of a text, for the page to show.
    public func places(of id: String) -> [TextMerge.Place] { states[id]?.version.places ?? [] }
    /// The author chose, or gave the text another word for "missing": it comes back from the relays.
    public func bringBack(_ id: String) async {
        if let state = states[id], state.version.isInTrash {
            // Out of the Trash, on every Mac.
            guard var last = await library.ancestors(of: id).base(of: state.version.clock, state.version.clock) else { return }
            last.isInTrash = false
            if await library.put(last, of: id, over: nil) { textChanged(id); await exchange() }
            return
        }
        wanted.insert(id)
        states[id] = nil; try? folder.remove("\(id).json"); lost.remove(id)
        for link in links.values { link.memory.looked = nil }
        startsAnew = true
        await exchange()
    }
    private var wanted: Set<String> = [], wantsMissing = false

    /// Everything that lies on the relays and not here, also into a folder that otherwise only sends.
    public func bringBackMissing() async {
        wantsMissing = true
        for id in lost { states[id] = nil; try? folder.remove("\(id).json") }
        lost = []
        for link in links.values { link.memory.looked = nil }
        startsAnew = true
        await exchange()
    }

    /// The author said so, in the app: the text goes to the Trash on every Mac.
    /// - Parameter words: how it stood when it went, if that is newer than what was sent
    public func throwAway(_ id: String, words: String? = nil) async {
        guard let state = states[id], !state.version.isGone else { return }
        // Its last words are on a relay; only the word "Trash" is added.
        guard let last = if let words { words } else { await library.ancestors(of: id).base(of: state.version.clock, state.version.clock)?.text } else { return }
        var text = SyncedText(SyncedVersion(clock: state.version.clock, name: state.version.name, text: last, side: state.version.side))
        text.edit { $0.isInTrash = true }
        await settle(&text, id)
        lost.remove(id)
        ask()
    }
}

extension Duration { var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 } }
