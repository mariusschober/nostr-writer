import AppKit
import Security
import WriterExport
import WriterFoundation
import WriterStorage

/// The last words of closed documents on their way into the writing history.
/// Closing a window never waits for them; quitting does.
@MainActor
enum HistoryEndings {
    private static var running: [UUID: Task<Void, Never>] = [:]

    static func add(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        running[id] = Task { await work(); running[id] = nil }
    }

    static func wait() async { for ending in Array(running.values) { await ending.value } }
}

/// Application-owned, injected private-store factory. File and key operations
/// stay on this actor; document windows never wait synchronously for it.
actor RecoveryLibrary {
    private var opening: Task<DocumentStore, Error>?
    private var historyOpening: Task<HistoryJournal, Error>?

    init() {}
    init(store: DocumentStore, history: HistoryJournal? = nil) {
        opening = Task { store }
        if let history { historyOpening = Task { history } }
    }

    struct Prepared: Sendable {
        let source: SourceSnapshot
        let record: DocumentCatalogRecord
    }

    func prepare(_ source: SourceSnapshot, url: URL?, parent: SourceSnapshot?, textImport: TextImportReceipt? = nil, title: String? = nil, assets: [ManagedAsset]? = nil, assetFolderBookmark: Data? = nil) async throws -> Prepared {
        let store = try await store()
        let location = url?.standardizedFileURL.resolvingSymlinksInPath().absoluteString
        var record: DocumentCatalogRecord
        var prepared = source
        if let location, let existing = try await store.catalogRecord(at: location) {
            record = existing
            switch try await store.recover(existing.documentID) {
            case .complete(let durable):
                if durable.source.utf8 == source.utf8 {
                    prepared = durable.source
                } else {
                    // Keep an unsaved prior revision as its own recovery entry
                    // before the newly opened file can supersede it.
                    if existing.savedDigest != durable.source.digest {
                        let copy = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: durable.source.utf8)
                        _ = try await store.persist(RecoveryBatch(source: copy, receipts: []))
                        var recovered = DocumentCatalogRecord(documentID: copy.documentID,
                            title: "Recovered \(existing.title)", parent: durable.source)
                        recovered.managedAssets = existing.managedAssets; recovered.assetFolderBookmark = existing.assetFolderBookmark
                        recovered.isOpen = false
                        try await store.saveCatalogRecord(recovered)
                    }
                    guard let next = durable.source.revision.next else { throw ContractError.unsupported("The document revision limit was reached.") }
                    prepared = try SourceSnapshot(documentID: existing.documentID, revision: next, utf8: source.utf8)
                }
            case .absent:
                let previous = Revision(existing.savedRevision ?? 0)
                guard let next = previous.next else { throw ContractError.unsupported("The document revision limit was reached.") }
                prepared = try SourceSnapshot(documentID: existing.documentID, revision: next, utf8: source.utf8)
            case .localPartial, .conflict, .corrupt, .keyUnavailable:
                throw RecoveryKeyError.unavailable("Existing recovery needs review. Your opened file remains editable and no recovery was replaced.")
            }
        } else if let existing = try await store.catalogRecord(for: source.documentID) {
            record = existing
        } else {
            record = DocumentCatalogRecord(documentID: source.documentID,
                                            title: url?.lastPathComponent ?? title ?? "Untitled", location: location, parent: parent)
        }
        if let url {
            record.bookmark = try await ScopedSourceFiles().bookmarkForExplicitSelection(url)
            record.savedRevision = prepared.revision.rawValue; record.savedDigest = prepared.digest
        }
        record.isOpen = true; record.isVisible = true; record.updatedAt = Date().timeIntervalSince1970
        if let textImport { record.textImport = textImport }
        if let assets { record.managedAssets = assets; record.assetFolderBookmark = assetFolderBookmark }
        _ = try await store.persist(RecoveryBatch(source: prepared, receipts: []))
        try await store.saveCatalogRecord(record)
        return Prepared(source: prepared, record: record)
    }

    func recordSave(_ saved: SavedFileRevision, parent: SourceSnapshot?, assets: [ManagedAsset]? = nil, assetFolderBookmark: Data? = nil) async throws {
        let store = try await store()
        var record = try await store.catalogRecord(for: saved.source.documentID)
            ?? DocumentCatalogRecord(documentID: saved.source.documentID, parent: parent)
        record.location = saved.url.standardizedFileURL.resolvingSymlinksInPath().absoluteString
        record.bookmark = try await ScopedSourceFiles().bookmarkForExplicitSelection(saved.url)
        if let newer = try await store.catalogRecord(for: saved.source.documentID),
           let revision = newer.savedRevision, revision > saved.source.revision.rawValue { return }
        record.title = saved.url.lastPathComponent
        record.savedRevision = saved.source.revision.rawValue; record.savedDigest = saved.source.digest
        record.isOpen = true; record.updatedAt = Date().timeIntervalSince1970
        if let assets { record.managedAssets = assets; record.assetFolderBookmark = assetFolderBookmark }
        try await store.saveCatalogRecord(record)
    }

    func recordAssets(_ id: DocumentID, assets: [ManagedAsset], folderBookmark: Data) async throws {
        let store = try await store()
        guard var record = try await store.catalogRecord(for: id) else { throw SourceAccessError.unavailable }
        record.managedAssets = assets; record.assetFolderBookmark = folderBookmark
        try await store.saveCatalogRecord(record)
    }

    func exportOptions(_ id: DocumentID) async throws -> ExportJob.Options? {
        guard let data = try await store().catalogRecord(for: id)?.exportOptions else { return nil }
        return try JSONDecoder().decode(ExportJob.Options.self, from: data)
    }

    func recordExportOptions(_ options: ExportJob.Options, for id: DocumentID) async throws {
        let store = try await store()
        guard var record = try await store.catalogRecord(for: id) else { return }
        record.exportOptions = try JSONEncoder().encode(options)
        try await store.saveCatalogRecord(record)
    }

    func catalogEntries(includeHidden: Bool = false) async throws -> [DocumentCatalogRecord] {
        let store = try await store()
        return try await store.catalogRecords().filter { includeHidden || $0.isVisible }
    }

    func rememberFolder(_ record: DocumentCatalogRecord) async throws {
        guard record.isFolder == true else { throw SourceAccessError.invalidBookmark }
        try await store().saveCatalogRecord(record)
    }

    func hideReference(at url: URL) async throws {
        let store = try await store()
        let location = url.standardizedFileURL.resolvingSymlinksInPath().absoluteString
        var record = try await store.catalogRecord(at: location)
            ?? DocumentCatalogRecord(documentID: DocumentID(), title: url.lastPathComponent, location: location)
        record.isVisible = false; record.isPinned = false
        try await store.saveCatalogRecord(record)
    }

    func pinReference(at url: URL, pinned: Bool) async throws {
        let store = try await store()
        let location = url.standardizedFileURL.resolvingSymlinksInPath().absoluteString
        var record = try await store.catalogRecord(at: location)
            ?? DocumentCatalogRecord(documentID: DocumentID(), title: url.lastPathComponent, location: location)
        // A favourite is library metadata, not a new file-access grant. Keep
        // the existing bookmark; opening an unavailable reference offers Locate.
        record.isPinned = pinned; record.isVisible = true
        try await store.saveCatalogRecord(record)
    }

    func relocateReference(_ id: DocumentID, to resolvedURL: URL) async throws {
        let store = try await store()
        guard var record = try await store.catalogRecord(for: id) else { return }
        record.location = resolvedURL.standardizedFileURL.resolvingSymlinksInPath().absoluteString
        record.bookmark = try await ScopedSourceFiles().bookmarkForExplicitSelection(resolvedURL)
        record.title = resolvedURL.lastPathComponent; record.updatedAt = Date().timeIntervalSince1970
        try await store.saveCatalogRecord(record)
    }

    /// A separate recovery identity survives rolling-checkpoint compaction of
    /// the document that is about to be reverted or replaced.
    func preserveCopy(_ source: SourceSnapshot, title: String) async throws {
        let store = try await store()
        let copy = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: source.utf8)
        _ = try await store.persist(RecoveryBatch(source: copy, receipts: []))
        var record = DocumentCatalogRecord(documentID: copy.documentID, title: title, parent: source)
        if let original = try await store.catalogRecord(for: source.documentID) {
            record.managedAssets = original.managedAssets; record.assetFolderBookmark = original.assetFolderBookmark
        }
        record.isOpen = false
        try await store.saveCatalogRecord(record)
    }

    func recordTrashed(_ id: DocumentID) async throws {
        let store = try await store()
        guard var record = try await store.catalogRecord(for: id) else { throw SourceAccessError.unavailable }
        record.location = nil; record.bookmark = nil; record.isOpen = false; record.isVisible = false
        record.isPinned = false; record.updatedAt = Date().timeIntervalSince1970
        // Retain source, image ownership and historical saved revision metadata.
        try await store.saveCatalogRecord(record)
    }

    func markClosed(_ id: DocumentID) async throws {
        let store = try await store()
        guard var record = try await store.catalogRecord(for: id) else { return }
        record.isOpen = false; record.updatedAt = Date().timeIntervalSince1970
        try await store.saveCatalogRecord(record)
    }

    func recoveredEntries() async throws -> [DocumentCatalogRecord] {
        let store = try await store()
        let records = try await store.catalogRecords()
        let metadata = try await store.allDocumentMetadata()
        let orphans = metadata.filter { entry in !records.contains(where: { $0.documentID == entry.documentID }) }
            .map { DocumentCatalogRecord(documentID: $0.documentID, title: "Recovered document") }
        return (records + orphans).filter { record in
            // Removing a file reference must not hide independently recoverable
            // unsaved writing. It is not the Delete Private History action.
            guard record.documentID != Self.quickPostID,
                  let latest = metadata.first(where: { $0.documentID == record.documentID }) else { return false }
            return record.savedDigest != latest.latestDigest
        }
    }


    func searchCurrentText(_ query: String) async throws -> [DocumentCatalogRecord] {
        guard !query.isEmpty, query.utf8.count <= 4096 else { return [] }
        let store = try await store()
        var result: [DocumentCatalogRecord] = []
        for record in try await store.catalogRecords() where record.isVisible && record.isFolder != true {
            try Task.checkCancellation()
            if record.title.localizedCaseInsensitiveContains(query) { result.append(record) }
            // Search only the current source checkpoint. No deleted revisions,
            // detailed history, keys, or plaintext persistent search index.
            else if case .complete(let current) = try await store.recover(record.documentID),
               current.source.string.localizedCaseInsensitiveContains(query) { result.append(record) }
            if result.count >= 100 { break }
        }
        return result
    }

    /// The one unfinished Quick Post. It lives in the encrypted store like any
    /// other writing, but it isn't a document.
    private static let quickPostID = DocumentID(rawValue: UUID(uuidString: "6E6F7374-7200-4000-8000-717569636B00")!)

    func quickPostDraft() async throws -> SourceSnapshot {
        let store = try await store()
        if case .complete(let current) = try await store.recover(Self.quickPostID) { return current.source }
        return try SourceSnapshot(documentID: Self.quickPostID, revision: Revision(0), utf8: Data())
    }

    /// Returns once the text is durably on disk.
    @discardableResult
    func saveQuickPostDraft(_ text: String) async throws -> SourceSnapshot {
        let current = try await quickPostDraft()
        guard current.string != text else { return current }
        guard let next = current.revision.next else { throw ContractError.unsupported("The draft revision limit was reached.") }
        let source = try SourceSnapshot(documentID: Self.quickPostID, revision: next, utf8: Data(text.utf8))
        _ = try await store().persist(RecoveryBatch(source: source, receipts: []))
        return source
    }

    func recoveredSource(_ id: DocumentID) async throws -> SourceSnapshot {
        let store = try await store()
        guard case .complete(let current) = try await store.recover(id) else {
            throw RecoveryKeyError.unavailable("This recovery needs review and was preserved unchanged.")
        }
        return current.source
    }

    func store(retry: Bool = false) async throws -> DocumentStore {
        if retry, let opening {
            do { return try await opening.value } catch { self.opening = nil }
        }
        if let opening { return try await opening.value }
        let task = Task { try await openStore() }
        opening = task
        return try await task.value
    }

    private func openStore() async throws -> DocumentStore {
        // UI automation uses isolated fixtures. It must never provision a key
        // or write into the normal user's private library.
        guard ApplicationEnvironment.testSuite == nil else {
            throw RecoveryKeyError.unavailable("Recovery is disabled in this isolated interface test.")
        }
        guard let task = SecTaskCreateFromSelf(nil) else {
            throw RecoveryKeyError.unavailable("Recovery needs a valid application signing identity. Save a source file to keep writing safe.")
        }
        let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String]
        let appID = (SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String)
            ?? (SecTaskCopyValueForEntitlement(task, "application-identifier" as CFString, nil) as? String)
        guard let accessGroup = groups?.first ?? appID else {
            throw RecoveryKeyError.unavailable("Encrypted recovery is unavailable in this unsigned development build. Save your document to a file.")
        }
        #if DEBUG
        let environment = "Development"
        let service = "com.mariusschober.nostrwriter.development.recovery"
        #else
        let environment = "Release"
        let service = "com.mariusschober.nostrwriter.recovery"
        #endif
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        let parent = support.appendingPathComponent("NostrWriter", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try await RecoveryBootstrap().open(root: parent.appendingPathComponent(environment, isDirectory: true),
                                                  service: service, accessGroup: accessGroup)
    }

    /// The consented detailed-history journal. It is opened lazily, only when
    /// recording is explicitly on, and shares the recovery installation key.
    func historyJournal() async throws -> HistoryJournal {
        if let historyOpening { return try await historyOpening.value }
        let task = Task { try await openHistory() }
        historyOpening = task
        return try await task.value
    }

    /// Closes the shared detailed-history journal at application termination.
    /// Individual documents must never close it: the store outlives any one
    /// document and is shared by every open session.
    func closeSharedHistoryJournal() async {
        await HistoryEndings.wait()
        guard let historyOpening else { return }
        if let journal = try? await historyOpening.value { await journal.close() }
    }

    private func openHistory() async throws -> HistoryJournal {
        guard ApplicationEnvironment.testSuite == nil else {
            throw RecoveryKeyError.unavailable("Recording is disabled in this isolated interface test.")
        }
        guard let task = SecTaskCreateFromSelf(nil) else {
            throw RecoveryKeyError.unavailable("Recording needs a valid application signing identity.")
        }
        let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String]
        let appID = (SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String)
            ?? (SecTaskCopyValueForEntitlement(task, "application-identifier" as CFString, nil) as? String)
        guard let accessGroup = groups?.first ?? appID else {
            throw RecoveryKeyError.unavailable("Recording is unavailable in this unsigned development build.")
        }
        #if DEBUG
        let environment = "Development"
        let service = "com.mariusschober.nostrwriter.development.recovery"
        #else
        let environment = "Release"
        let service = "com.mariusschober.nostrwriter.recovery"
        #endif
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        let root = support.appendingPathComponent("NostrWriter", isDirectory: true)
            .appendingPathComponent(environment, isDirectory: true)
        return try await RecoveryBootstrap().openHistoryJournal(root: root, service: service, accessGroup: accessGroup)
    }
}

/// One bounded handoff per document, coalescing only replaceable source
/// checkpoints. It never holds detailed capture history or publish intents.
@MainActor
final class DocumentRecovery {
    private let library: RecoveryLibrary
    private let documentID: DocumentID
    private var coordinator: RecoveryCoordinator?
    private var latest: SourceSnapshot
    private var pending: SourceSnapshot?
    private var handoff: Task<Void, Never>?
    private var handoffID: UUID?
    private var monitor: Task<Void, Never>?
    private var metadataHandoff: Task<Void, Never>?
    private var generation = UUID()
    private var stopped = false
    private(set) var message = "Preparing recovery…"
    private(set) var hasFailure = false
    var didChange: (() -> Void)?

    init(source: SourceSnapshot, library: RecoveryLibrary) {
        self.latest = source; self.documentID = source.documentID; self.library = library
        attach(retry: false)
    }

    func observe(_ source: SourceSnapshot) {
        guard !stopped, source.documentID == documentID else { return }
        let changed = source != latest
        latest = source; pending = source
        if changed, !hasFailure {
            say("Recovery pending")
        }
        drain()
    }

    func retry() { attach(retry: true) }

    /// Windows are only redrawn for news, not every second and not on every key.
    private func say(_ text: String, always: Bool = false) {
        guard always || text != message else { return }
        message = text
        didChange?()
    }

    private func attach(retry: Bool) {
        guard !stopped else { return }
        let current = UUID(); generation = current
        monitor?.cancel(); handoff?.cancel()
        let token = UUID(); handoffID = token
        hasFailure = false; message = "Preparing recovery…"; didChange?()
        handoff = Task { [weak self, library] in
            do {
                let store = try await library.store(retry: retry)
                guard let self, !self.stopped, !Task.isCancelled, current == self.generation else { return }
                if self.coordinator == nil {
                    // Start before the one-second durability bound, leaving
                    // time for encryption, SQLite commit and disk flushing.
                    self.coordinator = try RecoveryCoordinator(documentID: self.documentID, persistence: store,
                                                               checkpointInterval: .milliseconds(500))
                }
                if retry { await self.coordinator?.retry() }
                guard !self.stopped, !Task.isCancelled, current == self.generation else { return }
                self.pending = self.latest
                self.finishHandoff(token)
                self.drain()
                self.startMonitor()
            } catch {
                guard let self, current == self.generation else { return }
                self.finishHandoff(token)
                if !self.stopped, !Task.isCancelled { self.fail(error) }
            }
        }
    }

    private func drain() {
        guard !stopped, handoff == nil, let coordinator else { return }
        let token = UUID(), current = generation
        handoffID = token
        handoff = Task { [weak self] in
            guard let self else { return }
            while let source = self.pending, !Task.isCancelled, !self.stopped, current == self.generation {
                self.pending = nil
                do { try await coordinator.observe(source) }
                catch {
                    if !self.stopped, !Task.isCancelled, current == self.generation { self.fail(error) }
                    break
                }
            }
            self.finishHandoff(token)
        }
    }

    private func startMonitor() {
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let coordinator = self?.coordinator else { return }
                let state = await coordinator.state()
                guard !Task.isCancelled else { return }
                if let error = state.lastFailure { self?.fail(error) }
                else {
                    let hadFailure = self?.hasFailure == true
                    self?.hasFailure = false
                    let currentIsDurable = state.isDurablyRecovered && state.memoryRevision == self?.latest.revision
                        && state.memoryDigest == self?.latest.digest
                    self?.say(currentIsDurable ? "Recovery up to date" : "Recovery pending", always: hadFailure)
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func flush(_ source: SourceSnapshot, boundary: ObservationBoundary) async throws {
        guard !stopped else { throw CancellationError() }
        // An earlier boundary must not replace a newer pending edit while the
        // store is opening. The actor flushes its latest admitted revision.
        if source.revision >= latest.revision { observe(source) }
        try await waitForHandoff()
        guard let coordinator else { throw RecoveryKeyError.unavailable(message) }
        do { _ = try await coordinator.flushLatest(atBoundary: boundary) }
        catch { fail(error); throw error }
        await metadataHandoff?.value
    }

    func acknowledgeSave(_ saved: SavedFileRevision, parent: SourceSnapshot?, assets: [ManagedAsset]? = nil, assetFolderBookmark: Data? = nil) {
        guard !stopped else { return }
        // Save status belongs to WriterDocument. A recovery failure cannot turn
        // a completed ordinary file save into an unsaved-file claim.
        let previous = metadataHandoff
        metadataHandoff = Task { [weak self] in
            guard let self else { return }
            await previous?.value
            do {
                try await self.waitForHandoff()
                _ = try await self.coordinator?.acknowledgeSavedFile(saved)
                try await self.library.recordSave(saved, parent: parent, assets: assets, assetFolderBookmark: assetFolderBookmark)
            }
            catch { if !self.stopped { self.fail(error) } }
        }
    }

    private func finishHandoff(_ token: UUID) {
        guard handoffID == token else { return }
        handoff = nil; handoffID = nil
    }

    private func waitForHandoff() async throws {
        let current = generation
        while let pendingHandoff = handoff, let token = handoffID {
            try Task.checkCancellation()
            guard !stopped, current == generation else { throw CancellationError() }
            await pendingHandoff.value
            try Task.checkCancellation()
            guard !stopped, current == generation else { throw CancellationError() }
            // Awaiting an already-completed task need not yield the main actor.
            // Retire exactly that task instead of spinning on a stale reference.
            finishHandoff(token)
        }
    }

    func stop() {
        stopped = true; generation = UUID(); pending = nil
        monitor?.cancel(); monitor = nil
        handoff?.cancel(); handoff = nil; handoffID = nil
    }
    deinit { monitor?.cancel(); handoff?.cancel() }

    private func fail(_ error: Error) {
        hasFailure = true
        if let keyError = error as? RecoveryKeyError {
            switch keyError {
            case .missing: message = "Recovery key is missing. Existing recovery was preserved. Save a source file."
            case .denied(let reason), .locked(let reason), .unavailable(let reason): message = reason
            }
        } else {
            message = "Recovery is unavailable. Your text is still editable; save it to a file."
        }
        didChange?()
    }
}

/// A lifecycle request stops waiting after a few seconds. Cancellation does not
/// roll back a store commit already in progress and never reports it as durable.
@MainActor
private final class RecoveryDeadlineState {
    var worker: Task<Void, Never>?
    var timer: Task<Void, Never>?
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }

    func finish(_ result: Result<Void, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        worker?.cancel(); timer?.cancel(); worker = nil; timer = nil
        continuation.resume(with: result)
    }
}

@MainActor
enum RecoveryDeadline {
    static func run(seconds: Double = 5, _ operation: @escaping @MainActor () async throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let request = RecoveryDeadlineState(continuation)
            request.worker = Task {
                do { try await operation(); request.finish(.success(())) }
                catch { request.finish(.failure(error)) }
            }
            request.timer = Task {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                request.finish(.failure(RecoveryKeyError.unavailable("Recovery did not finish in time. Keep this document open or save it to a file.")))
            }
        }
    }
}
