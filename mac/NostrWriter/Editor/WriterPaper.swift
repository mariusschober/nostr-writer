import AppKit
import SwiftUI
import WriterFoundation

extension Ink {
    var colour: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

/// Which paper lies on the desk.
enum PaperChoice: String, CaseIterable, Sendable {
    /// Day or Night, as the Mac is set.
    case mac, day, lamp, night

    var name: String {
        switch self {
        case .mac: "As the Mac"
        case .day: "Day"
        case .lamp: "Lamp"
        case .night: "Night"
        }
    }

    func paper(for appearance: NSAppearance) -> Paper {
        let name: Paper.Name = switch self {
        case .mac: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .night : .day
        case .day: .day
        case .lamp: .lamp
        case .night: .night
        }
        return Paper(name, hasMoreContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    /// Buttons and sheets follow the paper.
    @MainActor
    func adopt() {
        let appearance: NSAppearance? = switch self {
        case .mac: Self.given
        case .day, .lamp: NSAppearance(named: .aqua)
        case .night: NSAppearance(named: .darkAqua)
        }
        if NSApplication.shared.appearance?.name != appearance?.name { NSApplication.shared.appearance = appearance }
    }

    /// Tests decide this instead of the Mac.
    @MainActor private static var given: NSAppearance? {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["NW_TEST_APPEARANCE"] {
        case "dark": return NSAppearance(named: .darkAqua)
        case "light": return NSAppearance(named: .aqua)
        default: return nil
        }
        #else
        return nil
        #endif
    }
}

/// The colours of the paper on the desk, for everything around the page.
enum WriterColor {
    static var paper: NSColor { dynamic(\.paper) }
    /// Always the same object, so that the page can tell that a letter wears it already.
    static let ink = dynamic(\.ink)
    static var caret: NSColor { dynamic(\.caret) }
    static var mark: NSColor { dynamic(\.mark) }
    static var link: NSColor { dynamic(\.violet) }
    static var quiet: NSColor { dynamic(\.quiet) }
    static var line: NSColor { dynamic(\.line) }
    static var raise: NSColor { dynamic(\.raise) }
    static var rest: NSColor { dynamic(\.rest) }
    static var select: NSColor { dynamic(\.select) }
    static var second: NSColor { dynamic(\.second) }
    static var ember: NSColor { dynamic(\.ember) }
    static var insertion: NSColor { dynamic(\.insertion) }
    static var readerHighlight: NSColor { dynamic(\.readerHighlight) }

    /// What a raised paper throws on the one below. Light ink would make it glow at night.
    static var shade: NSColor {
        NSColor(name: nil) { appearance in
            let choice = PaperChoice(rawValue: ApplicationEnvironment.defaults.string(forKey: WritePreferences.paperKey) ?? "") ?? .mac, paper = choice.paper(for: appearance)
            return paper.isDark ? .black : paper.ink.colour
        }
    }

    private static func dynamic(_ part: KeyPath<Paper, Ink> & Sendable) -> NSColor {
        NSColor(name: nil) { appearance in
            let choice = PaperChoice(rawValue: ApplicationEnvironment.defaults.string(forKey: WritePreferences.paperKey) ?? "") ?? .mac
            return choice.paper(for: appearance)[keyPath: part].colour
        }
    }
}

extension ShapeStyle where Self == Color {
    /// Captions beside or below the words that matter.
    static var quiet: Color { Color(nsColor: WriterColor.quiet) }
}
