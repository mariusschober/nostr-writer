import AppKit
import NaturalLanguage
import WriterFoundation

/// The commands for words, sentences and paragraphs, as the menus name them.
enum HandCommand: String, CaseIterable {
    case bold, italic, code, link, hide
    case heading1, heading2, heading3, noHeading, quotation, bullets, numbers, tasks
    case sentenceBack, sentenceOn, paragraphUp, paragraphDown, selectMore

    var title: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .code: "Code"
        case .link: "Link"
        case .hide: "Hide from Readers"
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .noHeading: "No Heading"
        case .quotation: "Quotation"
        case .bullets: "Bulleted List"
        case .numbers: "Numbered List"
        case .tasks: "Task List"
        case .sentenceBack: "Move Sentence Back"
        case .sentenceOn: "Move Sentence On"
        case .paragraphUp: "Move Paragraph Up"
        case .paragraphDown: "Move Paragraph Down"
        case .selectMore: "Select Sentence"
        }
    }

    var key: (String, NSEvent.ModifierFlags) {
        func arrow(_ key: Int) -> String { String(UnicodeScalar(key)!) }
        return switch self {
        case .bold: ("b", .command)
        case .italic: ("i", .command)
        case .link: ("k", .command)
        case .hide: ("/", .command)
        case .heading1: ("1", [.command, .control])
        case .heading2: ("2", [.command, .control])
        case .heading3: ("3", [.command, .control])
        case .noHeading: ("0", [.command, .control])
        case .quotation: ("b", [.command, .option])
        case .sentenceBack: (arrow(NSLeftArrowFunctionKey), [.command, .control])
        case .sentenceOn: (arrow(NSRightArrowFunctionKey), [.command, .control])
        case .paragraphUp: (arrow(NSUpArrowFunctionKey), [.command, .control])
        case .paragraphDown: (arrow(NSDownArrowFunctionKey), [.command, .control])
        case .selectMore: ("\r", [.command, .shift])
        case .code, .bullets, .numbers, .tasks: ("", .command)
        }
    }
}

/// Puts what `TextMoves` answers on the page: one key, one undo step, one cause.
@MainActor
final class Hands {
    private unowned let editor: MarkdownTextView
    private let gateway: EditorMutationGateway
    private let page: PageStorage
    /// Something to say in the margin.
    var onNotice: ((String) -> Void)?
    /// Pictures that were dropped or pasted, and where they go.
    var onPictures: (([Picture], Int) -> Void)?

    enum Picture { case file(URL), data(Data) }

    init(editor: MarkdownTextView, gateway: EditorMutationGateway, page: PageStorage) {
        (self.editor, self.gateway, self.page) = (editor, gateway, page)
    }

    // MARK: Asking the rules

    /// The rules for the lines around a range. Whatever a key does lies near the
    /// caret, so it costs the same in a note and in a book.
    private func moves(for range: NSRange, whole: Bool = false) -> (moves: TextMoves, offset: Int) {
        let facts = page.facts, length = page.length
        let start = min(range.location, length), end = min(NSMaxRange(range), length)
        if whole || length < 20_000 { return (TextMoves(page.read(0..<length), selection: start..<end), 0) }
        var (first, from) = facts.place(start), (last, to) = facts.place(end)
        to += facts.paragraphs[last].utf16
        while first > 0, start - from < 8_000 { first -= 1; from -= facts.paragraphs[first].utf16 }
        while last + 1 < facts.paragraphs.count, to - end < 8_000 { last += 1; to += facts.paragraphs[last].utf16 }
        return (TextMoves(page.read(from..<to), selection: (start - from)..<(end - from), startsInCode: editor.isInsideCode(at: from), isBeginning: from == 0), from)
    }

    /// - Returns: whether there was something to do.
    @discardableResult
    func perform(whole: Bool = false, as origin: EditOrigin? = nil, isOwnStep: Bool = false, _ rule: (TextMoves) -> TextMove?) -> Bool {
        guard !editor.hasMarkedText(), editor.isEditable else { return false }
        let (moves, offset) = moves(for: editor.selectedRange(), whole: whole)
        guard let move = rule(moves) else { return false }
        if isOwnStep { editor.beginUndoStep() }
        put(move.shifted(by: offset), as: origin)
        return true
    }

    /// A move that was worked out for the whole text.
    func make(_ move: TextMove, as origin: EditOrigin? = nil) {
        guard !editor.hasMarkedText(), editor.isEditable, move.range.upperBound <= page.length else { return }
        put(move, as: origin)
    }

    private func put(_ move: TextMove, as origin: EditOrigin?) {
        guard let storage = editor.textStorage else { return }
        let range = NSRange(move.range), selection = NSRange(move.selection), caret = editor.selectedRange().location
        let isWriting = move.cause == .writing && origin == nil
        guard range.length > 0 || !move.replacement.isEmpty else { return editor.setSelectedRange(selection) }
        // A command changes the words, not where one looks.
        let height = !isWriting && editor.isInSight(caret) ? editor.height(of: caret) : nil
        let origin = origin ?? { switch move.cause {
            case .writing: .directNativeInput
            case .formatting: .formatting
            case .moving: .internalMove(UUID())
        } }()
        editor.breakUndoCoalescing()
        var isDone = false
        editor.whileTyping {
            gateway.performProgrammatic(origin: origin) {
                guard editor.shouldChangeText(in: range, replacementString: move.replacement) else { return }
                storage.replaceCharacters(in: range, with: move.replacement)
                editor.setSelectedRange(selection)
                editor.didChangeText()
                isDone = true
            }
        }
        editor.undoManager?.setActionName(move.name)
        editor.breakUndoCoalescing()
        guard isDone else { return }
        if editor.selectedRange() != selection { editor.setSelectedRange(selection) }
        if let height { editor.put(selection.location, at: height) }
        else if !isWriting { editor.scrollRangeToVisible(selection) }
    }

    func perform(_ command: HandCommand) {
        switch command {
        case .bold: perform { $0.emphasise(isBold: true) }
        case .italic: perform { $0.emphasise(isBold: false) }
        case .code: perform { $0.code() }
        case .link:
            guard perform({ $0.link() }), editor.selectedRange().length == 0 else { return }
            tellOfAddress()
        case .hide: perform { $0.hide() }
        case .heading1: perform { $0.heading(1) }
        case .heading2: perform { $0.heading(2) }
        case .heading3: perform { $0.heading(3) }
        case .noHeading: perform { $0.heading(0) }
        case .quotation: perform { $0.quotation() }
        case .bullets: perform { $0.list(.bullets) }
        case .numbers: perform { $0.list(.numbers) }
        case .tasks: perform { $0.list(.tasks) }
        case .sentenceBack: perform(whole: true) { $0.moveSentence(-1) }
        case .sentenceOn: perform(whole: true) { $0.moveSentence(1) }
        case .paragraphUp: perform(whole: true) { $0.moveParagraph(-1) }
        case .paragraphDown: perform(whole: true) { $0.moveParagraph(1) }
        case .selectMore:
            guard !editor.hasMarkedText() else { return }
            editor.setSelectedRange(NSRange(moves(for: editor.selectedRange(), whole: true).moves.more))
        }
    }

    /// macOS tells whether an address was copied without showing it to the app.
    private func tellOfAddress() {
        guard #available(macOS 15.4, *) else { return }
        Task { [weak self] in
            let found = try? await NSPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            if found?.contains(\.probableWebURL) == true { self?.onNotice?("⌘V puts the copied address in.") }
        }
    }

    // MARK: Typing

    /// A mark typed over a selection goes around it.
    func surrounds(with typed: String) -> Bool {
        guard editor.selectedRange().length > 0, typed.count == 1, let sign = typed.first, "\"'([*_`~".contains(sign) else { return false }
        return perform { $0.surround(with: sign, sign == "\"" || sign == "'" ? marks : .plain) }
    }

    /// Quotes, dashes and points are typed plain first. What the language makes of
    /// them is a step of its own, so one undo brings the plain sign back.
    func wasTyped(_ typed: String) {
        guard typed.utf16.count == 1, let sign = typed.utf16.first, WritePreferences.shared.setsQuotes,
              let text = editor.textStorage?.mutableString, !editor.hasMarkedText() else { return }
        let caret = editor.selectedRange().location
        guard editor.selectedRange().length == 0, caret > 0 else { return }
        let before = caret > 1 ? text.character(at: caret - 2) : 0
        switch sign {
        case 0x22, 0x27: break
        case 0x2D: guard before == 0x2D || before == 0x2013 else { return }
        case 0x2E: guard before == 0x2E else { return }
        case 0x30...0x39: guard before == 0x2018 else { return }
        default: return
        }
        perform(isOwnStep: true) { $0.setSign(marks) }
    }

    /// The marks of the language the author writes in at this place.
    private var marks: QuoteMarks {
        guard WritePreferences.shared.setsQuotes, let text = editor.textStorage?.mutableString else { return .plain }
        let caret = min(editor.selectedRange().location, text.length), from = text.rangeOfComposedCharacterSequences(for: NSRange(location: max(0, caret - 500), length: min(caret, 500))).location
        return QuoteMarks(language: Self.language(of: text.substring(with: NSRange(location: from, length: caret - from))))
    }

    static func language(of words: String, on mac: Locale = .current, spoken: [String] = Locale.preferredLanguages) -> String {
        let here = mac.identifier
        guard words.filter(\.isLetter).count >= 20 else { return here }
        let known = Set([NLLanguage.english, .german, .french] + spoken.compactMap { Locale(identifier: $0).language.languageCode?.identifier }.map(NLLanguage.init(rawValue:)))
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = Array(known)
        recognizer.processString(words)
        guard let found = recognizer.dominantLanguage?.rawValue else { return here }
        // Within a language the author's own country decides, such as in Switzerland.
        return ([here] + spoken).first { Locale(identifier: $0).language.languageCode?.identifier == found } ?? found
    }

    // MARK: Taking out

    /// The selection, and with whole words one of the two spaces around them.
    var hole: NSRange {
        let (moves, offset) = moves(for: editor.selectedRange()), hole = moves.hole(moves.selection)
        return NSRange(location: hole.lowerBound + offset, length: hole.count)
    }

    /// The same for a passage that isn't selected.
    func hole(of range: NSRange) -> Range<Int> {
        let (moves, offset) = moves(for: range), hole = moves.hole(moves.selection)
        return (hole.lowerBound + offset)..<(hole.upperBound + offset)
    }

    // MARK: Clicking

    /// Three clicks take the sentence, four the paragraph. Dragging goes on in the same unit.
    func take(_ unit: TextMoves.Unit, at place: Int) -> NSRange {
        let (moves, offset) = moves(for: NSRange(location: place, length: 0)), found = moves.unit(unit, at: moves.selection.lowerBound)
        return NSRange(location: found.lowerBound + offset, length: found.count)
    }

    func drag(_ unit: TextMoves.Unit, from start: NSRange, to place: Int) -> NSRange {
        let here = take(unit, at: place)
        return start.union(here)
    }

    // MARK: Pasting

    /// - Returns: whether the clipboard held something that needs more than its plain words.
    func paste(from board: NSPasteboard) -> Bool {
        let words = board.string(forType: .string)
        if let words, editor.selectedRange().length > 0, perform(as: .pasteExternal, { $0.link(to: words) }) { return true }
        if let markdown = PageReading.markdown(from: board) {
            insert(markdown, as: .pasteExternal)
            return true
        }
        guard words == nil else { return false }
        let pictures = Self.pictures(on: board)
        guard !pictures.isEmpty else { return false }
        onPictures?(pictures, editor.selectedRange().location)
        return true
    }

    func pasteQuotation(_ words: String, as origin: EditOrigin) { perform(as: origin) { $0.quote(words) } }

    private func insert(_ words: String, as origin: EditOrigin) {
        editor.breakUndoCoalescing()
        gateway.performProgrammatic(origin: origin) { editor.insertText(words, replacementRange: editor.selectedRange()) }
        editor.undoManager?.setActionName("Paste")
        editor.breakUndoCoalescing()
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    static let pictureTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, .init("public.jpeg"), .init("public.heic"), .init("com.compuserve.gif"), .init("org.webmproject.webp")]

    static func pictures(on board: NSPasteboard) -> [Picture] {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: ["public.image"]]) as? [URL] ?? []
        if !files.isEmpty { return files.map(Picture.file) }
        for type in pictureTypes.dropFirst() where type != .tiff { if let data = board.data(forType: type) { return [.data(data)] } }
        return board.data(forType: .tiff).map { [.data($0)] } ?? []
    }
}
