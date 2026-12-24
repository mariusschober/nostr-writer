import Foundation

/// A colour as the screen gets it, sRGB from 0 to 1.
public struct Ink: Equatable, Hashable, Sendable {
    public var red, green, blue: Double
    public init(red: Double, green: Double, blue: Double) { (self.red, self.green, self.blue) = (red, green, blue) }
    public init(_ hex: UInt32) { self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }

    /// 0 is this colour, 1 the other.
    public func mixed(with other: Ink, _ share: Double) -> Ink {
        Ink(red: red + (other.red - red) * share, green: green + (other.green - green) * share, blue: blue + (other.blue - blue) * share)
    }

    var luminance: Double {
        func linear(_ part: Double) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// From 1, the same, to 21, black on white.
    public func contrast(to other: Ink) -> Double {
        let one = luminance, two = other.luminance
        return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }

    /// This colour, or as little more of `other` as it needs to stand out from `ground`.
    func raised(to wanted: Double, on ground: Ink, towards other: Ink) -> Ink {
        guard contrast(to: ground) < wanted else { return self }
        for step in 1...100 { let new = mixed(with: other, Double(step) / 100); if new.contrast(to: ground) >= wanted { return new } }
        return other
    }
}

/// Three papers for three kinds of light. Every colour of the app has one job.
public struct Paper: Equatable, Sendable {
    public enum Name: String, CaseIterable, Sendable { case day, lamp, night }

    public let name: Name
    /// The page, the words, the sentence being written.
    public let paper, ink, fresh: Ink
    /// Signs and captions; text outside the light; hairlines; surfaces above the page.
    public private(set) var quiet, rest, line, raise: Ink
    /// Small text that needs attention; the caret; links; what came from elsewhere.
    public let ember, caret, violet, second: Ink
    /// Behind a sentence that is meant; behind a selection.
    public let mark, select: Ink

    /// - Parameter hasMoreContrast: as the system's settings ask for it.
    public init(_ name: Name, hasMoreContrast: Bool = false) {
        let all: [UInt32] = switch name {
        case .day: [0xFAF9FB, 0x1E1A29, 0x403585, 0x6B6576, 0xA29DAD, 0xE5E2EA, 0xFFFFFF, 0xC9431C, 0xE4572E, 0x5A3DB3, 0x1F6F7A, 0xECE7F8, 0xDCD4F4]
        case .lamp: [0xF7F0E4, 0x2B211B, 0x6B3A1E, 0x74695B, 0xB0A595, 0xE6DCCB, 0xFDF8EE, 0xB93E17, 0xDD5128, 0x6A3F9E, 0x2B6A5E, 0xEFE3CF, 0xE9D8BC]
        case .night: [0x15121C, 0xEAE7F0, 0xD0C6F7, 0x9C96AB, 0x5E586D, 0x2B2638, 0x1F1B29, 0xFF935C, 0xFF8A4F, 0xB8A5FE, 0x7CC7CF, 0x2A2342, 0x3A3160]
        }
        let ink = all.map { Ink($0) }
        self.name = name
        (paper, self.ink, fresh, quiet, rest, line, raise) = (ink[0], ink[1], ink[2], ink[3], ink[4], ink[5], ink[6])
        (ember, caret, violet, second, mark, select) = (ink[7], ink[8], ink[9], ink[10], ink[11], ink[12])
        guard hasMoreContrast else { return }
        rest = rest.raised(to: 4.5, on: paper, towards: self.ink)
        quiet = quiet.raised(to: 7, on: paper, towards: self.ink)
        line = line.raised(to: 3, on: paper, towards: self.ink)
    }

    public var isDark: Bool { name == .night }
    /// Behind words that were added since.
    public var insertion: Ink { name == .day ? Ink(0xE9F1F1) : paper.mixed(with: second, name == .lamp ? 0.1 : 0.16) }

    /// Behind words that readers marked.
    public var readerHighlight: Ink { name == .day ? Ink(0xFCE4D8) : paper.mixed(with: caret, name == .lamp ? 0.14 : 0.2) }

    /// The measure of a sentence beside the page.
    public var bars: Ink { name == .day ? Ink(0xA79FBC) : rest }
    /// Words that are gone, and the line through them.
    public var deletion: Ink { name == .day ? Ink(0x8A8497) : quiet }
    public var strike: Ink { name == .day ? Ink(0xB7B0C4) : rest }

    // MARK: What a letter looks like

    /// What a piece of the text is. The page keeps this and not a colour.
    public enum Role: Int, Sendable { case words, mark, link, code }

    /// - Parameter wetness: 1 is fresh ink, 0 is dry.
    public func colour(_ role: Role, _ level: PageLight.Level = .full, wetness: Double = 0) -> Ink {
        switch level {
        case .rest where role == .words || role == .code: wetness > 0 ? rest.mixed(with: fresh, wetness) : rest
        case .rest: rest
        case .near where role == .words || role == .code: wetness > 0 ? quiet.mixed(with: fresh, wetness) : quiet
        case .near: quiet
        case .full:
            switch role {
            case .words, .code: wetness > 0 ? ink.mixed(with: fresh, wetness) : ink
            case .mark: quiet
            case .link: violet
            }
        }
    }
}
