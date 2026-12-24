import AppKit
import IOKit.ps
import Network
import WriterFoundation
import WriterNostr
import WriterStorage

/// The author's texts on relays of their choice, closed with a key of their own,
/// and on their other Macs. Nothing here is between the author and the file.
@MainActor
final class SecondCopy: ObservableObject {
    struct Settings: Codable, Equatable {
        var isOn = false
        var relays: [SyncRelay] = []
        /// Folders beside home that go along too.
        var folders: [String] = []
        var askedAt: Double?, printedAt: Double?, triedAt: Double?, sheetOfferedAt: Double?, sheetPutOffAt: Double?
        /// When everything last lay on some relay.
        var inStepAt: Double?
        /// The key before this one goes ninety days after this.
        var newKeyAt: Double?
        /// Missing files the author was asked about.
        var askedAbout: [String] = []
        init() {}
        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            isOn = try box.decodeIfPresent(Bool.self, forKey: .isOn) ?? false
            relays = try box.decodeIfPresent([SyncRelay].self, forKey: .relays) ?? []
            folders = try box.decodeIfPresent([String].self, forKey: .folders) ?? []
            askedAbout = try box.decodeIfPresent([String].self, forKey: .askedAbout) ?? []
            func date(_ key: CodingKeys) throws -> Double? { try box.decodeIfPresent(Double.self, forKey: key) }
            (askedAt, printedAt, triedAt, sheetOfferedAt, sheetPutOffAt, inStepAt, newKeyAt) = try (date(.askedAt), date(.printedAt), date(.triedAt), date(.sheetOfferedAt), date(.sheetPutOffAt), date(.inStepAt), date(.newKeyAt))
        }
    }

    enum Problem: Error, LocalizedError {
        case keyIsMissing, unavailable(String)
        var errorDescription: String? {
            switch self {
            case .keyIsMissing: "The key to the copies isn’t on this Mac. The recovery sheet has it."
            case .unavailable(let why): "The Keychain doesn’t answer: \(why)"
            }
        }
    }

    /// For tests: another network, another Mac.
    @MainActor
    struct World {
        var transport: any RelayTransport = WebSocketTransport()
        var asking: any RelayAsking = RelayInformation()
        var timing = LibrarySync.Timing()
        var machine = SecondCopy.machine
        var isInFront: @MainActor () -> Bool = { NSApp?.isActive ?? true }
    }

    @Published private(set) var settings = Settings() { didSet { if settings != oldValue { write() } } }
    @Published private(set) var status = SyncStatus()
    /// The key isn't in the Keychain although copies exist. Another one is never made silently.
    @Published private(set) var isKeyMissing = false
    @Published private(set) var isChecking = false
    /// What another folder app does with home already.
    @Published private(set) var drive: String?

    unowned let desk: WriterDesk
    let shelf: any LibraryKeyShelf
    var world = World()
    /// Signs a login with the author's name, where they allowed it.
    var name: NameLogin?
    /// The name itself, to ask with.
    var nameLabel: () -> String? = { nil }
    private(set) lazy var library = DeskLibrary(desk: desk, copy: self)
    private var sync: LibrarySync?
    private var listening: Task<Void, Never>?, resting: Task<Void, Never>?, changing: Task<Void, Never>?
    private var network: NWPathMonitor?, path: String?, isExpensive = false
    private var isFront = false, checkedAt = 0.0
    private let file: URL

    init(desk: WriterDesk, shelf: any LibraryKeyShelf) {
        (self.desk, self.shelf) = (desk, shelf)
        file = desk.folder.appending(path: "Sync/Settings.json", directoryHint: .notDirectory)
        settings = (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: file))) ?? .init()
    }

    private func write() {
        guard !desk.isClosed else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(settings).write(to: file, options: .atomic)
    }

    var isOn: Bool { settings.isOn }

    // MARK: - The key

    private func readKey() throws -> LibraryKey? {
        do {
            if let bytes = try shelf.read() { return try LibraryKey(bytes: Array(bytes)) }
            // The app ended while one key took the place of another.
            guard settings.isOn, let before = try shelf.older.read() else { return nil }
            try shelf.keep(before)
            return try LibraryKey(bytes: Array(before))
        } catch { throw Problem.unavailable(error.localizedDescription) }
    }

    private var wasEverClosed: Bool { settings.isOn || FileManager.default.fileExists(atPath: desk.folder.appending(path: "Versions/\(VersionStore.sealedKey)").path) }

    /// The key of the library. Made here only if nothing was ever closed with one.
    func key() throws -> LibraryKey {
        if let key = try readKey() { isKeyMissing = false; return key }
        guard !wasEverClosed else { isKeyMissing = true; throw Problem.keyIsMissing }
        let new = LibraryKey.make()
        try put(new)
        return new
    }

    private func put(_ new: LibraryKey) throws {
        do {
            if let old = try shelf.read(), try LibraryKey(bytes: Array(old)) != new {
                // It stays for ninety days, should the new sheet get lost at once.
                try shelf.older.forget(); try shelf.older.keep(old)
                settings.newKeyAt = Date().timeIntervalSince1970
                try shelf.forget()
            }
            try shelf.keep(new.withBytes { Data($0) })
        } catch { throw Problem.unavailable(error.localizedDescription) }
        isKeyMissing = false
    }

    // MARK: - Beginning and ending

    /// Once the first page is on the screen, and never before.
    func begin() {
        guard settings.isOn else {
            // The versions may wait for a key all the same.
            Task { isKeyMissing = await desk.versions.isKeyMissing }
            return
        }
        Task { await start() }
        if let since = settings.newKeyAt, Date().timeIntervalSince1970 - since > 90 * 86_400 { try? shelf.older.forget(); settings.newKeyAt = nil }
    }

    private func start() async {
        guard sync == nil, settings.isOn, !desk.isQuitting, !desk.isClosed, let key = try? key() else { return }
        lookForDrive()
        let connections = LibraryConnections(key: key, transport: world.transport, name: name)
        guard let folder = try? DurableFolder(desk.folder.appending(path: "Sync", directoryHint: .isDirectory)),
              let new = try? LibrarySync(key: key, folder: folder, library: library, connections: connections, asking: world.asking, machine: world.machine, timing: world.timing) else { return }
        sync = new
        listening = Task { [weak self] in for await status in new.status { self?.heard(status) } }
        watchNetwork()
        await desk.versions.seal(with: key)
        await new.use(settings.relays)
        if world.isInFront() { stepForward() }
    }

    private func stop() async {
        listening?.cancel(); listening = nil; resting?.cancel(); changing?.cancel()
        network?.cancel(); network = nil; path = nil
        let old = sync
        sync = nil; status = SyncStatus(); isChecking = false
        await old?.stop()
    }

    private func again() async { await stop(); await start() }

    /// Before the app ends: what is unsent gets three seconds, the rest goes next time.
    func finish() async {
        guard let sync else { return }
        try? await Deadline.run(seconds: 3) { await sync.stepBack() }
        await stop()
    }

    func stepForward() {
        isFront = true; resting?.cancel()
        guard let sync else { return }
        Task { await sync.stepForward() }
        checkIfDue()
    }

    func stepBack() {
        guard isFront else { return }
        isFront = false
        guard let sync else { return }
        // Every page was asked to save itself a moment ago.
        resting = Task {
            await sync.stepBack()
            guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
            await sync.rest()
        }
    }

    func wokeUp() { guard let sync, isFront else { return }; Task { await sync.lookAgain() } }

    private func watchNetwork() {
        guard network == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let now = path.status == .satisfied ? path.availableInterfaces.first?.name ?? "" : nil, costs = path.isExpensive || path.isConstrained
            MainActor.assumeIsolated {
                guard let self else { return }
                let isNew = self.network != nil && self.hasSeenPath && now != nil && now != self.path
                (self.path, self.isExpensive, self.hasSeenPath) = (now, costs, true)
                if isNew { self.wokeUp() }
            }
        }
        monitor.start(queue: .main)
        network = monitor
    }
    private var hasSeenPath = false

    /// Fetching everything back costs something, so only on power and on a network that is free.
    private func checkIfDue() {
        let now = Date().timeIntervalSince1970
        guard let sync, now - checkedAt > 3_600, !isExpensive, Self.isOnPower, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        checkedAt = now
        Task { try? await Task.sleep(for: .seconds(30)); if self.sync === sync { await sync.checkIfDue() } }
    }

    private static var isOnPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return kind as String == kIOPSACPowerValue
    }

    /// Different on every Mac, and the same after every start.
    private static var machine: String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? "unknown"
    }

    // MARK: - What the app says

    /// A page or the notes beside it were saved.
    func changed(_ number: UUID) { guard let sync else { return }; Task { await sync.textChanged(number.uuidString) } }

    /// The keeper looked and something in the folder is new.
    func filesChanged() {
        guard let sync else { return }
        let before = changing
        changing = Task { await before?.value; for id in await library.news() { await sync.textChanged(id) } }
    }

    func threwAway(_ number: UUID, words: String) { guard let sync else { return }; Task { await sync.throwAway(number.uuidString, words: words) } }

    func rested() { guard let sync else { return }; Task { await sync.rested() } }

    private func lookForDrive() { let now = FolderTravel.drive(of: desk.home); if now != drive { drive = now } }
    func homeChanged() { guard settings.isOn else { return }; Task { await again() } }

    private func heard(_ new: SyncStatus) {
        status = new
        if new.relays.contains(where: { $0.missing == 0 && $0.state == .inStep }) {
            let now = Date().timeIntervalSince1970
            if now - (settings.inStepAt ?? 0) > 60 { settings.inStepAt = now }
        }
        let known = settings.askedAbout.filter(new.lost.contains)
        if known != settings.askedAbout { settings.askedAbout = known }
        // The relay's own limits were learned on the way.
        for window in NSApp?.windows ?? [] { (window.windowController as? WriterWindowController)?.secondCopyChanged() }
    }

    // MARK: - Relays

    func connections() throws -> LibraryConnections { LibraryConnections(key: try key(), transport: world.transport, name: name) }

    /// Tries before it promises: writes, comes back, reads, compares, deletes. Only then is it one of the author's relays.
    func add(_ address: String, mayUseName: Bool = false) async throws -> RelayTrial.Outcome {
        let address = (try? RelaySettings.normalized(address)) ?? address
        let outcome = await RelayTrial.run(address, try connections(), asking: world.asking, mayUseName: mayUseName).0
        if case .works(let relay) = outcome {
            settings.relays = settings.relays.filter { $0.id != relay.id } + [relay]
            let isFirst = !settings.isOn
            settings.isOn = true
            if isFirst || sync == nil { await start() } else { await sync?.use(settings.relays) }
        }
        return outcome
    }

    /// The same relay with another login or smaller pieces.
    func change(_ relay: SyncRelay, _ body: (inout SyncRelay) -> Void) async {
        guard let place = settings.relays.firstIndex(where: { $0.id == relay.id }) else { return }
        body(&settings.relays[place])
        await sync?.use(settings.relays)
        tryNow()
    }

    func leave(_ relay: SyncRelay) async {
        settings.relays.removeAll { $0.id == relay.id }
        await sync?.use(settings.relays)
    }

    /// Asks the relay to delete everything, and doesn't come back to it.
    func takeOff(_ relay: SyncRelay) async -> Bool {
        guard let sync else { return false }
        guard await sync.takeEverythingOff(relay.id) else { return false }
        await leave(relay)
        return true
    }

    /// Everything stays where it is, here and there. It only stops.
    func switchOff() async { settings.isOn = false; await stop() }
    func switchOn() async { settings.isOn = true; await start() }

    func alsoTake(_ folder: URL, _ isOn: Bool) {
        let path = folder.standardizedFileURL.path
        settings.folders = settings.folders.filter { $0 != path } + (isOn ? [path] : [])
        if let sync { Task { await sync.exchange() } }
    }

    func checkNow() async {
        guard let sync, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        await sync.checkEverything()
        await sync.readBack(all: true)
    }

    func tryNow() { if let sync { Task { await sync.lookAgain() } } }

    /// The library's own public name. A relay with a list of guests can have it on that list.
    var publicName: String? { try? key().publicKey.npub }

    /// Texts that lie on the relays and not here.
    func bringBackMissing() async { await sync?.bringBackMissing(); desk.keeper.begin() }
    func bringBack(_ id: String) async { settings.askedAbout.removeAll { $0 == id }; await sync?.bringBack(id); desk.keeper.begin() }
    func throwAwayEverywhere(_ id: String) async { await sync?.throwAway(id) }
    func putOff(_ ids: [String]) { settings.askedAbout = Array(Set(settings.askedAbout + ids)) }

    // MARK: - The sheet

    func sheet() throws -> RecoverySheet { RecoverySheet(key: try key(), relays: settings.relays.map(\.address)) }
    func wasPrinted() { settings.printedAt = Date().timeIntervalSince1970 }
    func wasTried() { settings.triedAt = Date().timeIntervalSince1970 }
    func sheetWasPutOff() { settings.sheetPutOffAt = settings.sheetOfferedAt; settings.sheetOfferedAt = Date().timeIntervalSince1970 }

    /// What lies on these relays under the key of a sheet.
    func look(with sheet: RecoverySheet, mayUseName: Bool) async -> (found: LibraryRestore.Found, relays: [SyncRelay], wantsName: Bool) {
        let connections = LibraryConnections(key: sheet.key, transport: world.transport, name: name)
        var good: [SyncRelay] = [], wantsName = false, problems: [String: String] = [:]
        for address in sheet.relays {
            switch await RelayTrial.run(address, connections, asking: world.asking, mayUseName: mayUseName).0 {
            case .works(let relay): good.append(relay)
            case .wantsName: wantsName = true; problems[address] = "It wants to know who is asking."
            case .refuses(let why), .unreachable(let why): problems[address] = why; good.append(SyncRelay(address: address))
            case .givesNothingBack: good.append(SyncRelay(address: address))
            case .wantsPayment: problems[address] = "It wants to be paid first."; good.append(SyncRelay(address: address))
            case .wrongClock(let ahead): problems[address] = CopiesWords.clock(ahead)
            }
        }
        var found = await LibraryRestore.look(good, connections)
        found.problems.merge(problems) { $1 }
        return (found, good.filter { found.problems[$0.address] == nil }, wantsName)
    }

    /// This Mac joins the library of the sheet. Texts that are here already go out under its key too.
    func join(_ sheet: RecoverySheet, _ relays: [SyncRelay]) async throws {
        await stop()
        try put(sheet.key)
        settings.relays = settings.relays.filter { one in !relays.contains { $0.id == one.id } } + relays
        settings.isOn = true
        // Whoever typed the sheet has it.
        settings.triedAt = Date().timeIntervalSince1970; settings.printedAt = settings.printedAt ?? settings.triedAt
        await desk.versions.tryAgain()
        await start()
    }

    /// The sheet is lost or a Mac was stolen: everything goes out anew, and what lay there is deleted.
    func makeNewKey() async throws {
        let old = try readKey(), new = LibraryKey.make(), relays = settings.relays
        await stop()
        try put(new)
        settings.printedAt = nil; settings.triedAt = nil; settings.sheetOfferedAt = nil; settings.sheetPutOffAt = nil
        await start()
        if !settings.isOn { await desk.versions.tryAgain(); await desk.versions.seal(with: new) }
        guard let old, let sync else { return }
        let connections = LibraryConnections(key: old, transport: world.transport, name: name)
        Task {
            // First the new copy, then the old one goes.
            await sync.exchange()
            for relay in relays { _ = await LibraryRestore.takeOff(relay, connections) }
        }
    }

    // MARK: - Asking

    /// Once, after the first thousand words, and never again after a no.
    func shouldAsk(words: Int) -> Bool { !settings.isOn && settings.askedAt == nil && words >= 1_000 }
    func wasAsked() { settings.askedAt = Date().timeIntervalSince1970 }

    /// After the first relay works, and once more a week later.
    var shouldOfferSheet: Bool {
        guard settings.isOn, settings.printedAt == nil, settings.triedAt == nil, status.relays.contains(where: { $0.kept > 0 }) else { return false }
        guard let last = settings.sheetOfferedAt else { return true }
        return settings.sheetPutOffAt == nil && Date().timeIntervalSince1970 - last > 7 * 86_400
    }

    let thisMac = Host.current().localizedName ?? "Mac"
    /// The other one by its name, if there is only one.
    var otherMac: String? { let others = status.macs.filter { $0.mac != status.mac }; return others.count == 1 ? others[0].called : nil }
}
