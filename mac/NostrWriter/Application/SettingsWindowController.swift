import AppKit
import SwiftUI
import WriterFoundation

@MainActor
final class SettingsWindowController: NSWindowController {
    enum Tab: String { case writing, sound, nostr }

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
            Form {
                Section("Sound") { SoundControls(sound: sound) }
                Section { Text("Made on this Mac, never downloaded. Silence until you choose one.").font(.callout).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped).tabItem { Label("Sound", systemImage: "speaker.wave.2") }.tag(SettingsWindowController.Tab.sound)
            NostrSettingsView(center: nostr).tabItem { Label("Nostr", systemImage: "paperplane") }.tag(SettingsWindowController.Tab.nostr)
        }
        .padding(.top, 8)
    }
}

private struct SettingsView: View {
    @AppStorage("recordingChoice") private var recording = RecordingChoice.off.rawValue
    @AppStorage("editorFontChoice") private var fontChoice = EditorFontChoice.mono.rawValue
    @AppStorage("editorFontSize") private var fontSize = 18.0
    @AppStorage("editorMeasure") private var measure = 72
    @AppStorage("editorFocusMode") private var focusMode = EditorFocusMode.off.rawValue
    @AppStorage("editorTypewriterScrolling") private var typewriter = false

    var body: some View {
        Form {
            Section("Editor") {
                Picker("Typeface", selection: $fontChoice) {
                    ForEach(EditorFontChoice.allCases, id: \.rawValue) { choice in
                        Text(choice.displayName).tag(choice.rawValue)
                    }
                }
                .pickerStyle(.menu)
                HStack {
                    Text("Size")
                    Slider(value: $fontSize, in: 13...32, step: 1)
                    Text("\(Int(fontSize)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Text("Measure")
                    Slider(value: Binding(get: { Double(measure) }, set: { measure = Int($0) }), in: 50...100, step: 1)
                    Text("\(measure) chars").monospacedDigit().frame(width: 72, alignment: .trailing)
                }
                Picker("Focus", selection: $focusMode) {
                    ForEach(EditorFocusMode.allCases, id: \.rawValue) { mode in
                        Text(mode.displayName).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("Typewriter scrolling", isOn: $typewriter)
                Text("Presentation only. The exact source bytes are never rewritten by these preferences.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Recording & Privacy") {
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
                    .font(.callout).foregroundStyle(.secondary)
                Text("Recording starts prospectively. Deleting local history does not delete your document and cannot recall a writing record you already exported.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).padding()
    }
}
