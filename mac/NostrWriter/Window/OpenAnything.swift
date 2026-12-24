import AppKit
import SwiftUI
import WriterFoundation
import WriterStorage

/// One line of what ⌘O found.
struct OpenRow: Identifiable {
    enum Kind { case title(Bool), sentence([Range<String.Index>]) }
    let id: String, words: String, aside: String
    let kind: Kind
    /// Told whether ⌘ or ⌥ was held.
    let open: @MainActor (NSEvent.ModifierFlags) -> Void
}

/// Finds texts, commands and sentences for what is typed.
@MainActor
final class OpenModel: ObservableObject {
    @Published var asked = "" { didSet { if asked != oldValue { search() } } }
    @Published private(set) var rows: [OpenRow] = []
    @Published var chosen = 0
    private weak var window: WriterWindowController?
    private let keeper: LibraryKeeper
    private var searching: Task<Void, Never>?
    private lazy var commands = Self.commands(in: NSApp.mainMenu)
    static let most = 8

    init(window: WriterWindowController, keeper: LibraryKeeper) { self.window = window; self.keeper = keeper; search() }

    func move(by step: Int) { if !rows.isEmpty { chosen = min(rows.count - 1, max(0, chosen + step)) } }

    func open(_ flags: NSEvent.ModifierFlags) { if rows.indices.contains(chosen) { open(rows[chosen], flags) } }

    func open(_ row: OpenRow, _ flags: NSEvent.ModifierFlags) {
        // The sheet goes first, so that a command finds the page.
        window?.closeOpener()
        row.open(flags)
    }

    private func search() {
        searching?.cancel()
        let asked = asked, index = keeper.index
        searching = Task { [weak self] in
            async let titles = index.titles(with: asked, limit: asked.isEmpty ? 6 : Self.most)
            async let sentences = asked.count < 2 ? [] : index.sentences(with: asked, limit: Self.most)
            let (texts, said) = (await titles, await sentences)
            guard !Task.isCancelled, let self, self.asked == asked else { return }
            rows = put(texts, said, asked)
            chosen = 0
        }
    }

    /// The keeper has seen more meanwhile.
    func again() { search() }

    private func put(_ texts: [LibraryText], _ sentences: [FoundSentence], _ asked: String) -> [OpenRow] {
        let now = Date()
        let meant = Asked.meanings(of: asked).map(row)
        let titles = texts.map { text in
            OpenRow(id: "text " + text.path, words: text.title, aside: text.when(now: now), kind: .title(true)) { [weak window] in window?.open(text, inNewWindow: $0.contains(.command)) }
        }
        guard !asked.isEmpty else { return titles }
        let words = Finding.words(asked)
        let doing = commands.compactMap { item -> (Int, NSMenuItem)? in
            guard let rank = Finding.rank(words, in: Finding.plain(item.title)), rank < 2, Self.canBeUsed(item) else { return nil }
            return (rank, item)
        }.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.prefix(4).map { _, found in
            let item = found.1
            return OpenRow(id: "command \(item.title) \(item.representedObject.map { "\($0)" } ?? "")", words: item.parent.map { ["Paper", "Light"].contains($0.title) ? "\($0.title): \(item.title)" : item.title } ?? item.title,
                           aside: Self.keys(of: item), kind: .title(false)) { _ in
                DispatchQueue.main.async { if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) } }
            }
        }
        // A page of Help is found by its title only, or "knife" would bring one up.
        let help = HelpPage.all.filter { Finding.rank(words, in: Finding.plain("Help: \($0.title)")).map { $0 < 2 } ?? false }.prefix(words == ["help"] ? 6 : 2).map { page in
            OpenRow(id: "help \(page.title)", words: "Help: \(page.title)", aside: "", kind: .title(false)) { _ in (NSApp.delegate as? AppDelegate)?.showHelp(page) }
        }
        let said = sentences.map { found in
            OpenRow(id: "sentence \(found.text.path) \(found.place.lowerBound)", words: found.words, aside: found.text.title, kind: .sentence(Finding.marks(asked, in: found.words))) { [weak window] in
                window?.open(found.text, inNewWindow: $0.contains(.command), at: found.place)
            }
        }
        // Every kind gets a place if it has something to show.
        let first = meant + titles.prefix(max(3, Self.most - meant.count - doing.count - help.count - said.count)) + doing + help
        return Array((first + said.prefix(max(2, Self.most - first.count))).prefix(Self.most))
    }

    private func row(_ meaning: Asked) -> OpenRow {
        let aside: String = switch meaning {
        case .session(_, let isLocked): isLocked ? "Return" : "⌥ Return"
        case .sentence: window?.shownTitle ?? ""
        default: ""
        }
        return OpenRow(id: "meaning \(meaning.title)", words: meaning.title, aside: aside, kind: .title(false)) { [weak self] flags in self?.window?.act(on: meaning, flags) }
    }

    // MARK: Commands

    /// Every item of the menu bar, so that nobody has to add one here as well.
    private static func commands(in menu: NSMenu?) -> [NSMenuItem] {
        (menu?.items ?? []).flatMap { item -> [NSMenuItem] in
            if let submenu = item.submenu { return submenu === NSApp.servicesMenu || submenu === NSApp.windowsMenu ? [] : commands(in: submenu) }
            return item.action == nil || item.isSeparatorItem || item.title.isEmpty || item.action == #selector(WriterWindowController.openAnything(_:)) ? [] : [item]
        }
    }

    private static func canBeUsed(_ item: NSMenuItem) -> Bool {
        guard let action = item.action, let target = NSApp.target(forAction: action, to: item.target, from: item) as? NSObject else { return false }
        if let judge = target as? NSMenuItemValidation { return judge.validateMenuItem(item) }
        if let judge = target as? NSUserInterfaceValidations { return judge.validateUserInterfaceItem(item) }
        return true
    }

    static func keys(of item: NSMenuItem) -> String {
        guard let key = item.keyEquivalent.first else { return "" }
        let flags = item.keyEquivalentModifierMask
        let signs = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { flags.contains($0.0) }.map(\.1).joined()
        let names: [Int: String] = [NSLeftArrowFunctionKey: "←", NSRightArrowFunctionKey: "→", NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓", 13: "↩"]
        return signs + (names[Int(key.unicodeScalars.first!.value)] ?? key.uppercased())
    }
}

/// A sheet of paper over the page.
struct OpenSheet: View {
    @ObservedObject var model: OpenModel
    let face: WriterFace
    var onClose: () -> Void
    /// It has more or fewer rows now.
    var onResize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OpenField(text: $model.asked, onMove: { model.move(by: $0) }, onOpen: { model.open($0) }, onClose: onClose)
                .frame(height: 34).padding(.init(top: 4, leading: 14, bottom: 14, trailing: 14))
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { place, row in
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    words(of: row, isChosen: place == model.chosen).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(row.aside).font(.system(size: 13)).foregroundStyle(.quiet).lineLimit(1).layoutPriority(1).frame(maxWidth: 220, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                }
                .frame(height: 25).padding(.horizontal, 14).padding(.vertical, 8)
                .background(place == model.chosen ? Color(nsColor: WriterColor.mark) : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
                .onTapGesture { model.open(row, NSEvent.modifierFlags) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(place == model.chosen ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { model.open(row, []) }
            }
        }
        .padding(14)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in onResize() }
        .background(Color(nsColor: WriterColor.raise), in: .rect(cornerRadius: 16))
        .shadow(color: Color(nsColor: WriterColor.shade).opacity(0.08), radius: 3, y: 2)
        .shadow(color: Color(nsColor: WriterColor.shade).opacity(0.20), radius: 30, y: 26)
        .accessibilityElement(children: .contain).accessibilityLabel("Open anything")
        .onChange(of: model.rows.first?.id) { _, _ in
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: model.rows.first?.words ?? "Nothing found", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func words(of row: OpenRow, isChosen: Bool) -> Text {
        let ink = Color(nsColor: WriterColor.ink)
        switch row.kind {
        case .title(let isText): return Text(row.words).font(.system(size: 15, weight: isText && isChosen ? .semibold : .regular)).foregroundStyle(ink)
        case .sentence(let marks):
            // The found word stays in sight in a long sentence.
            var line = AttributedString(row.words)
            for mark in marks {
                if let range = Range(mark, in: line) { line[range].backgroundColor = Color(nsColor: WriterColor.select) }
            }
            if let first = marks.first, row.words.distance(from: row.words.startIndex, to: first.lowerBound) > 48, let start = Range(first, in: line)?.lowerBound {
                let from = line.index(start, offsetByCharacters: -32)
                line = AttributedString("… ") + AttributedString(line[from...])
            }
            return Text(line).font(Font(face.font(.init(size: 16)))).foregroundStyle(ink)
        }
    }
}

/// The line one types into, in the readers' face.
private struct OpenField: NSViewRepresentable {
    @Binding var text: String
    var onMove: (Int) -> Void
    var onOpen: (NSEvent.ModifierFlags) -> Void
    var onClose: () -> Void

    final class Field: NSTextField {
        var onReturn: ((NSEvent.ModifierFlags) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
            (currentEditor() as? NSTextView)?.insertionPointColor = WriterColor.caret
        }
        // ⌘Return never becomes a command of the text system.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard currentEditor() != nil, event.charactersIgnoringModifiers == "\r", event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
            onReturn?(.command)
            return true
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OpenField
        init(_ parent: OpenField) { self.parent = parent }
        func controlTextDidChange(_ note: Notification) { if let field = note.object as? NSTextField { parent.text = field.stringValue } }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): parent.onMove(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.onOpen([])
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): parent.onOpen(.option)
            case #selector(NSResponder.cancelOperation(_:)): parent.onClose()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = NSFont(name: "Newsreader", size: 26) ?? NSFont(descriptor: NSFont.systemFont(ofSize: 26).fontDescriptor.withDesign(.serif) ?? .init(), size: 26)
        field.textColor = WriterColor.ink
        field.placeholderAttributedString = NSAttributedString(string: "Open anything", attributes: [.font: field.font as Any, .foregroundColor: WriterColor.rest])
        field.isAutomaticTextCompletionEnabled = false
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Open anything"); field.setAccessibilityIdentifier("open-anything")
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.onReturn = onOpen
        if field.stringValue != text { field.stringValue = text }
    }
}
