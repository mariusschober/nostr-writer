/// Decides when a text is written to its file: soon after the hands rest, and
/// often enough while they don't. A long text waits longer, so that a novel
/// doesn't keep the disk busy. All times are seconds on one rising clock.
public struct AutosaveClock: Equatable, Sendable {
    public static let pause = 2.0, longestWait = 10.0
    private static let retries = [5.0, 15, 60]

    public private(set) var firstUnsaved: Double?
    public private(set) var isSaving = false
    private var lastChange = 0.0
    private var lastSave = -Double.infinity
    private var failures = 0, failedAt = 0.0

    public init() {}

    public var hasUnsavedWords: Bool { firstUnsaved != nil }
    public var hasFailed: Bool { failures > 0 }

    public static func wait(bytes: Int) -> Double { min(longestWait, max(pause, Double(bytes) / 65_536)) }

    public mutating func changed(at now: Double) {
        firstUnsaved = firstUnsaved ?? now
        lastChange = now
    }

    /// The moment for the next save, or nil while there is nothing to do.
    public func due(bytes: Int) -> Double? {
        guard let firstUnsaved, !isSaving else { return nil }
        if failures > 0 { return failedAt + Self.retries[min(failures, Self.retries.count) - 1] }
        let wait = Self.wait(bytes: bytes)
        return max(min(lastChange + Self.pause, firstUnsaved + wait), lastSave + wait)
    }

    /// What is typed from now on belongs to the next save.
    public mutating func began() { isSaving = true; firstUnsaved = nil }

    public mutating func saved(at now: Double) { isSaving = false; failures = 0; lastSave = now }

    public mutating func failed(at now: Double) {
        isSaving = false; failures += 1; failedAt = now
        firstUnsaved = firstUnsaved ?? now
    }
}
