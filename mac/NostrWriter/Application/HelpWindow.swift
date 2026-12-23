import AppKit
import SwiftUI

/// Help that works offline, one short page per question.
enum HelpTopic: String, CaseIterable, Identifiable {
    case writing, files, recovery, focus, sound, export, history, record, identity, publishing, drafts, quickPost, moving, updates

    var id: Self { self }

    var title: String {
        switch self {
        case .writing: "Writing"
        case .files: "Where your text lives"
        case .recovery: "If something goes wrong"
        case .focus: "Time to write"
        case .sound: "Sounds"
        case .export: "PDF, Word and archives"
        case .history: "Writing history"
        case .record: "Writing record"
        case .identity: "Your Nostr key"
        case .publishing: "Publishing"
        case .drafts: "Encrypted drafts"
        case .quickPost: "Quick Post"
        case .moving: "Moving and removing"
        case .updates: "Updates"
        }
    }

    var symbol: String {
        switch self {
        case .writing: "character.cursor.ibeam"
        case .files: "doc"
        case .recovery: "arrow.counterclockwise"
        case .focus: "lock"
        case .sound: "speaker.wave.2"
        case .export: "square.and.arrow.up"
        case .history: "clock"
        case .record: "list.bullet.rectangle"
        case .identity: "key"
        case .publishing: "paperplane"
        case .drafts: "lock.doc"
        case .quickPost: "bubble"
        case .moving: "externaldrive"
        case .updates: "arrow.down.circle"
        }
    }

    /// Paragraphs, with Markdown emphasis.
    var text: [String] {
        switch self {
        case .writing: [
            "Open the app and type. You need no account and no connection.",
            "Your text is plain Markdown: `#` starts a heading, `**bold**` and `*italic*` do what they look like. You see the formatting while you write, and the file stays plain text that any editor can open.",
            "Images, tables, footnotes and code appear in full in **View › Preview Pages**.",
            "Nostr Writer never writes for you. What you read here are your own words.",
        ]
        case .files: [
            "A text is an ordinary file. It gets its name from your first line and lies in the folder you chose, or in the app's own folder until you choose one.",
            "It saves itself while you write. There is nothing to do before you close or quit. **⌘S** saves at once and keeps a version.",
            "If another app or another Mac changes the file, the changes appear in your open text and are marked for a while. **⌘Z** takes them back. Whether iCloud or Google Drive has finished uploading is up to them; the Finder shows it.",
        ]
        case .recovery: [
            "After a crash or a power cut, the app opens where you were. At most your last ten seconds are missing.",
            "Earlier versions of each text are kept on this Mac, encrypted. **File › Revert to the Version Before Today** brings back how a text was when the day began, and **⌘Z** undoes that. Back up your Mac as you would for any other file.",
            "The key to earlier versions is in your Mac's Keychain. Your texts never need it.",
        ]
        case .focus: [
            "**Focus › Time to Write…** starts a session. *Gentle* hides everything but your text, and Escape brings it back. *Locked* holds you to one text until you have written for a time or added a number of words.",
            "You can always leave a locked session early with **⌥⌘E**. It takes ten seconds, never longer, and you can change your mind.",
            "The clock runs while you are at your text, also while you think. It stops when the Mac sleeps or the screen is locked. A word goal counts words you type, not words you paste.",
            "A lock helps your resolve, it doesn't replace it: Force Quit and restarting always work, and after them nothing is locked.",
        ]
        case .sound: [
            "Tick, Rain, Café and Brown Noise are in the **Focus** menu. They are computed on this Mac, so nothing is downloaded, and nothing plays until you choose it.",
            "**⌃⌘M** mutes. Sound also stops when you unplug your headphones, so it never surprises the room.",
        ]
        case .export: [
            "**File › Export** makes a PDF or a Word document, and **⌥⌘P** shows the pages first. *Editorial* is for reading, *Manuscript* for editors and submissions.",
            "A **document archive** is a ZIP with your text and its images. It holds no history and no keys.",
            "An export is a copy of the text at that moment. The Markdown file remains the original.",
        ]
        case .history: [
            "If you allow it, Nostr Writer keeps how a text came about: each change, when it happened and what you deleted. It is encrypted and stays on this Mac.",
            "It is off until you turn it on, and you can turn it off at any time in **Settings › Privacy**. Time without recording remains a visible gap; it is never filled in later.",
            "You can delete the history of one document in the inspector. The document stays.",
            "**File › Export › Private Writing History…** makes an encrypted file for yourself. Its key is shown once.",
        ]
        case .record: [
            "**File › Export › Writing Record…** makes a page you can give to others. It says how much of a text was typed, pasted, dictated and revised, and when. It doesn't show deleted text.",
            "It does not prove that a human wrote the text. Someone can type out what a machine wrote, and no app can see that.",
            "You can sign a record with your Nostr key. A signature shows who stands behind the record and that nobody changed it since. **File › Check Writing Record…** tests one.",
        ]
        case .identity: [
            "On Nostr you are a pair of keys. The public one, *npub*, is your name. The private one, *nsec*, signs what you publish. Nobody can reset it, not even us.",
            "Your private key is in this Mac's Keychain. It isn't synced and is never sent anywhere. **Back it up** in **Settings › Nostr**, for example in a password manager.",
            "If you lose it without a backup, you can't publish under that name again or open its encrypted drafts. Whoever finds it can publish as you, so treat it like a signature that can't be revoked.",
        ]
        case .publishing: [
            "**Publish** (**⇧⌘P**) shows what goes out, under which name and to which relays. Relays are independent servers that pass on what you publish.",
            "As soon as one relay has accepted, your article is out. You can go on writing; the **Outbox** keeps trying the others, also after a restart.",
            "Published means public. You can publish a revision, and readers with the article link see the newest one, but relays may keep older versions. Nothing can take a text back for certain.",
        ]
        case .drafts: [
            "**Publish › Keep Encrypted Draft on Relays** stores a copy of a text that only your key can open. You choose this for each document; it is never on by itself.",
            "Relays see your public key, the time and roughly the size, not the words. If your private key is ever lost to someone else, they can read these drafts, old ones included.",
            "If the draft on the relays and the one on this Mac both changed, you keep both. Removing a draft asks the relays to delete it. They usually do, but nobody can promise it.",
        ]
        case .quickPost: [
            "**⇧⌘N** opens a small window for a short note. **⌘Return** posts it. In **Settings › Nostr** you can choose a shortcut that works in every app.",
            "If you don't post it, the text is still there next time. It is kept as a plain file on this Mac.",
        ]
        case .moving: [
            "To move to another Mac, copy your documents, install Nostr Writer and enter your Nostr key. Earlier versions and writing history stay behind, because their key never leaves this Mac. Export a private history first if you want to keep it.",
            "**Settings › Privacy › Erase Private Data…** deletes everything the app keeps for itself, and your Nostr keys if you ask for it. Do this before you remove the app; moving the app to the Trash leaves this data where it is.",
            "Neither touches your documents or what you published.",
        ]
        case .updates: [
            "**Help › Check for Updates…** opens the page with all versions in your browser. Nostr Writer never downloads or installs anything by itself.",
            "The app needs no server of ours. If we disappeared tomorrow, writing, exporting and publishing would go on working.",
        ]
        }
    }

    func matches(_ search: String) -> Bool {
        search.isEmpty || ([title] + text).contains { $0.localizedStandardContains(search) }
    }
}

@MainActor
private final class HelpSelection: ObservableObject { @Published var topic: HelpTopic? = .writing }

private struct HelpView: View {
    @ObservedObject var selection: HelpSelection
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            List(HelpTopic.allCases.filter { $0.matches(search) }, selection: $selection.topic) {
                Label($0.title, systemImage: $0.symbol)
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search Help")
            .overlay { if !HelpTopic.allCases.contains(where: { $0.matches(search) }) { ContentUnavailableView.search(text: search) } }
            .frame(minWidth: 230)
            .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
        } detail: {
            if let topic = selection.topic {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(topic.title).font(.system(.largeTitle, design: .serif, weight: .semibold)).padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(topic.text, id: \.self) { Text(LocalizedStringKey($0)).lineSpacing(5) }
                    }
                    .font(.system(size: 15)).textSelection(.enabled)
                    .frame(maxWidth: 520, alignment: .leading).padding(36).frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .id(topic)
            }
        }
    }
}

@MainActor
final class HelpWindowController: NSWindowController {
    private let selection = HelpSelection()

    init() {
        let host = NSHostingController(rootView: HelpView(selection: selection))
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.title = "Nostr Writer Help"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 800, height: 540))
        window.contentMinSize = NSSize(width: 560, height: 360)
        window.center()
        window.setFrameAutosaveName("Help")
        super.init(window: window)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ topic: HelpTopic?) {
        if let topic { selection.topic = topic }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
