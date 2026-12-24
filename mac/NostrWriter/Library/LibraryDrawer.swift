import AppKit
import SwiftUI
import WriterFoundation
import WriterStorage

/// The author's texts, in the left margin beside the page.
struct LibraryDrawer: View {
    @ObservedObject var keeper: LibraryKeeper
    /// The text on the page.
    let open: String?
    var onOpen: (LibraryText, Bool) -> Void
    var onNew: () -> Void
    var onClose: () -> Void
    @State private var chosen: String?
    @State private var renaming: String?
    @State private var name = ""
    @State private var typed = ""
    @State private var typedAt = Date.distantPast
    @SwiftUI.FocusState private var hasKeys: Bool
    @SwiftUI.FocusState private var isNaming: Bool

    static let width: CGFloat = 228

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.leading, 10).padding(.bottom, 18)
            ScrollViewReader { reader in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) { ForEach(keeper.texts) { row($0) } }
                }
                .onChange(of: chosen) { _, new in if let new { reader.scrollTo(new) } }
            }
            if let notice = keeper.notice { Text(notice).font(.system(size: 12.5 * Around.scale)).foregroundStyle(.quiet).padding(10).fixedSize(horizontal: false, vertical: true) }
            Button(action: onNew) {
                HStack { Text("New text"); Spacer(); Text("⌘N").foregroundStyle(.quiet) }.font(.system(size: 13 * Around.scale)).padding(.horizontal, 10).padding(.top, 14).contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(Color(nsColor: WriterColor.ink)).accessibilityIdentifier("drawer-new")
        }
        .frame(width: Self.width)
        .focusable().focusEffectDisabled().focused($hasKeys)
        .onKeyPress(phases: [.down, .repeat], action: pressed)
        .onAppear { chosen = open; hasKeys = true }
        .accessibilityElement(children: .contain).accessibilityLabel("Your texts")
    }

    private var header: some View {
        Menu {
            Button("All Texts") { keeper.folder = nil }
            Divider()
            ForEach(keeper.folders, id: \.path) { folder in Button(folder.lastPathComponent) { keeper.folder = folder.path } }
            Divider()
            Button("Add a Folder…") { keeper.addFolder() }
            if let folder = keeper.folder, folder != keeper.desk.home.path { Button("Leave Out “\(keeper.title)”") { keeper.leaveOut(folder) } }
            Button("Show in Finder") { NSWorkspace.shared.open(URL(filePath: keeper.folder ?? keeper.desk.home.path, directoryHint: .isDirectory)) }
        } label: {
            HStack(spacing: 7) {
                Text(keeper.title).font(.system(size: 15 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: WriterColor.ink)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9 * Around.scale, weight: .semibold)).foregroundStyle(.quiet)
            }
            .frame(height: 22).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("Folder: \(keeper.title)")
    }

    private func row(_ text: LibraryText) -> some View {
        let isOpen = text.path == open
        return VStack(alignment: .leading, spacing: 0) {
            if renaming == text.path {
                TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 13.5 * Around.scale, weight: .medium)).focused($isNaming)
                    .onSubmit { keeper.rename(text, to: name); renaming = nil; hasKeys = true }
                    .onExitCommand { renaming = nil; hasKeys = true }
            } else {
                Text(text.title).font(.system(size: 13.5 * Around.scale, weight: isOpen ? .semibold : .medium)).foregroundStyle(Color(nsColor: WriterColor.ink)).lineLimit(1).frame(height: 19)
            }
            Text(text.isHere ? text.when() : "in iCloud").font(.system(size: 12.5 * Around.scale)).foregroundStyle(.quiet).lineLimit(1).frame(height: 18)
        }
        .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50, alignment: .leading)
        .background(isOpen ? Color(nsColor: WriterColor.mark) : .clear, in: .rect(cornerRadius: 8))
        .overlay { if chosen == text.path, hasKeys, !isOpen { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: WriterColor.line), lineWidth: 1.5) } }
        .contentShape(.rect)
        .onTapGesture { chosen = text.path; onOpen(text, NSEvent.modifierFlags.contains(.command)) }
        .contextMenu {
            Button("Rename") { beginRenaming(text) }
            Button("Duplicate") { keeper.duplicate(text) }
            Menu("Move to") {
                ForEach(keeper.folders.filter { $0.path != text.url.deletingLastPathComponent().path }, id: \.path) { folder in Button(folder.lastPathComponent) { keeper.move(text, to: folder) } }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([text.url]) }
            Divider()
            Button("Move to Trash") { keeper.trash(text) }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onOpen(text, false) }
        .id(text.path)
    }

    private func beginRenaming(_ text: LibraryText) {
        name = text.url.deletingPathExtension().lastPathComponent; renaming = text.path
        DispatchQueue.main.async { isNaming = true }
    }

    private func pressed(_ press: KeyPress) -> KeyPress.Result {
        guard renaming == nil else { return .ignored }
        let texts = keeper.texts, place = texts.firstIndex { $0.path == chosen }
        switch press.key {
        case .downArrow: chosen = texts.isEmpty ? nil : texts[min(texts.count - 1, (place ?? -1) + 1)].path
        case .upArrow: chosen = texts.isEmpty ? nil : texts[max(0, (place ?? 1) - 1)].path
        case .return: if let place { onOpen(texts[place], press.modifiers.contains(.command)) }
        case .escape: onClose()
        default:
            guard press.modifiers.subtracting(.shift).isEmpty, let letter = press.characters.first, letter.isLetter || letter.isNumber || (letter == " " && !typed.isEmpty) else { return .ignored }
            let now = Date()
            if now.timeIntervalSince(typedAt) > 1 { typed = "" }
            typed.append(letter); typedAt = now
            let asked = Finding.words(typed)
            if let best = texts.enumerated().compactMap({ index, text in Finding.rank(asked, in: Finding.plain(text.title)).map { ($0, index) } }).min(by: <) { chosen = texts[best.1].path }
        }
        return .handled
    }
}

/// What was done to a text in the drawer is taken back there, apart from the words on the page.
final class DrawerHost: NSHostingView<LibraryDrawer> {
    var actions: UndoManager?
    override var undoManager: UndoManager? { actions ?? super.undoManager }
}
