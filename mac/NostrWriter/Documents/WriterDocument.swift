import AppKit
import WriterExport
import WriterFoundation
import WriterStorage
import os

/// One quiet sentence below the page, for what the author should know, and the
/// one thing they can do about it.
struct PageNotice {
    var text: String
    var action: String?
    var perform: (@MainActor () -> Void)?
    /// A problem stays until it is solved, everything else until the next one.
    var isProblem = false
}

/// A text and its file. The file is the safety net: it is written by itself
/// soon after every change, and nobody is ever asked whether to save.
@MainActor
final class WriterDocument: NSDocument {
    // Also declare the concrete source types on the document class so native
    // file operations remain defined when hosted without the application plist.
    nonisolated override class var readableTypes: [String] { ["net.daringfireball.markdown", "public.plain-text"] }
    nonisolated override class var writableTypes: [String] { readableTypes }
    nonisolated override class func isNativeType(_ type: String) -> Bool { readableTypes.contains(type) }
    static let markdown = "net.daringfireball.markdown"

    // NSDocument may call read on its loading executor. This buffer only transfers
    // decoded source into the main-actor live editor; no UI or capture state lives here.
    private nonisolated let loadedBytes = OSAllocatedUnfairLock(initialState: Data())
    private(set) var documentID = DocumentID()
    var desk = WriterDesk.current
    /// What the app remembers about this text beside its words.
    var note = WriterMemory.Note()
    var hasFile: Bool { savedFile != nil }
    /// Words of an earlier version come back; they are no news from another app.
    private(set) var isPuttingBack = false
    func puttingBack(_ body: () -> Void) { isPuttingBack = true; defer { isPuttingBack = false }; body() }
    /// A passage is laid beside on purpose, so it isn't kept a second time.
    private(set) var isParking = false
    func parking(_ body: () -> Void) { isParking = true; defer { isParking = false }; body() }
    private var selectedScope: SelectedSourceLease?
    private(set) var derivedFrom: SourceSnapshot?
    private(set) var session: DocumentSession?
    private(set) var savedFile: SavedFileRevision?
    /// What others who write into the file can have seen of this text.
    private var fileMemory: OpenFileMemory?
    private(set) var isSavingSource = false
    private(set) var saveFailed = false
    private var writeSnapshot: SourceSnapshot?
    private var saveChangeToken: Any?
    private nonisolated let writingBytes = OSAllocatedUnfairLock<SourceSnapshot?>(initialState: nil)
    /// The number the file being written gets.
    private nonisolated let writingNumber = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    private nonisolated let expectedDiskBytes = OSAllocatedUnfairLock<(URL, Data)?>(initialState: nil)
    lazy var fileLifecycle = DocumentFileLifecycle(document: self)
    lazy var assets = DocumentAssets(document: self)
    private var preparedAssets: DocumentAssets.PreparedSave?
    private var saveMovesPictures = false
    private struct QueuedSave {
        let url: URL
        let type: String
        let operation: NSDocument.SaveOperationType
        var completions: [(Error?) -> Void]
    }
    private var queuedSaves: [QueuedSave] = []
    private var saveWaiters: [CheckedContinuation<Void, Never>] = []
    private var lifecycleBusy = false
    private var lifecycleWaiters: [CheckedContinuation<Void, Never>] = []
    var isLifecycleTransitionActive: Bool { lifecycleBusy }
    var nostr: NostrCenter? { (NSApp.delegate as? AppDelegate)?.nostr }
    lazy var focus: FocusCenter? = (NSApp.delegate as? AppDelegate)?.focus
    var isFocusLocked: Bool { focus.map { $0.isLocked && $0.isRunning(in: self) } ?? false }
    /// Every accepted edit, for the word goal of a focus session.
    var onReceipt: ((MutationReceipt) -> Void)?
    /// What Nostr knows about this document. Empty until the author uses it.
    var nostrStatus = NostrDocumentStatus()
    var notice: PageNotice? { didSet { refreshWindows() } }

    // MARK: Saving by itself

    private var clock = AutosaveClock()
    private var moments = VersionMoments()
    /// When the caret last moved without its place being noted.
    private var caretMovedAt: Double?
    /// The one timer: it waits for the next thing to do and never repeats.
    private var timer: Task<Void, Never>?
    private(set) var timerDue = Double.infinity
    /// A name the text came with, before it has a file.
    private var wantedName: String?
    /// A folder the text would like to live in, before it has a file.
    private var wantedFolder: URL?
    /// Words that need no file, because the author threw their file away.
    private var abandoned: Data?
    /// Where the file was before its folder disappeared.
    private var lostFile: SavedFileRevision?
    private var hasHadFile = false
    /// A save is on its way, so the timer needn't think of one.
    private var savesSoon = false
    /// The number a file had until the app recognised it.
    private var provisional: DocumentID?
    /// Finds out whether a file without a number is a text the app knows.
    private var settling: Task<Void, Never>?
    private var isMovingFile = false
    private var firstLineChanged = false
    private var sentence: (start: Int, text: String)?
    private(set) var isClosed = false
    private var closing: Task<Bool, Never>?

    // MARK: Consented detailed local history (Stage 03)
    //
    // Detailed history is separate from the file and from earlier versions. It
    // is gated by explicit consent, opened lazily and retained until the owner
    // deletes it. A failure here never blocks writing.
    let consent = RecordingConsent()
    private(set) var historyJournal: HistoryJournal?
    private(set) var historyEpoch: CaptureEpoch?
    private(set) var historyError: String?
    private(set) var historyRetention: HistoryRetentionState = .healthy
    static let recordingStateDidChange = Notification.Name("WriterDocumentRecordingStateDidChange")
    private(set) var recordingState: RecordingState = .off {
        didSet {
            guard recordingState != oldValue else { return }
            // One authoritative state. The session's completeness decision must
            // never disagree with what the inspector and menus show.
            session?.recordingState = recordingState
            NotificationCenter.default.post(name: Self.recordingStateDidChange, object: self)
        }
    }
    private(set) var annotations: [SourceAnnotation] = []
    /// Observed cause of every mutation in this session, so the inspector can
    /// show real provenance categories rather than a verdict. A capture gap is
    /// counted as unsupported input, never as direct typing.
    private(set) var originTally: [EditOriginCategory: Int] = [:]
    /// Edits wait here as they happened; they become records at the next save.
    private var pendingHistory: [ObservedEdit] = []
    /// Edits made in the moment between turning recording on and the journal opening.
    private var historyBeforeAttachment: [ObservedEdit] = []
    /// Annotations moved with the text and are not written yet.
    private var annotationsMoved = false
    /// The id of the most recent edit record that the journal acknowledged
    /// (transaction committed). Used to hand out a real durable boundary handle
    /// instead of a freshly invented UUID.
    private(set) var lastFlushedRecordID: UUID?
    private var historyFlush: Task<Void, Never>?
    private var historyAttachment: Task<Void, Never>?
    private var recordingPaused = false
    private var observesConsentChange = false
    private var hasBeganEpoch = false

    var sourceBytes: Data { session?.snapshot.utf8 ?? loadedBytes.withLock { $0 } }
    /// The text on its page, whether a window shows it or not.
    private(set) var pageController: PageController?
    /// The window that shows this text now.
    var shownIn: WriterWindowController? { windowControllers.first as? WriterWindowController }

    // MARK: - What AppKit leaves to us

    // AppKit then never asks about closing. When it saves is our own clock's
    // business, and earlier versions are our own as well.
    // It also asks from the queue it writes on, so none of this may need the main actor.
    nonisolated override class var autosavesInPlace: Bool { true }
    nonisolated override class var autosavesDrafts: Bool { false }
    nonisolated override class var preservesVersions: Bool { false }
    override func scheduleAutosaving() {}
    override func checkAutosavingSafety() throws {}
    override func autosave(withImplicitCancellability: Bool, completionHandler: @escaping (Error?) -> Void) {
        Task { completionHandler(await saveNow() ? nil : CocoaError(.userCancelled)) }
    }

    // MARK: - Opening

    override func makeWindowControllers() {
        guard openPage() != nil else { return }
        addWindowController(WriterWindowController(writerDocument: self))
        desk.noteSession()
        refreshWindows()
    }

    /// A text that rests without a window gets one again.
    override func showWindows() {
        if windowControllers.isEmpty { makeWindowControllers() }
        super.showWindows()
    }

    /// The page of this text, made when it is wanted for the first time.
    @discardableResult
    func openPage(dictationGate: DictationGate = .live) -> PageController? {
        if let pageController { return pageController }
        guard !isClosed else { return nil }
        let bytes = loadedBytes.withLock { $0 }
        var candidate: UUID?
        if session == nil {
            if let fileURL {
                let known = desk.number(at: fileURL, digest: SourceSnapshot.sha256(bytes))
                documentID = DocumentID(rawValue: known.number); candidate = known.candidate
                note = desk.note(known.number)
            }
            do { session = DocumentSession(snapshot: try SourceSnapshot(documentID: documentID, revision: Revision(0), utf8: bytes)) }
            catch { presentError(error); return nil }
        }
        let page = PageController(writerDocument: self, dictationGate: dictationGate)
        pageController = page
        page.loadViewIfNeeded()
        observeConsentChangesIfNeeded()
        followNostr()
        if let source = session?.snapshot, let fileURL {
            savedFile = SavedFileRevision(source: source, url: fileURL); hasHadFile = true
            fileMemory = OpenFileMemory(opened: source.utf8)
            if let candidate { settleNumber(candidate, words: source) }
            else { desk.remember(source.documentID.rawValue, at: fileURL, digest: source.digest) }
        }
        page.goBack(to: note)
        if candidate == nil { beginSources(bytes) }
        if note.aside != nil { changeAside { $0.tidy(now: Date().timeIntervalSince1970) } }
        if savedFile != nil { Task { await fileLifecycle.takeInPutAside() } }
        return page
    }

    /// Write, Revise or Publish: where the author was with this text.
    var place: WriterPlace {
        get { note.place.flatMap(WriterPlace.init) ?? .write }
        set {
            guard newValue != place else { return }
            note.place = newValue == .write ? nil : newValue.rawValue
            if savedFile != nil { keepNote() }
        }
    }

    /// A file came back without its number, by mail or from Git. It is the text
    /// the app knew at this place if at least half of its sentences are.
    private func settleNumber(_ candidate: UUID, words: SourceSnapshot) {
        provisional = words.documentID
        settling = Task { [desk] in
            let last = await desk.versions.lastText(of: candidate).map { String(decoding: $0, as: UTF8.self) }
            let number = await Task.detached {
                TextNumber.settle(found: nil, place: URL(filePath: "/"), knownPlace: nil, atPlace: (candidate, last), text: words.string)
            }.value
            if number == candidate {
                while isSavingSource { await awaitSourceSaves() }
                take(DocumentID(rawValue: number))
                let words = note
                note = desk.note(number)
                if let selection = words.selection { note.selection = selection; note.firstVisible = words.firstVisible } else { pageController?.goBack(to: note) }
            }
            if let opened = words.utf8 as Data? { beginSources(opened) }
            if let savedFile { desk.remember(documentID.rawValue, at: savedFile.url, digest: savedFile.source.digest) }
        }
    }

    /// Only the number changes. Page, undo and everything typed meanwhile stay.
    private func take(_ number: DocumentID) {
        guard let current = session?.snapshot, current.documentID != number,
              let same = try? SourceSnapshot(documentID: number, revision: current.revision, utf8: current.utf8) else { return }
        documentID = number
        session = DocumentSession(snapshot: same)
        session?.recordingState = recordingState
        if let saved = savedFile, let source = try? SourceSnapshot(documentID: number, revision: saved.source.revision, utf8: saved.source.utf8) {
            savedFile = SavedFileRevision(source: source, url: saved.url)
        }
        followHistoryToCurrentDocument()
        refreshNostr()
    }

    func awaitNumber() async { await settling?.value }

    /// Fills a new document with words that have no file yet.
    func begin(with source: SourceSnapshot, name: String? = nil, parent: SourceSnapshot? = nil) {
        documentID = source.documentID
        let bytes = source.utf8; loadedBytes.withLock { $0 = bytes }
        session = DocumentSession(snapshot: source)
        derivedFrom = parent; note.parent = parent?.documentID.rawValue
        wantedName = name.map(FileName.clean)
        if let wantedName, !wantedName.isEmpty { displayName = wantedName; note.isNamedByAuthor = true } else { wantedName = nil }
        clock.changed(at: now); arm()
    }

    /// Opens words in a window of their own. They have a file a moment later.
    @discardableResult
    static func open(_ words: Data, number: UUID = UUID(), name: String? = nil, parent: SourceSnapshot? = nil, note: WriterMemory.Note = .init(), in folder: URL? = nil, desk: WriterDesk = .current) throws -> WriterDocument {
        let document = try make(words, number: number, name: name, parent: parent, note: note, in: folder, desk: desk)
        document.showWindows()
        return document
    }

    static func make(_ words: Data, number: UUID = UUID(), name: String? = nil, parent: SourceSnapshot? = nil, note: WriterMemory.Note = .init(), in folder: URL? = nil, desk: WriterDesk = .current) throws -> WriterDocument {
        let document = WriterDocument()
        document.desk = desk; document.fileType = markdown; document.note = note; document.wantedFolder = folder
        document.begin(with: try SourceSnapshot(documentID: DocumentID(rawValue: number), revision: Revision(0), utf8: words), name: name, parent: parent)
        NSDocumentController.shared.addDocument(document)
        NSFileCoordinator.addFilePresenter(document)
        _ = document.openPage()
        return document
    }

    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        guard data.count <= 8 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        guard SourceSnapshot.firstInvalidUTF8Offset(in: data) == nil else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadInapplicableStringEncodingError,
                userInfo: [NSLocalizedDescriptionKey: "This file is not valid UTF-8.",
                           NSLocalizedRecoverySuggestionErrorKey: "Use File → Import Text Copy… to choose its encoding and review a new copy. The original file will stay unchanged."])
        }
        loadedBytes.withLock { $0 = data }
    }

    func retainSelectedScope(_ lease: SelectedSourceLease) { selectedScope = lease }

    // MARK: - The clock

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    var needsSaving: Bool {
        guard let words = session?.snapshot.utf8 else { return false }
        return words != (savedFile?.source.utf8 ?? abandoned ?? Data())
    }

    /// Whether the hands have rested long enough for words to come in.
    var isResting: Bool { !isComposing && (moments.lastChange.map { now - $0 >= AutosaveClock.pause } ?? true) }
    /// An accent or a character is being put together.
    var isComposing: Bool { pageController?.editor.hasMarkedText() == true }
    func waitForRest() { arm() }

    private func arm() {
        guard !isClosed else { return }
        let next = [savesSoon ? nil : clock.due(bytes: session?.snapshot.byteCount ?? 0), moments.restDue, caretMovedAt.map { $0 + 5 },
                    fileLifecycle.waitsForRest ? now + 1 : nil].compactMap(\.self).min()
        // A timer that is due earlier looks again by itself.
        guard let next, next < timerDue - 0.01 else { return }
        timer?.cancel(); timerDue = next
        timer = Task { [weak self] in
            guard let self, (try? await Task.sleep(for: .seconds(max(0, next - self.now)))) != nil else { return }
            self.timerDue = .infinity; self.timer = nil
            self.doWhatIsDue()
            self.arm()
        }
    }

    private func doWhatIsDue() {
        if fileLifecycle.waitsForRest { fileLifecycle.scheduleCheck() }
        if !savesSoon, let due = clock.due(bytes: session?.snapshot.byteCount ?? 0), due <= now + 0.01 {
            savesSoon = true
            Task { await saveNow(); savesSoon = false; arm() }
        }
        if let due = moments.restDue, due <= now + 0.01 { moments.rested(); keepVersion(.rest, thin: true) }
        if let caretMovedAt, caretMovedAt + 5 <= now + 0.01 { noteCaret() }
    }

    /// How long the file may take before the words go to safety elsewhere.
    static var patience = 5.0
    /// The file's place took a save and hasn't answered yet.
    private var isStuck = false
    private var isDiskFull = false
    /// The words that lie in the app's own folder because their file refuses.
    private var spareDigest: Data?
    /// Nothing the author wrote is only in memory.
    private var isSafe: Bool { !needsSaving || spareDigest != nil && spareDigest == session?.snapshot.digest }

    /// Writes the text to its file. A text without one gets it in the author's
    /// folder. False means that the file doesn't have these words. They lie in a
    /// spare copy then, unless not even that could be written.
    /// - Parameter evenEmpty: something wants to lie beside a text that has no words yet.
    @discardableResult
    func saveNow(evenEmpty: Bool = false) async -> Bool {
        if !isStuck {
            var isWritten = false, isLate = false
            do {
                try await Deadline.run(seconds: Self.patience) { [self] in
                    isWritten = await writeFile(evenEmpty: evenEmpty)
                    isStuck = false
                    // The answer came after all.
                    if isLate, isWritten { await dropSpare() }
                }
            } catch { isLate = true; isStuck = true }
            if isWritten { await dropSpare(); return true }
            if isLate { clock.failed(at: now); arm() }
        } else { clock.failed(at: now); arm() }
        // Half an accent is no reason to say anything; the save comes again after it.
        await keepSpare(isQuiet: isComposing)
        return false
    }

    private func keepSpare(isQuiet: Bool) async {
        guard needsSaving, let source = session?.snapshot else { return }
        if spareDigest != source.digest {
            let place = savedFile?.url ?? fileURL
            let spare = WriterMemory.Spare(number: documentID.rawValue, path: place?.standardizedFileURL.path, savedDigest: savedFile?.source.digest)
            spareDigest = await desk.keepSpare(spare, words: source.utf8) ? source.digest : nil
        }
        guard !isQuiet, needsSaving else { return }
        let isKept = spareDigest != nil
        notice = isDiskFull && !isKept
            ? PageNotice(text: "Safe in memory. This disk has no room left.", action: "Open Storage settings", perform: { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!) }, isProblem: true)
            : PageNotice(text: "Safe in \(isKept ? "the app" : "memory"). The file can’t be written at the moment.", action: "Try again", perform: { [weak self] in Task { await self?.saveNow() } }, isProblem: true)
    }

    /// Only once the file has every word.
    private func dropSpare() async {
        guard !needsSaving else { return }
        if notice?.isProblem == true { notice = nil }
        guard spareDigest != nil else { return }
        spareDigest = nil
        await desk.forgetSpare(documentID.rawValue)
    }

    /// These words come from a spare copy, which goes once the file has them.
    func cameFromSpare(_ digest: Data) { spareDigest = digest }

    private func writeFile(evenEmpty: Bool) async -> Bool {
        if needsSaving { await pageController?.gateway.checkWholePage() }
        for attempt in 0..<4 {
            while isSavingSource || lifecycleBusy {
                await awaitSourceSaves()
                if lifecycleBusy { await withCheckedContinuation { lifecycleWaiters.append($0) } }
            }
            guard let source = session?.snapshot else { return true }
            guard needsSaving || evenEmpty && fileURL == nil else {
                if clock.hasUnsavedWords || clock.hasFailed { clock.began(); clock.saved(at: now) }
                if isDocumentEdited { updateChangeCount(.changeCleared) }
                writeWhatWaits()
                return true
            }
            let isFirst = fileURL == nil && !hasHadFile
            clock.began()
            do {
                if let fileURL {
                    try await save(to: fileURL, ofType: fileType ?? Self.markdown, for: .autosaveInPlaceOperation)
                } else {
                    let name = wantedName ?? FileName.suggested(for: source.string, on: Date(), isStillWriting: true)
                    try await save(to: desk.newPlace(named: name, in: wantedFolder), ofType: fileType ?? Self.markdown, for: .saveAsOperation)
                    if isFirst { note.isMadeByApp = true }
                }
                clock.saved(at: now)
                didSave(isFirst: isFirst)
                // What was typed during the save has its own turn.
                arm()
                return true
            } catch {
                clock.failed(at: now)
                if attempt < 3, await makeRoom(after: error) { continue }
                arm()
                return false
            }
        }
        return false
    }

    private func didSave(isFirst: Bool) {
        hasHadFile = true
        if isFirst, desk.library.home == nil, let fileURL {
            notice = PageNotice(text: "Kept as “\(fileURL.deletingPathExtension().lastPathComponent)”.", action: "Choose another place") { [desk] in desk.chooseHome() }
        }
        keepNote()
        desk.noteSession(savedAt: Date().timeIntervalSince1970)
        desk.secondCopy.changed(documentID.rawValue)
    }

    /// The file on disk has another date than the one AppKit remembers.
    private var fileWasTouched: Bool {
        guard savedFile != nil, let fileURL, let known = fileModificationDate,
              let date = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date else { return false }
        return abs(date.timeIntervalSince(known)) > 0.001
    }

    /// Finds a way after a failed save. True means: try again now.
    private func makeRoom(after error: Error) async -> Bool {
        // AppKit compares dates before our own look at the bytes, and refuses with an error of its own.
        var isChanged = fileWasTouched
        if case DocumentConflictError.changedAgain = error { isChanged = true }
        if isChanged, await fileLifecycle.takeInNow() { return true }
        let files = FileManager.default
        if let saved = savedFile, let fileURL, !files.fileExists(atPath: fileURL.path) {
            if let moved = desk.place(of: documentID.rawValue), moved.standardizedFileURL != fileURL.standardizedFileURL,
               !Self.isInTrash(moved), TextNumber.read(at: moved) == documentID.rawValue {
                adopt(moved)
                return true
            }
            // Only the file is gone: it is written again where it was. If its
            // folder is gone too, the text goes on in the app's own.
            if !files.fileExists(atPath: fileURL.deletingLastPathComponent().path) {
                let folder = fileURL.deletingLastPathComponent().lastPathComponent
                lostFile = saved
                wantedFolder = desk.ownHome; wantedName = fileURL.deletingPathExtension().lastPathComponent
                notice = PageNotice(text: "Your last sentence is safe. The folder “\(folder)” is no longer where it was.", action: "Find it…", perform: { [weak self] in self?.findFolder() })
            } else {
                wantedFolder = fileURL.deletingLastPathComponent(); wantedName = fileURL.deletingPathExtension().lastPathComponent
            }
            self.fileURL = nil; savedFile = nil
            return true
        }
        // A folder that refuses a new file is no reason to have none.
        if fileURL == nil, wantedFolder != desk.ownHome {
            wantedFolder = wantedFolder == nil ? desk.ownHome : nil
            return true
        }
        let code = (error as NSError).code
        isDiskFull = [NSFileWriteOutOfSpaceError, Int(ENOSPC)].contains(code) || (error as NSError).underlyingErrors.contains { ($0 as NSError).code == Int(ENOSPC) }
        return false
    }

    /// The author shows where the folder went. The text there and the page
    /// become one again.
    private func findFolder() {
        guard let lost = lostFile else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "This is it"
        panel.title = "Where is “\(lost.url.deletingLastPathComponent().lastPathComponent)” now?"; panel.message = panel.title
        panel.begin { [weak self] response in
            guard response == .OK, let folder = panel.url, let self else { return }
            if folder.startAccessingSecurityScopedResource() { self.retainSelectedScope(SelectedSourceLease(acquired: folder)) }
            Task { await self.goBack(into: folder) }
        }
    }

    func goBack(into folder: URL) async {
        guard let lost = lostFile, await saveNow(), let interim = fileURL else { return }
        let old = folder.appending(path: lost.url.lastPathComponent)
        guard FileManager.default.fileExists(atPath: old.path) else {
            try? await moveFile(to: old)
            if fileURL?.standardizedFileURL == old.standardizedFileURL { lostFile = nil; notice = nil }
            return
        }
        guard let source = try? SourceSnapshot(documentID: documentID, revision: lost.source.revision, utf8: lost.source.utf8) else { return }
        isMovingFile = true
        savedFile = SavedFileRevision(source: source, url: old); fileURL = old
        isMovingFile = false
        guard await fileLifecycle.takeInNow(), await saveNow() else { return }
        lostFile = nil; notice = nil
        try? FileManager.default.trashItem(at: interim, resultingItemURL: nil)
        desk.remember(documentID.rawValue, at: old, digest: sourceDigest)
    }

    private var sourceDigest: Data { session?.snapshot.digest ?? Data() }

    /// Save, for hands that are used to it.
    /// The text saves itself. Who asks for it gets a version and an answer.
    @objc override func save(_ sender: Any?) {
        Task {
            guard await saveNow(evenEmpty: true) else { return }
            keepVersion(.asked)
            let answer = "Kept at \(Date().formatted(date: .omitted, time: .shortened))"
            notice = PageNotice(text: answer)
            try? await Task.sleep(for: .seconds(5))
            if notice?.text == answer { notice = nil }
        }
    }

    nonisolated override func data(ofType typeName: String) throws -> Data {
        // AppKit invokes this from its file-writing queue. Never cross back to
        // editor state or synthesize a newer snapshot during this save.
        writingBytes.withLock { $0?.utf8 } ?? loadedBytes.withLock { $0 }
    }

    override func changeCountToken(for saveOperation: NSDocument.SaveOperationType) -> Any {
        saveChangeToken ?? super.changeCountToken(for: saveOperation)
    }

    override func canAsynchronouslyWrite(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) -> Bool { true }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        guard !lifecycleBusy else { completionHandler(CocoaError(.userCancelled)); return }
        guard !isSavingSource else {
            // One physical writer, with the newest live revision captured when
            // its turn starts. Distinct destinations retain their order.
            if let last = queuedSaves.indices.last, queuedSaves[last].url == url,
               queuedSaves[last].type == typeName, queuedSaves[last].operation == saveOperation,
               queuedSaves[last].completions.count < 64 {
                queuedSaves[last].completions.append(completionHandler)
            } else if queuedSaves.count < 8 {
                queuedSaves.append(QueuedSave(url: url, type: typeName, operation: saveOperation, completions: [completionHandler]))
            } else { completionHandler(CocoaError(.userCancelled)) }
            return
        }
        isSavingSource = true; saveFailed = false
        writeSnapshot = session?.snapshot
        saveChangeToken = super.changeCountToken(for: saveOperation)
        let sourceToWrite = writeSnapshot
        // Save As from an existing file makes a second text with its own number.
        // The first save of a new one doesn't: it is still the same text, so its
        // history, versions and Nostr article stay attached.
        let number = saveOperation == .saveAsOperation && fileURL != nil ? DocumentID() : documentID
        let relocatesAssets = !assets.records.isEmpty && (saveOperation == .saveAsOperation || fileURL == nil)
        if relocatesAssets { saveMovesPictures = true; setLifecycleBusy(true) }
        writingBytes.withLock { $0 = sourceToWrite }
        writingNumber.withLock { $0 = number.rawValue }
        let expected: Data? = savedFile.flatMap { $0.url.standardizedFileURL == url.standardizedFileURL ? $0.source.utf8 : nil }
        expectedDiskBytes.withLock { $0 = expected.map { (url.standardizedFileURL, $0) } }
        guard relocatesAssets, let sourceToWrite else {
            performNativeSave(to: url, ofType: typeName, for: saveOperation, number: number, completionHandler: completionHandler)
            return
        }
        Task { [self] in
            do { preparedAssets = try await assets.prepareDestination(url, source: sourceToWrite) }
            catch {
                // Whoever chose a new place is told. Otherwise words go before pictures.
                if fileURL != nil {
                    finishSaveState(error: error)
                    completionHandler(error); startNextSave(); return
                }
            }
            performNativeSave(to: url, ofType: typeName, for: saveOperation, number: number, completionHandler: completionHandler)
        }
    }

    nonisolated override func writeSafely(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) throws {
        if let (_, expected) = expectedDiskBytes.withLock({ $0 }) {
            guard try CoordinatedSourceFiles.readInsideNativeAccessor(url) == expected else { throw DocumentConflictError.changedAgain }
        }
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
        if let number = writingNumber.withLock({ $0 }) { TextNumber.write(number, at: url) }
    }

    private func performNativeSave(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, number: DocumentID,
                                   completionHandler: @escaping (Error?) -> Void) {
        let wasUntitled = fileURL == nil
        super.save(to: url, ofType: typeName, for: saveOperation) { [self] error in
            if error == nil, let source = self.writeSnapshot {
                if number != self.documentID {
                    self.derivedFrom = source
                    self.note.parent = source.documentID.rawValue
                    self.note.isNamedByAuthor = true; self.note.isMadeByApp = nil
                    self.take(number)
                }
                if let preparedAssets = self.preparedAssets { self.assets.apply(preparedAssets) }
                // `fileURL` is where AppKit says the file is now.
                let place = self.fileURL ?? url
                if saveOperation == .saveAsOperation, !wasUntitled { self.fileMemory = nil }
                self.memory(of: source).saved(source.utf8)
                self.savedFile = (try? SourceSnapshot(documentID: self.documentID, revision: source.revision, utf8: source.utf8)).map { SavedFileRevision(source: $0, url: place) }
                self.abandoned = nil
                if wasUntitled { self.nostrDocumentWasSaved(source.documentID, as: self.documentID, at: place); self.wantedName = nil; self.wantedFolder = nil }
                self.followHistoryToCurrentDocument()
                self.desk.remember(self.documentID.rawValue, at: place, digest: source.digest)
                self.writeWhatWaits()
                if let current = self.session?.snapshot { self.sendEncryptedDraftIfEnabled(current) }
            }
            self.finishSaveState(error: error)
            completionHandler(error)
            self.startNextSave()
        }
    }

    private func finishSaveState(error: Error?) {
        isSavingSource = false; saveFailed = error != nil; writeSnapshot = nil; saveChangeToken = nil
        writingBytes.withLock { $0 = nil }; expectedDiskBytes.withLock { $0 = nil }; writingNumber.withLock { $0 = nil }
        preparedAssets = nil
        if saveMovesPictures { saveMovesPictures = false; setLifecycleBusy(false) }
        refreshWindows()
    }

    private func startNextSave() {
        guard !isSavingSource else { return }
        if !queuedSaves.isEmpty {
            let next = queuedSaves.removeFirst()
            save(to: next.url, ofType: next.type, for: next.operation) { error in
                for completion in next.completions { completion(error) }
            }
        } else {
            let waiters = saveWaiters; saveWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
    }

    func awaitSourceSaves() async {
        guard isSavingSource || !queuedSaves.isEmpty else { return }
        await withCheckedContinuation { saveWaiters.append($0) }
    }

    /// Files wait while one of them moves. The hands never do.
    func setLifecycleBusy(_ busy: Bool) {
        lifecycleBusy = busy
        if !busy {
            fileLifecycle.resumeAfterTransition()
            let waiters = lifecycleWaiters; lifecycleWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
    }

    // MARK: - What is remembered beside the words

    private func noteCaret() {
        caretMovedAt = nil
        guard session?.snapshot.byteCount ?? 0 > 0, let place = pageController?.placeOnPage, savedFile != nil else { return }
        let before = note
        moveCaret(to: place)
        if note != before { desk.keep(note, for: documentID.rawValue) }
    }

    /// Of two Macs, the one where the caret moved last knows where one goes on.
    private func moveCaret(to place: (WriterMemory.Selection, Int)) {
        if note.selection != nil, note.selection != place.0 { note.selectedAt = Date().timeIntervalSince1970 }
        (note.selection, note.firstVisible) = place
    }

    /// Words, notes and the line for tomorrow came from another Mac.
    func takeIn(_ words: Data, note new: WriterMemory.Note, fromOtherMac: Bool) {
        if fromOtherMac { puttingBack { isFromOtherMac = true; lastPlaces = takeIn(words, named: "Changes from Another Mac"); isFromOtherMac = false } }
        note = new
        guard let page = pageController else { return }
        if shownIn == nil { page.goBack(to: new) } else {
            page.nextLine.use(new.nextLine)
            (note.selection, note.firstVisible) = page.placeOnPage
        }
    }
    private(set) var isFromOtherMac = false
    private(set) var lastPlaces: [NSRange] = []
    /// What came last, until it was seen.
    var arrival: Arrival?

    /// The side file goes with the text.
    func keepNote() {
        if let line = pageController?.nextLine.line, line != note.nextLine { note.nextLine = line; note.nextAt = Date().timeIntervalSince1970 }
        if let place = pageController?.placeOnPage { moveCaret(to: place) }
        caretMovedAt = nil
        if note.sources != nil, let source = session?.snapshot { note.sources?.digest = source.digest }
        desk.keep(note, for: documentID.rawValue)
    }

    /// What the author left for the next time. It stays in the side file.
    var nextLine: NextLine? {
        get { note.nextLine }
        set { note.nextLine = newValue; note.nextAt = Date().timeIntervalSince1970; if savedFile != nil { keepNote(); desk.secondCopy.changed(documentID.rawValue) } }
    }

    var folderOfText: URL? { (savedFile?.url ?? fileURL)?.deletingLastPathComponent() ?? wantedFolder }

    var exportOptions: ExportJob.Options? {
        get { note.exportOptions.flatMap { try? JSONDecoder().decode(ExportJob.Options.self, from: $0) } }
        set { note.exportOptions = newValue.flatMap { try? JSONEncoder().encode($0) }; if savedFile != nil { keepNote() } }
    }

    /// Keeps the text as it is now as an earlier version of what comes.
    func keepVersion(_ reason: TextVersion.Reason, of words: SourceSnapshot? = nil, thin: Bool = false) {
        guard let words = words ?? session?.snapshot, words.byteCount > 0 else { return }
        desk.keepVersion(reason, thin: thin) { [self] in
            await awaitNumber()
            return ((words.documentID == provisional ? documentID : words.documentID).rawValue, words.utf8)
        }
    }

    /// The caret is somewhere else, or its sentence has changed.
    func caretMoved() {
        guard let editor = pageController?.editor, !editor.hasMarkedText(), let text = editor.textStorage?.mutableString else { return }
        caretMovedAt = now
        let caret = min(editor.selectedRange().location, text.length)
        let range = NSRange(PagePlace(at: caret, in: text).sentence)
        if range.location != sentence?.start {
            if let old = sentence, !old.text.isEmpty, old.start <= text.length {
                let there = text.substring(with: NSRange(PagePlace(at: old.start, in: text).sentence)).trimmingCharacters(in: .whitespacesAndNewlines)
                if there != old.text, moments.leavesSentence(at: now) { keepVersion(.sentence) }
            }
            sentence = (range.location, text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if firstLineChanged, !isInFirstLine(caret, of: text) { firstLineChanged = false; Task { await followFirstLine() } }
        arm()
    }

    /// The same for a place in the bytes. A name never needs more than the first thousand.
    private static func isInFirstLine(_ place: Int, of bytes: Data) -> Bool {
        guard place <= 1_000 else { return false }
        return !bytes.prefix(place).drop { $0 <= 32 }.contains { $0 == 10 || $0 == 13 }
    }

    private func isInFirstLine(_ place: Int, of text: NSString) -> Bool {
        let first = text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted)
        guard first.location != NSNotFound else { return true }
        let end = text.rangeOfCharacter(from: .newlines, range: NSRange(location: first.location, length: text.length - first.location))
        return end.location == NSNotFound || place <= end.location
    }

    /// While the app gives the name, it is the first line.
    private func followFirstLine() async {
        // The names are compared first: most of the time there is nothing to do.
        guard newName != nil, await saveNow(), let fileURL, let name = newName else { return }
        try? await moveFile(to: desk.newPlace(named: name, in: fileURL.deletingLastPathComponent()))
    }

    /// The name the first line asks for, if the file has another one.
    private var newName: String? {
        guard note.isMadeByApp == true, note.isNamedByAuthor != true, let fileURL, let source = session?.snapshot, source.byteCount > 0 else { return nil }
        let name = FileName.suggested(for: source.string, on: Date()), current = fileURL.deletingPathExtension().lastPathComponent
        // " 2" behind the name is part of keeping two texts apart.
        return current != name && current.wholeMatch(of: /(.+) \d+/).map({ String($0.output.1) != name }) ?? true ? name : nil
    }

    /// The window or the app steps back, or the Mac goes to sleep.
    func stepBack() {
        firstLineChanged = false
        noteCaret()
        Task { if await saveNow() { await followFirstLine() } }
    }

    // MARK: - The file moves

    nonisolated override func presentedItemDidChange() {
        // Do not let AppKit reload directly into the live editor. Reconcile on
        // the main actor after leaving the presenter callback/coordination.
        Task { @MainActor [weak self] in self?.fileLifecycle.scheduleCheck() }
    }

    /// AppKit would ask which one to keep. Both are.
    nonisolated override func presentedItemDidGain(_ version: NSFileVersion) {
        Task { @MainActor [weak self] in await self?.fileLifecycle.takeInPutAside() }
    }

    /// AppKit would close the window. The words stay on the page instead.
    nonisolated override func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        completionHandler(nil)
        Task { @MainActor [weak self] in
            // Some apps save by deleting and writing anew.
            try? await Task.sleep(for: .seconds(1))
            self?.fileWasDeleted()
        }
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws { fileLifecycle.scheduleCheck() }

    private static func isInTrash(_ url: URL) -> Bool { url.pathComponents.contains(".Trash") || url.pathComponents.contains(".Trashes") }

    /// The author threw the file away. The page keeps its words; the next
    /// sentence makes a new file.
    private func fileWasDeleted() {
        guard !isClosed, !isMovingFile, let saved = savedFile else { return }
        if let fileURL, !Self.isInTrash(fileURL), FileManager.default.fileExists(atPath: fileURL.path) { return }
        abandoned = saved.source.utf8
        wantedName = saved.url.deletingPathExtension().lastPathComponent
        let folder = saved.url.deletingLastPathComponent()
        wantedFolder = desk.holds(folder) && FileManager.default.fileExists(atPath: folder.path) ? folder : nil
        savedFile = nil; fileURL = nil
        desk.noteSession(); refreshWindows()
    }

    override func move(to url: URL, completionHandler: ((Error?) -> Void)?) {
        guard fileURL != nil else { super.move(to: url, completionHandler: completionHandler); return }
        Task {
            do {
                let old = fileURL?.lastPathComponent
                try await moveFile(to: url)
                if old != url.lastPathComponent { nameIsTheAuthors() }
                completionHandler?(nil)
            } catch { completionHandler?(error) }
        }
    }

    func nameIsTheAuthors() {
        guard note.isNamedByAuthor != true else { return }
        note.isNamedByAuthor = true
        keepNote()
    }

    /// Moves the file, with its pictures. No bytes of the text are written.
    func moveFile(to destination: URL, grantedAssetFolder: URL? = nil) async throws {
        guard !lifecycleBusy, !isSavingSource, let oldURL = fileURL else { throw CocoaError(.userCancelled) }
        if oldURL.standardizedFileURL.path == destination.standardizedFileURL.path { return }
        setLifecycleBusy(true); isMovingFile = true
        defer { isMovingFile = false; setLifecycleBusy(false); refreshWindows() }
        guard let current = session?.snapshot, let saved = savedFile else { throw DocumentConflictError.unavailable }
        let files = CoordinatedSourceFiles()
        let observed = try await files.read(oldURL, excluding: self)
        guard observed.bytes == saved.source.utf8 else { fileLifecycle.scheduleCheck(); throw DocumentConflictError.changedAgain }
        let copiedAssets = try await assets.prepareDestination(destination, source: current,
            additionalSources: [saved.source], grantedFolder: grantedAssetFolder)
        let moved = try await files.move(observed, to: destination, excluding: self)
        assets.apply(copiedAssets)
        fileModificationDate = moved.file.modificationDate
        adopt(moved.file.url)
    }

    /// The file is somewhere else now; here or in Finder, it is the same text.
    private func adopt(_ url: URL) {
        guard let saved = savedFile else { return }
        let wasMoving = isMovingFile
        isMovingFile = true
        savedFile = SavedFileRevision(source: saved.source, url: url)
        if fileURL != url { fileURL = url }
        isMovingFile = wasMoving
        desk.remember(documentID.rawValue, at: url, digest: saved.source.digest)
        keepNote(); desk.noteSession(); refreshWindows()
        nostrDocumentWasSaved(documentID, as: documentID, at: url)
    }

    nonisolated override var fileURL: URL? {
        didSet {
            guard let newURL = fileURL, oldValue != newURL else { return }
            // AppKit may adopt a provider move after its presenter callback
            // returns. Observe the adopted URL, not the callback's timing.
            Task { @MainActor [weak self] in
                guard let self, !self.isSavingSource, !self.isMovingFile, !self.isClosed,
                      let saved = self.savedFile, saved.url != newURL, self.fileURL == newURL else { return }
                if Self.isInTrash(newURL) { self.fileWasDeleted(); return }
                self.adopt(newURL)
                if saved.url.lastPathComponent != newURL.lastPathComponent { self.nameIsTheAuthors() }
                self.fileLifecycle.scheduleCheck()
            }
        }
    }

    /// No question: Finder can put it back.
    @objc func moveSourceToTrash(_ sender: Any?) { Task { await moveToTrash() } }

    /// Where it lies there, so that it can be taken back.
    private(set) var placeInTrash: URL?

    /// - Parameter byOtherMac: the author threw it away there, so nobody has to be told
    @discardableResult
    func moveToTrash(byOtherMac: Bool = false) async -> Bool {
        guard await saveNow(), let url = fileURL, let saved = savedFile else { return false }
        keepVersion(.closed)
        isMovingFile = true
        do {
            let files = CoordinatedSourceFiles()
            let observed = try await files.read(url, excluding: self)
            guard observed.bytes == saved.source.utf8 else { throw DocumentConflictError.changedAgain }
            placeInTrash = try await files.trash(observed, excluding: self)
        } catch {
            isMovingFile = false
            fileLifecycle.scheduleCheck()
            notice = PageNotice(text: "The file stays where it is. It couldn’t be moved to the Trash.")
            return false
        }
        desk.forgetPlace(of: documentID.rawValue)
        if !byOtherMac { desk.secondCopy.threwAway(documentID.rawValue, words: saved.source.string) }
        abandoned = saved.source.utf8; savedFile = nil; fileURL = nil
        updateChangeCount(.changeCleared)
        // The window goes on with another text.
        await shownIn?.leave(self)
        close()
        return true
    }

    // MARK: - Commands

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if focus?.rests(item.action) == true { return false }
        if [#selector(moveSourceToTrash(_:)), #selector(revealInFinder(_:))].contains(item.action) {
            return (fileURL != nil || needsSaving) && !lifecycleBusy
        }
        if item.action == #selector(goBackToYesterday(_:)) || item.action == #selector(insertImage(_:)) { return session != nil && !lifecycleBusy }
        if item.action == #selector(save(_:)) { return session != nil && !lifecycleBusy }
        if item.action == #selector(toggleEncryptedDraft(_:)) {
            (item as? NSMenuItem)?.state = nostrStatus.draftIdentity == nil ? .off : .on
            return session != nil
        }
        if [#selector(exportArchive(_:)), #selector(exportPrivateHistory(_:)), #selector(exportWritingRecord(_:))].contains(item.action) { return session != nil }
        if item.action == #selector(removeEncryptedDraft(_:)) { return nostrStatus.draftIdentity != nil }
        if item.action == #selector(duplicateWriting(_:)) { return session != nil && !lifecycleBusy }
        return super.validateUserInterfaceItem(item)
    }

    @objc func insertImage(_ sender: Any?) { assets.chooseImage() }

    @objc func revealInFinder(_ sender: Any?) {
        Task { if await saveNow(), let fileURL { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) } }
    }

    /// The text as it was before today.
    @objc func goBackToYesterday(_ sender: Any?) {
        Task {
            await awaitNumber()
            let morning = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970, number = documentID.rawValue
            guard let version = await desk.versions.versions(of: number).last(where: { $0.madeAt < morning }),
                  let text = await desk.versions.text(of: version.id, in: number) else {
                notice = PageNotice(text: "There is no version from before today.")
                return
            }
            keepVersion(.big)
            puttingBack { takeIn(text, named: "Revert") }
        }
    }

    @objc func duplicateWriting(_ sender: Any?) {
        do { _ = try duplicate() } catch { presentError(error) }
    }

    override func duplicate() throws -> NSDocument {
        let copy = try copyOfItsOwn()
        copy.showWindows()
        return copy
    }

    /// The same words as a text of their own, not shown yet.
    func copyOfItsOwn() throws -> WriterDocument {
        guard let words = session?.snapshot else { throw CocoaError(.userCancelled) }
        var copied = WriterMemory.Note()
        copied.exportOptions = note.exportOptions
        copied.pictures = note.pictures; copied.pictureFolder = note.pictureFolder
        let folder = fileURL?.deletingLastPathComponent()
        return try Self.make(sourceBytes, name: fileURL?.deletingPathExtension().lastPathComponent, parent: words, note: copied,
                             in: folder.flatMap { desk.holds($0) ? $0 : nil }, desk: desk)
    }

    func insertManagedImageLink(_ link: String, at selection: NSRange, expecting source: SourceSnapshot) throws {
        guard !lifecycleBusy, session?.snapshot == source, let controller = pageController else { throw CocoaError(.userCancelled) }
        let editor = controller.editor
        _ = try source.byteRange(for: NativeRange(location: selection.location, length: selection.length))
        editor.breakUndoCoalescing()
        defer { editor.breakUndoCoalescing() }
        controller.gateway.performProgrammatic(origin: .formatting) {
            editor.insertText(link, replacementRange: selection)
        }
        editor.undoManager?.setActionName("Insert Picture")
        guard session?.snapshot != source else { throw CocoaError(.userCancelled) }
    }

    /// Puts another version of the text on the page, changing only what differs.
    /// Returns where the page is different now.
    @discardableResult
    func takeIn(_ words: Data, named name: String) -> [NSRange] {
        guard let current = session?.snapshot, current.utf8 != words else { return [] }
        if let controller = pageController { return controller.takeIn(String(decoding: words, as: UTF8.self), named: name) }
        if let range = try? ByteRange(lowerBound: 0, upperBound: current.byteCount) {
            try? applyObserved(EditCommand(id: UUID(), expectedRevision: current.revision, range: range, replacement: words, origin: .externalReload, undoGroup: UUID()), capture: .descriptiveOnly)
        }
        return []
    }

    /// The file on disk holds these words now, whoever wrote them.
    func acknowledge(_ external: SourceFileRead) {
        guard let current = session?.snapshot, let source = try? SourceSnapshot(documentID: documentID, revision: current.revision, utf8: external.bytes) else { return }
        savedFile = SavedFileRevision(source: source, url: fileURL ?? external.url)
        fileModificationDate = external.modificationDate
        desk.remember(documentID.rawValue, at: fileURL ?? external.url, digest: source.digest)
        if source.utf8 == current.utf8 { memory(of: source).saved(source.utf8); clock.began(); clock.saved(at: now); updateChangeCount(.changeCleared) }
    }

    func memory(of page: SourceSnapshot) -> OpenFileMemory {
        if let fileMemory { return fileMemory }
        let new = OpenFileMemory(opened: page.utf8)
        fileMemory = new
        return new
    }

    /// Another app put something into the file that is no text, and that has its
    /// own file now. True if the page may be written over it.
    func overwrite(_ url: URL) -> Bool {
        guard let page = session?.snapshot else { return false }
        do { try page.utf8.write(to: url, options: .atomic) } catch { do { try page.utf8.write(to: url) } catch { return false } }
        TextNumber.write(documentID.rawValue, at: url)
        savedFile = SavedFileRevision(source: page, url: url)
        memory(of: page).saved(page.utf8)
        fileModificationDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        clock.began(); clock.saved(at: now); updateChangeCount(.changeCleared)
        return true
    }

    func refreshWindows() {
        pageController?.refreshStatus()
    }

    // MARK: - The end

    /// Saves and closes. Nothing is asked. If the file refuses or doesn't answer,
    /// the spare copy brings the words back at the next launch. Only words that
    /// can't be written anywhere keep their window open.
    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        Task { [self] in
            let isSafe = await finishWriting()
            guard let shouldCloseSelector, let delegate = delegate as? NSObject, let method = delegate.method(for: shouldCloseSelector) else { return }
            typealias Answer = @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            unsafeBitCast(method, to: Answer.self)(delegate, shouldCloseSelector, self, isSafe, contextInfo)
        }
    }

    private func finishWriting() async -> Bool {
        if let closing { return await closing.value }
        let task = Task { [self] in
            guard await saveNow() else { return isSafe }
            try? await Deadline.run(seconds: Self.patience) { [self] in await followFirstLineAtTheEnd() }
            return true
        }
        closing = task
        defer { closing = nil }
        return await task.value
    }

    private func followFirstLineAtTheEnd() async {
        if firstLineChanged { firstLineChanged = false; await followFirstLine() }
    }

    override func close() {
        guard !isClosed else { return }
        if savedFile != nil { keepNote() }
        if moments.lastChange != nil { keepVersion(.closed) }
        let number = documentID.rawValue
        // A page that stayed empty leaves nothing behind.
        if note.isMadeByApp == true, session?.snapshot.byteCount == 0, let fileURL {
            isMovingFile = true
            if (try? FileManager.default.trashItem(at: fileURL, resultingItemURL: nil)) != nil { desk.forgetPlace(of: number) }
        }
        isClosed = true
        timer?.cancel(); timer = nil
        pageController?.end()
        focus?.documentClosed(self)
        fileLifecycle.stop()
        finishHistory()
        NotificationCenter.default.removeObserver(self, name: RecordingConsent.didChangeNotification, object: nil)
        stopFollowingNostr()
        super.close()
        // Page and document hold each other.
        pageController = nil
        Task { [desk] in await desk.versions.letGo(number) }
        desk.noteSession()
    }
}

// MARK: - Consented detailed local history and annotations (Stage 03)

extension WriterDocument {
    /// The exact current revision, or nil before the session opens.
    var sessionSnapshot: SourceSnapshot? { session?.snapshot }

    /// The single place a real mutation becomes a document revision.
    ///
    /// It publishes the new immutable snapshot, sets the clock that saves it,
    /// advances any in-memory annotation lineage, and — only when detailed
    /// recording is on — appends one honest descriptive record.
    func applyObserved(_ command: EditCommand, capture: CaptureCompleteness) throws {
        guard let session else { throw ContractError.unsupported("The document session has not opened.") }
        let before = session.snapshot
        let receipt = try session.apply(command, completeness: capture)
        switch moments.changes(at: now, size: Self.size(of: command, in: before)) {
        case .begin: keepVersion(.begin, of: before)
        case .big: keepVersion(.big, of: before)
        case nil: break
        }
        clock.changed(at: now)
        if note.isNamedByAuthor != true, !firstLineChanged, Self.isInFirstLine(command.range.lowerBound, of: before.utf8) { firstLineChanged = true }
        loadedBytes.withLock { $0 = receipt.post.utf8 }
        // An undo moves back toward the saved revision, so it decrements the
        // document's change count; treating it as a fresh change would leave
        // the file looking modified after every edit was undone.
        if case .undo = command.origin { updateChangeCount(.changeUndone) } else { updateChangeCount(.changeDone) }
        arm()
        noteSources(receipt)
        retainAnnotationLineage(through: receipt)
        noteOrigin(receipt.command.origin, capture: capture)
        onReceipt?(receipt)
        recordObservedEdit(ObservedEdit(receipt: receipt, capture: capture, at: Date().timeIntervalSince1970, epoch: historyEpoch?.id ?? CaptureEpochID()))
    }

    /// Goes to the disk with the text and not with every key.
    private func writeWhatWaits() {
        flushHistoryIfNeeded()
        if annotationsMoved { persistAnnotations() }
    }

    /// How many letters go or come, whichever are more. A change that names the
    /// whole text, such as undo, counts only what really differs.
    private static func size(of command: EditCommand, in source: SourceSnapshot) -> Int {
        var gone = command.range.upperBound - command.range.lowerBound, come = command.replacement.count
        guard gone > VersionMoments.big, gone == source.byteCount else { return max(gone, come) }
        let old = source.utf8, new = command.replacement
        var head = 0, tail = 0
        old.withUnsafeBytes { a in
            new.withUnsafeBytes { b in
                let shorter = min(a.count, b.count)
                while head < shorter, a[head] == b[head] { head += 1 }
                while tail < shorter - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
            }
        }
        gone -= head + tail; come -= head + tail
        return max(gone, come)
    }

    private func noteOrigin(_ origin: EditOrigin, capture: CaptureCompleteness) {
        let category: EditOriginCategory
        if case .gap = capture { category = .unknown } else { category = origin.category }
        originTally[category, default: 0] += 1
    }

    // MARK: Recording lifecycle

    /// Watches the owner's consent preference so a change while documents are
    /// open takes effect in every affected session, not only the next one.
    private func observeConsentChangesIfNeeded() {
        guard !observesConsentChange else { return }
        observesConsentChange = true
        session?.recordingState = recordingState
        NotificationCenter.default.addObserver(self, selector: #selector(consentSettingDidChange(_:)),
                                               name: RecordingConsent.didChangeNotification, object: nil)
        startRecordingIfConsented()
    }

    @objc private func consentSettingDidChange(_ notification: Notification) {
        switch consent.choice {
        case .requested:
            startRecordingIfConsented()
        case .off:
            // Stop prospectively and drop anything not yet written, so no
            // post-opt-out detail is retained. Already-written history is kept.
            stopRecording(pausing: false)
        }
    }

    /// Turns consented recording on for this session. It is idempotent and
    /// refuses silently when the owner has not opted in. Every (re)start opens a
    /// *new* epoch so a resumed session is never shown as uninterrupted capture.
    func startRecordingIfConsented() {
        guard consent.choice == .requested else { return }
        // A start or resume already in flight, or live recording, is enough.
        guard historyAttachment == nil else { return }
        if case .observing = recordingState { return }
        guard let snapshot = session?.snapshot else { return }
        recordingPaused = false
        beginHistoryAttachment(documentID: snapshot.documentID, revision: snapshot.revision)
    }

    private func beginHistoryAttachment(documentID: DocumentID, revision: Revision) {
        let gapReason: CaptureGapReason? = hasBeganEpoch ? .resumed : nil
        historyAttachment = Task { [weak self] in
            guard let self else { return }
            defer { self.historyAttachment = nil }
            do {
                // A file that lost its number may get it back. Waiting for that
                // keeps one text's history in one place.
                await self.awaitNumber()
                let documentID = self.session?.snapshot.documentID ?? documentID
                let journal = try await self.desk.history.journal()
                guard !Task.isCancelled else { return }
                self.historyJournal = journal
                let epoch = try await journal.beginEpoch(documentID: documentID, atRevision: revision,
                                                         priorTextCompleteness: .descriptiveOnly,
                                                         gapReason: gapReason)
                guard !Task.isCancelled else { return }
                self.historyEpoch = epoch
                self.hasBeganEpoch = true
                self.pendingHistory += self.historyBeforeAttachment.map { var edit = $0; edit.epoch = epoch.id; return edit }
                self.historyBeforeAttachment.removeAll()
                self.annotations = (try? await journal.annotations(documentID: documentID)) ?? []
                self.takeInAnnotations()
                self.historyRetention = (try? await journal.retentionState()) ?? .healthy
                self.recordingState = .observing
                self.historyError = nil
                self.flushHistoryIfNeeded()
                self.followHistoryToCurrentDocument()
            } catch {
                self.historyBeforeAttachment.removeAll()
                self.recordingState = .gap(CaptureGapReason.storeFailure.rawValue)
                self.historyError = "Detailed history is unavailable. Your writing is unaffected."
            }
            self.refreshWindows()
        }
    }

    /// Writes what still waits, then ends this document's epoch. The journal is
    /// shared by all open documents and stays open for the others.
    private func finishHistory() {
        let attachment = historyAttachment
        if annotationsMoved { persistAnnotations() }
        guard attachment != nil || historyEpoch != nil else { return }
        HistoryEndings.add { [self] in
            // A document can close before the journal has even opened.
            await attachment?.value
            await flushHistoryNow()
            guard let epoch = historyEpoch, let journal = historyJournal else { return }
            historyEpoch = nil
            try? await journal.appendGap(CaptureGap(reason: .boundaryClose, revision: session?.snapshot.revision ?? Revision(0),
                                                    recordedAtEpochSeconds: Date().timeIntervalSince1970),
                                         documentID: epoch.documentID, epochID: epoch.id)
            try? await journal.endEpoch(epoch.id)
        }
    }

    /// Turns recorded history off, or pauses it. Existing retained history is
    /// preserved; only future detailed records stop. The shared store stays
    /// attached so resume can reopen recording without reopening the file.
    func stopRecording(pausing: Bool) {
        let stoppingEpoch = historyEpoch
        historyAttachment?.cancel(); historyAttachment = nil
        recordingPaused = pausing
        historyBeforeAttachment.removeAll()
        // A pause keeps what was written before it.
        let unwritten = pausing ? pendingHistory : [], running = historyFlush
        if !pausing { running?.cancel() }
        historyFlush = nil
        pendingHistory.removeAll()
        historyEpoch = nil
        recordingState = pausing ? .paused : .off
        if let epoch = stoppingEpoch, let journal = historyJournal {
            let documentID = session?.snapshot.documentID
            let reason: CaptureGapReason = pausing ? .userPaused : .recordingOff
            let revision = session?.snapshot.revision ?? Revision(0)
            Task {
                if pausing {
                    await running?.value
                    try? await journal.append(ObservedEdit.records(unwritten))
                }
                if let documentID {
                    try? await journal.appendGap(CaptureGap(reason: reason, revision: revision,
                                                            recordedAtEpochSeconds: Date().timeIntervalSince1970),
                                                 documentID: documentID, epochID: epoch.id)
                }
                try? await journal.endEpoch(epoch.id)
            }
        }
        refreshWindows()
    }

    func resumeRecording() {
        recordingPaused = false
        guard consent.choice == .requested else {
            recordingState = .off
            refreshWindows()
            return
        }
        recordingState = .off
        startRecordingIfConsented()
        refreshWindows()
    }

    /// Save As starts a second document, and a file can get back its earlier
    /// number. Recording then continues under the document it belongs to.
    private func followHistoryToCurrentDocument() {
        guard let epoch = historyEpoch, let journal = historyJournal, let snapshot = session?.snapshot,
              epoch.documentID != snapshot.documentID, historyAttachment == nil else { return }
        let unwritten = pendingHistory
        pendingHistory.removeAll()
        historyEpoch = nil; recordingState = .off
        let running = historyFlush
        HistoryEndings.add {
            await running?.value
            try? await journal.append(ObservedEdit.records(unwritten))
            try? await journal.endEpoch(epoch.id)
        }
        startRecordingIfConsented()
    }

    /// Describes how the current text came about. Nil when nothing was recorded.
    func writingRecord() async throws -> WritingRecord? {
        guard let snapshot = session?.snapshot else { return nil }
        await flushHistoryNow()
        let journal = try await desk.history.journal()
        // Save As keeps the earlier history with the earlier document; the new
        // one can still be traced back through it.
        var records: [LocalEditRecord] = [], gaps: [CaptureGap] = []
        if let parent = derivedFrom?.documentID {
            records = try await journal.records(documentID: parent).map(\.record)
            gaps = try await journal.gaps(documentID: parent)
            if let end = records.lastIndex(where: { $0.postDigest == derivedFrom?.digest }) { records = Array(records[...end]) } else { records = [] }
        }
        records += try await journal.records(documentID: snapshot.documentID).map(\.record)
        gaps += try await journal.gaps(documentID: snapshot.documentID)
        guard !records.isEmpty else { return nil }
        let title = articleTitle.isEmpty ? (displayName ?? "Untitled") : articleTitle
        let allRecords = records, allGaps = gaps, marked = annotations
        return await Task.detached {
            WritingRecord(title: title, source: snapshot, records: allRecords, gaps: allGaps, annotations: marked)
        }.value
    }

    /// An honest discontinuity in detailed history. The text stays
    /// exact; this only records that intermediate detail is not continuous.
    func noteHistoryBoundary(_ reason: CaptureGapReason) {
        guard case .observing = recordingState else { return }
        enterGap(reason)
    }

    private func recordObservedEdit(_ edit: ObservedEdit) {
        guard case .observing = recordingState, let epoch = historyEpoch else {
            if historyAttachment != nil { historyBeforeAttachment.append(edit) }
            return
        }
        if case .gap = edit.capture {
            enqueueGap(CaptureGap(reason: .opaqueInput, revision: edit.receipt.post.revision,
                                  recordedAtEpochSeconds: edit.at), epoch: epoch)
        }
        // The bytes of an unexplained change are known even though its cause
        // isn't. Keeping them as "unknown" preserves everything around them.
        pendingHistory.append(edit)
        // Each holds a copy of the text, so not too many wait.
        if pendingHistory.count >= 32 { flushHistoryIfNeeded() }
    }

    private func flushHistoryIfNeeded() {
        guard historyFlush == nil, !pendingHistory.isEmpty else { return }
        historyFlush = Task { [weak self] in
            guard let self else { return }
            while !self.pendingHistory.isEmpty {
                let batch = self.pendingHistory
                self.pendingHistory.removeAll()
                guard let journal = self.historyJournal else { break }
                do {
                    let records = await ObservedEdit.records(batch)
                    try await journal.append(records)
                    self.lastFlushedRecordID = records.last?.id
                    let retention = (try? await journal.retentionState()) ?? .healthy
                    self.historyRetention = retention
                    self.historyError = nil
                    if case .pausedLimit = retention { self.enterGap(.resourceLimit) }
                } catch {
                    self.historyError = "Local history could not be written. Your writing is unaffected."
                    self.enterGap(.storeFailure)
                    break
                }
            }
            self.historyFlush = nil
        }
    }

    /// Awaits durability of every pending detailed record before a boundary
    /// handle is produced. A handle is a statement that the record the handle
    /// names is already committed, never a promise about unwritten state.
    func flushHistoryNow() async {
        if let flush = historyFlush { await flush.value }
        if !pendingHistory.isEmpty { flushHistoryIfNeeded() }
        if let flush = historyFlush { await flush.value }
    }

    /// The durable finalization contract for detailed history. Distinct from
    /// `DocumentSession`'s descriptive handle: this flushes first and names the
    /// last acknowledged record, or returns nil when recording is off or a gap
    /// means no continuous record exists.
    func finalizeObservation(reason: ObservationBoundary) async -> CapturedRecordHandle? {
        _ = reason
        guard case .observing = recordingState, let snapshot = session?.snapshot else { return nil }
        await flushHistoryNow()
        guard let recordID = lastFlushedRecordID else { return nil }
        return CapturedRecordHandle(id: recordID, source: snapshot)
    }

    private func enterGap(_ reason: CaptureGapReason) {
        guard let epoch = historyEpoch else { return }
        if case .paused = recordingState { return }
        recordingState = .gap(reason.rawValue)
        enqueueGap(CaptureGap(reason: reason, revision: session?.snapshot.revision ?? Revision(0),
                              recordedAtEpochSeconds: Date().timeIntervalSince1970), epoch: epoch)
    }

    private func enqueueGap(_ gap: CaptureGap, epoch: CaptureEpoch) {
        guard let journal = historyJournal, let id = session?.snapshot.documentID else { return }
        Task { try? await journal.appendGap(gap, documentID: id, epochID: epoch.id) }
    }

    // MARK: Annotations

    private func retainAnnotationLineage(through receipt: MutationReceipt) {
        guard !annotations.isEmpty else { return }
        let record = LocalEditRecord(epochID: CaptureEpochID(), revision: receipt.pre.revision, range: receipt.command.range, deleted: receipt.deleted,
                                     inserted: receipt.inserted, originCategory: receipt.command.origin.category, postDigest: Data(), recordedAtEpochSeconds: 0)
        var survivors: [SourceAnnotation] = []
        for annotation in annotations {
            // Staleness is a review flag, not transient state: once the wording
            // was replaced it stays stale until the owner resolves it. A later
            // unrelated edit must not silently clear it.
            let wasStale = annotation.isStale
            switch SourceLineage.map(annotation.range, through: record) {
            case .preserved(let range):
                survivors.append(rebound(annotation, to: range, stale: wasStale))
            case .split(let ranges):
                // Each surviving fragment is its own annotation. Reusing one id
                // would let persistence overwrite one fragment with another.
                for (offset, range) in ranges.enumerated() {
                    survivors.append(rebound(annotation, id: offset == 0 ? annotation.id : UUID(),
                                             to: range, stale: wasStale))
                }
            case .stale:
                survivors.append(rebound(annotation, to: annotation.range, stale: true))
            }
        }
        annotations = survivors
        annotationsMoved = true
    }

    private func rebound(_ annotation: SourceAnnotation, id: UUID? = nil,
                         to range: ByteRange, stale: Bool) -> SourceAnnotation {
        SourceAnnotation(id: id ?? annotation.id, kind: annotation.kind, range: range,
                         description: annotation.description, url: annotation.url,
                         revision: session?.snapshot.revision ?? annotation.revision, isStale: stale)
    }

    private func persistAnnotations() {
        annotationsMoved = false
        guard let journal = historyJournal, let id = session?.snapshot.documentID else { return }
        let current = annotations
        Task {
            for annotation in current { try? await journal.saveAnnotation(annotation, documentID: id) }
        }
    }

    /// Records a user-declared external source span. Markdown quotation syntax
    /// alone never establishes attribution.
    func addAnnotation(kind: AnnotationKind, range: ByteRange, description: String, url: String?) {
        guard let snapshot = session?.snapshot else { return }
        let annotation = SourceAnnotation(kind: kind, range: range, description: description,
                                          url: url, revision: snapshot.revision)
        annotations.append(annotation)
        persistAnnotations()
        refreshWindows()
    }

    func removeAnnotation(_ id: UUID) {
        annotations.removeAll { $0.id == id }
        // Removing from memory is not removal from durable history: the stored
        // row must go too, or reopening would resurrect the annotation.
        if let journal = historyJournal {
            Task { try? await journal.deleteAnnotation(id) }
        }
        refreshWindows()
    }

    /// Deletes one document's detailed history. The text and unrelated
    /// documents are untouched, and an already exported writing record cannot be recalled.
    func deleteLocalHistory() async {
        historyAttachment?.cancel(); historyAttachment = nil
        historyFlush?.cancel(); historyFlush = nil
        annotations = []
        pendingHistory = []
        lastFlushedRecordID = nil
        let deletingEpoch = historyEpoch
        historyEpoch = nil
        if let epoch = deletingEpoch, let journal = historyJournal {
            try? await journal.endEpoch(epoch.id)
        }
        guard let journal = historyJournal, let id = session?.snapshot.documentID else { return }
        try? await journal.deleteLocalHistory(documentID: id)
        historyRetention = .healthy
        // Restart cleanly from the now-empty detail store when the owner still
        // consents, so deletion never leaves a half-open lifecycle behind.
        if consent.choice == .requested { startRecordingIfConsented() }
        refreshWindows()
    }

    func historySummary() async -> HistorySummary? {
        guard let journal = historyJournal, let id = session?.snapshot.documentID else { return nil }
        return try? await journal.summary(documentID: id)
    }
}

/// One edit as it was seen. The record of it needs the digest of the text after
/// it, which is worked out later and not on the main thread.
private struct ObservedEdit: Sendable {
    let receipt: MutationReceipt
    let capture: CaptureCompleteness
    let at: Double
    var epoch: CaptureEpochID

    static func records(_ edits: [ObservedEdit]) async -> [LocalEditRecord] {
        await Task.detached { edits.map { LocalEditRecord(epochID: $0.epoch, receipt: $0.receipt, recordedAtEpochSeconds: $0.at).withCause(of: $0.capture) } }.value
    }
}

private extension LocalEditRecord {
    /// A change the app couldn't fully observe never keeps a more specific label.
    func withCause(of capture: CaptureCompleteness) -> LocalEditRecord {
        guard case .gap = capture, originCategory != .unknown else { return self }
        return LocalEditRecord(id: id, epochID: epochID, revision: revision, range: range, deleted: deleted, inserted: inserted,
                               originCategory: .unknown, postDigest: postDigest, recordedAtEpochSeconds: recordedAtEpochSeconds)
    }
}
