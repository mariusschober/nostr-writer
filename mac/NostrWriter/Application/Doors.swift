import AppIntents
import AppKit
import WriterFoundation
import WriterStorage

/// What Shortcuts, Spotlight, Siri and the Services menu may ask for. Words come
/// in and are marked as words from outside. None of these doors lets a text out,
/// and none opens while a session keeps the desk clear.
@MainActor
final class Doors: NSObject {
    /// More than a novel is a mistake.
    static let most = 4_000_000

    enum Closed: Error, Equatable, CustomLocalizedStringResourceConvertible {
        case session, nothing, tooLong, gone, notWritten, length
        nonisolated var words: String {
            switch self {
            case .session: "This waits until your session is over."
            case .nothing: "There are no words to add."
            case .tooLong: "These are more words than one text can take in at once."
            case .gone: "This text isn’t in your library any more."
            case .notWritten: "The words couldn’t be added. Your text is as it was."
            case .length: "A session takes 1 to 240 minutes."
            }
        }
        nonisolated var localizedStringResource: LocalizedStringResource { "\(words)" }
    }

    private let desk: WriterDesk, focus: FocusCenter
    init(desk: WriterDesk, focus: FocusCenter) { self.desk = desk; self.focus = focus }

    /// The words as they may stand in a text: no signs that steer a screen, whole lines.
    static func clean(_ words: String) throws(Closed) -> String {
        guard words.utf8.count <= most else { throw .tooLong }
        let lines = words.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        let kept = String(String.UnicodeScalarView(lines.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }))
        let trimmed = kept.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .nothing }
        return trimmed
    }

    /// Behind the last words of a text, as a paragraph of its own.
    static func add(_ words: String, to document: WriterDocument) throws(Closed) {
        guard let page = document.openPage(), page.editor.isEditable, !page.editor.hasMarkedText() else { throw .notWritten }
        let editor = page.editor, length = (editor.string as NSString).length, before = editor.selectedRange()
        let text = editor.string, gap = length == 0 ? "" : text.hasSuffix("\n\n") ? "" : text.hasSuffix("\n") ? "\n" : "\n\n"
        editor.setSelectedRange(NSRange(location: length, length: 0))
        editor.breakUndoCoalescing()
        page.gateway.performProgrammatic(origin: .pasteExternal) { editor.insertText(gap + words, replacementRange: NSRange(location: length, length: 0)) }
        editor.undoManager?.setActionName("Add")
        editor.breakUndoCoalescing()
        // The author stays where they were.
        if length > 0 { editor.setSelectedRange(before) }
        guard (editor.string as NSString).length > length else { throw .notWritten }
    }

    // MARK: What can be asked

    func newText(_ words: String?) async throws {
        guard focus.permits(.newDocument) else { throw Closed.session }
        let clean = try words.map(Self.clean)
        let document = try WriterDocument(type: WriterDocument.markdown)
        document.desk = desk
        NSDocumentController.shared.addDocument(document)
        if let clean {
            do { try Self.add(clean, to: document) } catch { document.close(); throw error }
        }
        document.makeWindowControllers()
        document.showWindows()
        if let editor = document.pageController?.editor { editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0)) }
        NSApp.activate(ignoringOtherApps: true)
        if clean != nil { _ = await document.saveNow() }
    }

    /// Texts to choose from, the newest first.
    func texts() async -> [LibraryText] {
        if !desk.keeper.hasBegun { desk.keeper.begin() }
        await desk.keeper.settle()
        return desk.keeper.texts
    }

    func add(_ words: String, toTextAt path: String) async throws {
        guard focus.permits(.crossDocumentImport) else { throw Closed.session }
        let clean = try Self.clean(words)
        guard let text = await texts().first(where: { $0.path == path }) else { throw Closed.gone }
        let isOpen = desk.keeper.document(for: text) != nil
        let document = try await desk.keeper.opened(text)
        try Self.add(clean, to: document)
        let isKept = await document.saveNow()
        // A text nobody looks at goes back to its place.
        if !isOpen, isKept, document.shownIn == nil { document.close() }
        guard isKept else { throw Closed.notWritten }
    }

    func beginSession(minutes: Int, isLocked: Bool) throws {
        guard FocusGoal.timeRange.contains(minutes) else { throw Closed.length }
        guard !focus.isRunning else { throw Closed.session }
        NSApp.activate(ignoringOtherApps: true)
        front()?.beginSession { $0.isWordGoal = false; $0.minutes = minutes; $0.isLocked = isLocked }
    }

    /// "Quote in Nostr Writer", from the Services menu of another app.
    @objc func quoteInWriter(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        do {
            guard focus.permits(.externalInsertion) else { throw Closed.session }
            try quote(Self.clean(board.string(forType: .string) ?? ""), link: Self.source(on: board))
            NSApp.activate(ignoringOtherApps: true)
        } catch let closed as Closed { error.pointee = closed.words as NSString } catch let other { error.pointee = other.localizedDescription as NSString }
    }

    /// Some browsers say which page the words are from.
    static func source(on board: NSPasteboard) -> String? {
        let said = board.string(forType: .init("org.chromium.source-url")) ?? board.string(forType: .URL)
        guard let said, said.utf8.count <= 2_000, let url = URL(string: said), ["https", "http"].contains(url.scheme?.lowercased()), url.host() != nil else { return nil }
        return said
    }

    private func quote(_ words: String, link: String?) throws(Closed) {
        guard let window = front(), window.writerDocument.place == .write, let hands = window.page.editor.hands else { throw .notWritten }
        try Self.quote(words, link: link, in: window.writerDocument, hands: hands)
    }

    static func quote(_ words: String, link: String?, in document: WriterDocument, hands: Hands) throws(Closed) {
        guard let page = document.pageController else { throw .notWritten }
        // What is selected here stays; the quotation comes behind it.
        let start = NSMaxRange(page.editor.selectedRange()), length = page.text.length
        page.editor.setSelectedRange(NSRange(location: start, length: 0))
        hands.pasteQuotation(words, as: .pasteExternal)
        guard page.text.length != length else { throw .notWritten }
        let end = page.editor.selectedRange().location
        if start < end, let from = page.text.byte(at: start), let to = page.text.byte(at: end) { document.say(here: from..<to, as: .quotation, from: nil, link: link) }
    }

    private func front() -> WriterWindowController? {
        func found() -> WriterWindowController? { ([NSApp.mainWindow] + NSApp.orderedWindows).lazy.compactMap { $0?.windowController as? WriterWindowController }.first }
        if let window = found() { return window }
        NSDocumentController.shared.newDocument(nil)
        return found()
    }
}

// MARK: - For Shortcuts, Spotlight and Siri

/// A text of the library, by its name. Its words stay in the app.
struct TextEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Text"
    static let defaultQuery = TextQuery()
    let id: String
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
    init(_ text: LibraryText) { id = text.path; title = text.title }
}

struct TextQuery: EntityStringQuery {
    @MainActor private func all() async -> [TextEntity] { await (NSApp.delegate as? AppDelegate)?.doors.texts().map(TextEntity.init) ?? [] }
    func entities(for identifiers: [String]) async throws -> [TextEntity] { await all().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [TextEntity] { await all().filter { $0.title.localizedStandardContains(string) } }
    func suggestedEntities() async throws -> [TextEntity] { await Array(all().prefix(20)) }
}

struct NewTextIntent: AppIntent {
    static let title: LocalizedStringResource = "New Text"
    static let description = IntentDescription("Opens an empty page, or one that begins with your words.")
    static let openAppWhenRun = true
    @Parameter(title: "Words") var words: String?

    @MainActor func perform() async throws -> some IntentResult {
        try await (NSApp.delegate as? AppDelegate)?.doors.newText(words)
        return .result()
    }
}

struct AddToTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to a Text"
    static let description = IntentDescription("Puts words behind the last paragraph of one of your texts.")
    static let openAppWhenRun = false
    @Parameter(title: "Text") var text: TextEntity
    @Parameter(title: "Words") var words: String
    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$words) to \(\.$text)") }

    @MainActor func perform() async throws -> some IntentResult {
        try await (NSApp.delegate as? AppDelegate)?.doors.add(words, toTextAt: text.id)
        return .result()
    }
}

struct BeginSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Begin a Session"
    static let description = IntentDescription("Clears the desk for the minutes you choose. A locked session can’t be left with one key.")
    static let openAppWhenRun = true
    @Parameter(title: "Minutes", default: 25, inclusiveRange: (1, 240)) var minutes: Int
    @Parameter(title: "Locked", default: false) var isLocked: Bool
    static var parameterSummary: some ParameterSummary { Summary("Begin a session of \(\.$minutes) minutes") { \.$isLocked } }

    @MainActor func perform() async throws -> some IntentResult {
        try (NSApp.delegate as? AppDelegate)?.doors.beginSession(minutes: minutes, isLocked: isLocked)
        return .result()
    }
}
