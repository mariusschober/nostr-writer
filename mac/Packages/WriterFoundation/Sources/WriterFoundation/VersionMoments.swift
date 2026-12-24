/// Decides when an earlier version of a text is worth keeping. All times are
/// seconds on one rising clock.
public struct VersionMoments: Equatable, Sendable {
    public enum Moment: Sendable { case begin, big }

    public static let rest = 120.0, longPause = 1_800.0, betweenSentences = 20.0, big = 200

    public private(set) var lastChange: Double?
    private var lastSentence = -Double.infinity
    private var hasRested = true

    public init() {}

    /// Says whether the text as it was before this change should be kept.
    /// - Parameter size: letters that go or come, whichever are more.
    public mutating func changes(at now: Double, size: Int) -> Moment? {
        defer { lastChange = now; hasRested = false }
        guard let lastChange, now - lastChange < Self.longPause else { return .begin }
        return size > Self.big ? .big : nil
    }

    /// When the hands will have rested, or nil if they already have.
    public var restDue: Double? { hasRested ? nil : lastChange.map { $0 + Self.rest } }
    public mutating func rested() { hasRested = true }

    /// The caret left a sentence that reads differently now.
    public mutating func leavesSentence(at now: Double) -> Bool {
        guard now - lastSentence >= Self.betweenSentences else { return false }
        lastSentence = now
        return true
    }
}
