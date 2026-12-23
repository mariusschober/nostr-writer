import AppKit
import WriterFoundation

/// Native typography and focus preferences. Nothing here rewrites source bytes:
/// the editor's display attributes and these preferences never change `SourceSnapshot`.
enum EditorFontChoice: String, CaseIterable, Sendable {
    case mono, sans, georgia

    var displayName: String {
        switch self {
        case .mono: "System Mono"
        case .sans: "System Sans"
        case .georgia: "Georgia"
        }
    }

    func font(ofSize size: CGFloat) -> NSFont {
        switch self {
        case .mono: .monospacedSystemFont(ofSize: size, weight: .regular)
        case .sans: .systemFont(ofSize: size)
        case .georgia: NSFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
        }
    }
}

/// Voluntary presentation focus. This is not a locked session and imposes no
/// restrictions; Stage 07 owns enforcement, sound and global restrictions.
enum EditorFocusMode: String, CaseIterable, Sendable {
    case off, sentence, paragraph

    var displayName: String {
        switch self {
        case .off: "Off"
        case .sentence: "Sentence"
        case .paragraph: "Paragraph"
        }
    }
}

/// The editor preferences of the app. Settings change them and every open window
/// follows, without touching a document.
@MainActor
final class WritePreferences: ObservableObject {
    static let shared = WritePreferences()
    static let didChangeNotification = Notification.Name("WriterWritePreferencesDidChange")

    private let chosenDefaults: UserDefaults?
    private var defaults: UserDefaults { chosenDefaults ?? ApplicationEnvironment.defaults }

    init(defaults: UserDefaults? = nil) { chosenDefaults = defaults }

    var fontChoice: EditorFontChoice {
        get { EditorFontChoice(rawValue: defaults.string(forKey: "editorFontChoice") ?? "") ?? .mono }
        set { set(newValue.rawValue, "editorFontChoice") }
    }

    /// Point size, clamped to the contracted 13...32 range.
    var fontSize: Double {
        get { clamped(defaults.object(forKey: "editorFontSize") as? Double ?? 18, 13, 32) }
        set { set(clamped(newValue, 13, 32), "editorFontSize") }
    }

    /// Preferred measure in characters, clamped to the contracted 50...100 range.
    var measure: Int {
        get { Int(clamped(Double(defaults.object(forKey: "editorMeasure") as? Int ?? 72), 50, 100)) }
        set { set(Int(clamped(Double(newValue), 50, 100)), "editorMeasure") }
    }

    var focusMode: EditorFocusMode {
        get { EditorFocusMode(rawValue: defaults.string(forKey: "editorFocusMode") ?? "") ?? .off }
        set { set(newValue.rawValue, "editorFocusMode") }
    }

    var typewriterScrolling: Bool {
        get { defaults.bool(forKey: "editorTypewriterScrolling") }
        set { set(newValue, "editorTypewriterScrolling") }
    }

    private func clamped(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }

    private func set(_ value: Any, _ key: String) {
        objectWillChange.send()
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
