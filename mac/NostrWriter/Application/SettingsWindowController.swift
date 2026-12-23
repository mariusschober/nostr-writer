import AppKit
import SwiftUI
import WriterFoundation

@MainActor
final class SettingsWindowController: NSWindowController {
    enum Tab: String { case writing, privacy, sound, nostr }

    private let selection = SettingsSelection()

    init(nostr: NostrCenter, sound: SoundPlayer) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        let host = NSHostingController(rootView: SettingsTabs(selection: selection, nostr: nostr, sound: sound).defaultAppStorage(ApplicationEnvironment.defaults))
        // Without this, AppKit resizes the window down to the SwiftUI view's
        // intrinsic size and the preferences collapse into a tiny sliver
        // instead of the 560x560 panel the window is created with.
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 560, height: 560))
        super.init(window: window)
        window.center()
    }
    required init?(coder: NSCoder) { nil }

    func show(_ tab: Tab) { selection.tab = tab }
}

@MainActor
private final class SettingsSelection: ObservableObject { @Published var tab = SettingsWindowController.Tab.writing }

private struct SettingsTabs: View {
    @ObservedObject var selection: SettingsSelection
    let nostr: NostrCenter
    let sound: SoundPlayer

    var body: some View {
        TabView(selection: $selection.tab) {
            SettingsView().tabItem { Label("Writing", systemImage: "character.cursor.ibeam") }.tag(SettingsWindowController.Tab.writing)
            PrivacySettings().tabItem { Label("Privacy", systemImage: "hand.raised") }.tag(SettingsWindowController.Tab.privacy)
            Form {
                Section("Sound") { SoundControls(sound: sound) }
                Section { Text("Made on this Mac, never downloaded. Silence until you choose one.").font(.callout).foregroundStyle(.quiet) }
            }
            .formStyle(.grouped).tabItem { Label("Sound", systemImage: "speaker.wave.2") }.tag(SettingsWindowController.Tab.sound)
            NostrSettingsView(center: nostr).tabItem { Label("Nostr", systemImage: "paperplane") }.tag(SettingsWindowController.Tab.nostr)
        }
        .padding(.top, 8)
    }
}

private struct SettingsView: View {
    @ObservedObject private var preferences = WritePreferences.shared

    var body: some View {
        Form {
            Section("Page") {
                Picker("Paper", selection: $preferences.paper) {
                    ForEach(PaperChoice.allCases, id: \.self) { choice in Text(choice.name).tag(choice) }
                }
                .pickerStyle(.segmented)
                Picker("Typeface", selection: $preferences.face) {
                    ForEach(WriterFace.allCases, id: \.self) { choice in
                        Text(choice.name).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                HStack {
                    Text("Size")
                    Slider(value: $preferences.size, in: WritePreferences.sizes, step: 1)
                    Text("\(Int(preferences.size)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Text("Line")
                    Slider(value: Binding(get: { Double(preferences.measure) }, set: { preferences.measure = Int($0) }), in: 50...90, step: 1)
                    Text("\(preferences.measure) letters").monospacedDigit().frame(width: 72, alignment: .trailing)
                }
                Picker("Light", selection: $preferences.light) {
                    ForEach(PageLight.Mode.allCases, id: \.self) { mode in
                        Text(mode.name).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Picker("Quotes", selection: $preferences.setsQuotes) {
                    Text("By language").tag(true)
                    Text("As typed").tag(false)
                }
                .pickerStyle(.segmented)
                Toggle("Fresh ink", isOn: $preferences.hasFreshInk)
                Toggle("Writing line stays in place", isOn: $preferences.keepsWritingLine)
                Text("Quotes are set while you type: one ⌘Z brings the plain sign back. Everything else changes how your text looks here, never the file.")
                    .font(.callout).foregroundStyle(.quiet)
            }
        }.formStyle(.grouped)
    }
}

private struct PrivacySettings: View {
    @AppStorage("recordingChoice") private var recording = RecordingChoice.off.rawValue
    @AppStorage("keepsVersions") private var keepsVersions = true
    @State private var size: Int?
    @State private var note: String?
    @State private var isEmptying = false

    var body: some View {
        Form {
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
            Section("Writing history") {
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
            }
            Section("Erase") {
                LabeledContent {
                    Button("Erase Private Data…") { PrivateDataEraser.shared.ask() }.accessibilityIdentifier("erase-private-data")
                } label: {
                    Text("Earlier versions, writing history, the list of your texts and settings. Your texts stay where they are.")
                        .font(.callout).foregroundStyle(.quiet)
                }
            }
        }
        .formStyle(.grouped)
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
