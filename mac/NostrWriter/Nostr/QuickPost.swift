import AppKit
import KeyboardShortcuts
import SwiftUI
import WriterFoundation
import WriterNostr

@MainActor
final class QuickPostModel: ObservableObject {
    @Published var text = "" { didSet { if text != oldValue { keepDraft() } } }
    @Published var problem: String?
    @Published private(set) var isPosting = false
    /// Changes whenever the panel comes forward, so the text field takes focus.
    @Published var appearance = 0
    let center: NostrCenter
    private let recovery: RecoveryLibrary
    private var saving: Task<Void, Never>?
    private var isLoaded = false

    init(center: NostrCenter, recovery: RecoveryLibrary) { self.center = center; self.recovery = recovery }

    func load() async {
        _ = try? await center.services()
        guard !isLoaded else { return }
        isLoaded = true
        guard let saved = try? await recovery.quickPostDraft().string, text.isEmpty else { return }
        text = saved
    }

    /// Unfinished posts survive a quit in the encrypted store. If that store is
    /// unavailable, the text stays in the panel for as long as the app runs.
    private func keepDraft() {
        saving?.cancel()
        saving = Task { [text, recovery] in
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            _ = try? await recovery.saveQuickPostDraft(text)
        }
    }

    func flush() async {
        saving?.cancel()
        _ = try? await recovery.saveQuickPostDraft(text)
    }

    var canPost: Bool { !isPosting && center.active?.canSign == true && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// True once the note is safely in the outbox, which is the only moment the
    /// text may leave the panel.
    func post() async -> Bool {
        guard canPost, let identity = center.active else { return false }
        isPosting = true; problem = nil
        defer { isPosting = false }
        let sent = text
        do {
            let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data(sent.utf8))
            _ = try await center.services().publisher.publishNote(source, relays: center.relays.publicURLs, identityID: identity.id)
            if text == sent { text = "" }
            await flush()
            return text.isEmpty
        } catch { problem = error.localizedDescription; return false }
    }
}

struct QuickPostView: View {
    @ObservedObject var model: QuickPostModel
    @ObservedObject var center: NostrCenter
    var onPost: () -> Void
    var onSetUp: () -> Void
    var onOpenAsDocument: () -> Void
    @SwiftUI.FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $model.text)
                .font(.system(size: 17)).lineSpacing(4).scrollContentBackground(.hidden)
                .focused($focused).padding(.horizontal, 14).padding(.top, 14)
                .overlay(alignment: .topLeading) {
                    if model.text.isEmpty { Text("Say it.").font(.system(size: 17)).foregroundStyle(.tertiary).padding(.leading, 19).padding(.top, 14).allowsHitTesting(false).accessibilityHidden(true) }
                }
                .accessibilityLabel("Quick post").accessibilityIdentifier("quick-post")
            if let problem = model.problem { Problem(text: problem).padding(.horizontal, 18).padding(.bottom, 4) }
            HStack {
                if let identity = center.active, identity.canSign {
                    IdentityLabel(identity: identity).foregroundStyle(.quiet)
                    Text("to \(center.relays.publicRelays.count) \(center.relays.publicRelays.count == 1 ? "relay" : "relays")").font(.callout).foregroundStyle(.quiet)
                } else { Button("Set Up Your Identity…", action: onSetUp) }
                Spacer()
                Button(action: onOpenAsDocument) { Image(systemName: "doc.badge.plus") }
                    .buttonStyle(.borderless).help("Continue as a document").accessibilityLabel("Continue as a document").disabled(model.text.isEmpty)
                Button("Post", action: onPost).keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent).disabled(!model.canPost).accessibilityIdentifier("quick-post-send")
            }
            .padding(14)
        }
        .frame(minWidth: 380, minHeight: 180)
        .leavesWordsToTheAuthor()
        .onAppear { focused = true }
        .onChange(of: model.appearance) { focused = true }
    }
}

/// A small panel over whatever the author is doing. It takes the keyboard
/// without switching apps, so sending returns them to where they were.
@MainActor
final class QuickPostController: NSObject {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { orderOut(sender) }
    }

    private let model: QuickPostModel
    private var panel: Panel?
    private var menuBarItem: NSStatusItem?

    init(center: NostrCenter, recovery: RecoveryLibrary) { model = QuickPostModel(center: center, recovery: recovery) }

    func start() {
        KeyboardShortcuts.onKeyUp(for: .quickPost) { [weak self] in self?.toggle() }
        updateMenuBarItem()
    }

    func updateMenuBarItem() {
        if ApplicationEnvironment.defaults.bool(forKey: "quickPostInMenuBar") {
            guard menuBarItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: "Quick Post")
            item.button?.target = self; item.button?.action = #selector(menuBarClicked(_:))
            menuBarItem = item
        } else if let item = menuBarItem { NSStatusBar.system.removeStatusItem(item); menuBarItem = nil }
    }

    @objc private func menuBarClicked(_ sender: Any?) { toggle() }

    private func toggle() { if panel?.isKeyWindow == true { panel?.orderOut(nil) } else { show() } }

    func show() {
        guard (NSApp.delegate as? AppDelegate)?.focus.permits(.quickPost) ?? true else { return }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        model.appearance += 1
        Task { await model.load() }
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 220),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Quick Post"; panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: QuickPostView(model: model, center: model.center,
            onPost: { [weak self] in self?.post() }, onSetUp: { [weak self] in self?.setUp() }, onOpenAsDocument: { [weak self] in self?.openAsDocument() })
            .ignoresSafeArea())
        panel.center()
        panel.setFrameAutosaveName("QuickPost")
        return panel
    }

    private func post() { Task { if await model.post() { panel?.orderOut(nil) } } }

    private func setUp() {
        panel?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.showNostrSettings()
    }

    /// Moves the text into a document. The panel lets go of it only after the
    /// document holds it.
    private func openAsDocument() {
        do {
            let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data(model.text.utf8))
            let document = WriterDocument()
            document.fileType = "net.daringfireball.markdown"
            document.recoveryLibrary = (NSApp.delegate as? AppDelegate)?.recoveryLibrary
            try document.restoreRecoveredSource(source, title: "Untitled")
            NSDocumentController.shared.addDocument(document)
            document.makeWindowControllers(); document.showWindows()
            NSApp.activate(ignoringOtherApps: true)
            model.text = ""; panel?.orderOut(nil)
        } catch { model.problem = error.localizedDescription }
    }
}
