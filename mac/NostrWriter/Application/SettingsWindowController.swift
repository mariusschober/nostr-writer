import AppKit
import SwiftUI
import WriterFoundation

/// Everything that is set once and then forgotten, on one page of paper.
/// How the text looks is set beside the text.
@MainActor
final class SettingsWindowController: NSWindowController {
    enum Part: String { case folder, versions, copies, record, name, sound, erase }

    private let wish = SettingsWish()

    init(nostr: NostrCenter, sound: SoundPlayer, keeper: LibraryKeeper) {
        let height = min(760, (NSScreen.main?.visibleFrame.height ?? 800) * 0.9)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: height), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Folder, Versions, Keys and Relays"
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.backgroundColor = WriterColor.paper
        window.isRestorable = false
        let host = NSHostingController(rootView: SettingsPage(wish: wish, nostr: nostr, sound: sound, keeper: keeper).defaultAppStorage(ApplicationEnvironment.defaults))
        // Without this, AppKit makes the window as small as the view would like.
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 640, height: height))
        window.contentMinSize = NSSize(width: 640, height: 400); window.contentMaxSize = NSSize(width: 640, height: 4_000)
        super.init(window: window)
        window.center()
    }
    required init?(coder: NSCoder) { nil }

    func show(_ part: Part) { wish.part = part }
}

@MainActor
private final class SettingsWish: ObservableObject { @Published var part: SettingsWindowController.Part? }

private struct SettingsPage: View {
    @ObservedObject var wish: SettingsWish
    let nostr: NostrCenter
    @ObservedObject var sound: SoundPlayer
    let keeper: LibraryKeeper

    var body: some View {
        ScrollViewReader { reader in
            Form {
                FolderSettings(keeper: keeper).id(SettingsWindowController.Part.folder)
                VersionSettings().id(SettingsWindowController.Part.versions)
                CopySettings(copy: keeper.desk.secondCopy, keeper: keeper).id(SettingsWindowController.Part.copies)
                RecordSettings().id(SettingsWindowController.Part.record)
                NostrSettingsView(center: nostr).id(SettingsWindowController.Part.name)
                Section {
                    SoundControls(sound: sound)
                    ClipboardChoice()
                } header: { Text("Sounds and sessions") } footer: { Text("Made on this Mac, never downloaded. Silence until you choose one.") }
                    .id(SettingsWindowController.Part.sound)
                EraseSettings().id(SettingsWindowController.Part.erase)
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            .background(Color(nsColor: WriterColor.paper))
            .onChange(of: wish.part, initial: true) { _, part in
                guard let part else { return }
                DispatchQueue.main.async { reader.scrollTo(part, anchor: .top); wish.part = nil }
            }
        }
        .accessibilityIdentifier("settings-page")
    }
}

/// Where new texts are kept, and which other folders stand beside them.
private struct FolderSettings: View {
    @ObservedObject var keeper: LibraryKeeper

    var body: some View {
        Section {
            LabeledContent {
                Button("Choose Another Place…") { keeper.desk.chooseHome() }
            } label: { Text(keeper.desk.home.lastPathComponent); Text("New texts are kept here.").foregroundStyle(.quiet) }
            ForEach(keeper.folders.dropFirst(), id: \.path) { folder in
                LabeledContent(folder.lastPathComponent) { Button("Leave Out") { keeper.leaveOut(folder.path) } }
            }
            Button("Add a Folder…") { keeper.addFolder() }
        } header: { Text("Folder") } footer: { Text("Your texts are plain files. Leaving a folder out changes nothing in it.") }
    }
}

private struct VersionSettings: View {
    @AppStorage("keepsVersions") private var keepsVersions = true
    @State private var size: Int?
    @State private var note: String?
    @State private var isEmptying = false

    var body: some View {
        Section("Earlier versions") {
            Toggle("Keep earlier versions of my texts", isOn: $keepsVersions)
            LabeledContent {
                Button("Empty…") { isEmptying = true }.disabled(size ?? 0 == 0)
                    .confirmationDialog("Delete all earlier versions?", isPresented: $isEmptying) {
                        Button("Delete All Versions", role: .destructive) { Task { await WriterDesk.current.versions.empty(); await look() } }
                    } message: { Text("Your texts stay as they are. The versions can’t be brought back.") }
            } label: { Text(size.map { "\(Int64($0).formatted(.byteCount(style: .file))) on this Mac, encrypted" } ?? " ").foregroundStyle(.quiet) }
            if let note { Text(note).font(.callout).foregroundStyle(.quiet) }
        }
        .task { await look() }
    }

    private func look() async {
        let versions = WriterDesk.current.versions
        size = await versions.size()
        if let place = await versions.putAside {
            note = "The key to older versions is gone from your Keychain. They lie in “\(place.lastPathComponent)”, and new ones are kept again. Your texts open as always. Only earlier versions need the key."
        } else if let problem = await versions.problem {
            note = "Earlier versions can’t be kept right now: \(problem) Your texts open as always. Only earlier versions need the key."
        } else { note = nil }
    }
}

/// Whether the texts are on relays too. Everything about it is on the page Copies.
private struct CopySettings: View {
    @ObservedObject var copy: SecondCopy
    @ObservedObject var keeper: LibraryKeeper

    var body: some View {
        Section {
            if copy.settings.relays.isEmpty {
                LabeledContent("Your texts are on this Mac, and nowhere else.") { Button("Show Me") { show() } }
            } else {
                Toggle("Keep a second copy on your relays, encrypted", isOn: Binding(get: { copy.isOn }, set: { isOn in Task { if isOn { await copy.switchOn() } else { await copy.switchOff() } } }))
                if copy.isOn {
                    ForEach(keeper.folders.dropFirst(), id: \.path) { folder in
                        Toggle("“\(folder.lastPathComponent)” also on your relays", isOn: Binding(get: { copy.settings.folders.contains(folder.standardizedFileURL.path) }, set: { copy.alsoTake(folder, $0) }))
                    }
                }
                Button("Copies…") { show() }
            }
        } header: { Text("Second copy") } footer: { Text("Switching it off stops it here and touches nothing, neither on this Mac nor on the relays.") }
    }

    private func show() {
        guard let window = NSApp.orderedWindows.lazy.compactMap({ $0.windowController as? WriterWindowController }).first else { return }
        window.window?.makeKeyAndOrderFront(nil)
        window.showCopies(nil)
    }
}

private struct RecordSettings: View {
    @AppStorage("recordingChoice") private var recording = RecordingChoice.off.rawValue

    var body: some View {
        Section("Writing record") {
            Toggle("Store writing history on this Mac", isOn: Binding(
                get: { recording == RecordingChoice.requested.rawValue },
                set: { isOn in
                    let value = (isOn ? RecordingChoice.requested : .off).rawValue
                    guard recording != value else { return }
                    recording = value
                    // Tell every open document immediately. Writing the
                    // preference alone did not stop active recording.
                    NotificationCenter.default.post(name: RecordingConsent.didChangeNotification, object: nil)
                }))
            Text("History may include deleted text and timing. It never leaves this Mac unless you export a writing record.")
                .font(.callout).foregroundStyle(.quiet)
            Text("Recording starts from the moment you turn it on. Deleting a document's history leaves the document alone and can't recall a writing record you already exported.")
                .font(.callout).foregroundStyle(.quiet)
            if let document = Self.front {
                Button("Delete the History of “\(document.displayName ?? "Untitled")”…") { isDeleting = true }
                    .confirmationDialog("Delete this text’s detailed writing history?", isPresented: $isDeleting) {
                        Button("Delete History", role: .destructive) { Task { await document.deleteLocalHistory() } }
                    } message: { Text("Deleted words and times that were recorded go for good. The text and its earlier versions stay.") }
            }
        }
    }
    @State private var isDeleting = false
    /// The text in the window behind this one.
    private static var front: WriterDocument? { NSApp.orderedWindows.lazy.compactMap { ($0.windowController as? WriterWindowController)?.writerDocument }.first }
}

private struct EraseSettings: View {
    var body: some View {
        Section("Erase") {
            LabeledContent {
                Button("Erase Private Data…") { PrivateDataEraser.shared.ask() }.accessibilityIdentifier("erase-private-data")
            } label: {
                Text("Earlier versions, writing history, the list of your texts and settings. Your texts stay where they are.")
                    .font(.callout).foregroundStyle(.quiet)
            }
        }
    }
}
