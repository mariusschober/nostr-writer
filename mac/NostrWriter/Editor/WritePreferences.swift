import AppKit
import WriterFoundation

/// How the page looks and behaves. Nothing here ever changes a letter of a text.
/// Settings change it and every open window follows.
@MainActor
final class WritePreferences: ObservableObject {
    static let shared = WritePreferences()
    static let didChangeNotification = Notification.Name("WriterWritePreferencesDidChange")
    nonisolated static let paperKey = "editorPaper"
    static let sizes = 14.0...32.0, measures = 50...90

    private let chosenDefaults: UserDefaults?
    private var defaults: UserDefaults { chosenDefaults ?? ApplicationEnvironment.defaults }

    init(defaults: UserDefaults? = nil) { chosenDefaults = defaults }

    var paper: PaperChoice {
        get { PaperChoice(rawValue: defaults.string(forKey: Self.paperKey) ?? "") ?? .mac }
        set {
            guard newValue != paper else { return }
            defaults.set(newValue.rawValue, forKey: Self.paperKey)
            newValue.adopt()
            changed()
        }
    }

    var face: WriterFace {
        get { WriterFace(saved: defaults.string(forKey: "editorFontChoice")) }
        set { set(newValue.rawValue, "editorFontChoice") }
    }

    /// The size as it is set. The number is that of Recursive.
    var size: Double {
        get { min(max(defaults.object(forKey: "editorFontSize") as? Double ?? 20, Self.sizes.lowerBound), Self.sizes.upperBound) }
        set { defaults.removeObject(forKey: "editorZoom"); set(min(max(newValue, Self.sizes.lowerBound), Self.sizes.upperBound), "editorFontSize") }
    }

    /// The size on the page: as it is set, or a few steps larger or smaller for now.
    var shownSize: Double { min(max(size + defaults.double(forKey: "editorZoom"), Self.sizes.lowerBound), Self.sizes.upperBound) }
    func zoom(by steps: Double) { set(min(max(shownSize + steps, Self.sizes.lowerBound), Self.sizes.upperBound) - size, "editorZoom") }
    func endZoom() { set(0.0, "editorZoom") }

    /// Characters in a line.
    var measure: Int {
        get { min(max(defaults.object(forKey: "editorMeasure") as? Int ?? 68, Self.measures.lowerBound), Self.measures.upperBound) }
        set { set(min(max(newValue, Self.measures.lowerBound), Self.measures.upperBound), "editorMeasure") }
    }

    var light: PageLight.Mode {
        get { PageLight.Mode(rawValue: defaults.string(forKey: "editorFocusMode") ?? "") ?? .off }
        set { set(newValue.rawValue, "editorFocusMode") }
    }

    var keepsWritingLine: Bool {
        get { defaults.bool(forKey: "editorTypewriterScrolling") }
        set { set(newValue, "editorTypewriterScrolling") }
    }

    var hasFreshInk: Bool {
        get { defaults.object(forKey: "editorFreshInk") as? Bool ?? true }
        set { set(newValue, "editorFreshInk") }
    }

    /// Quotes, dashes and points as the language of the text sets them, or as typed.
    var setsQuotes: Bool {
        get { defaults.object(forKey: "editorSetsQuotes") as? Bool ?? true }
        set { set(newValue, "editorSetsQuotes") }
    }

    /// Red lines under half a word are the opposite of a page to write on.
    var checksSpelling: Bool {
        get { defaults.bool(forKey: "editorChecksSpelling") }
        set { set(newValue, "editorChecksSpelling") }
    }
    var checksGrammar: Bool {
        get { defaults.bool(forKey: "editorChecksGrammar") }
        set { set(newValue, "editorChecksGrammar") }
    }

    private func set(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        changed()
    }

    private func changed() {
        objectWillChange.send()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

extension PageLight.Mode {
    var name: String {
        switch self {
        case .off: "Off"
        case .sentence: "Sentence"
        case .paragraph: "Paragraph"
        }
    }
}
