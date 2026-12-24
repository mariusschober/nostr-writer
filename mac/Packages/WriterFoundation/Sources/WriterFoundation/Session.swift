import Foundation

/// What the author asks for before a session starts.
public struct FocusPlan: Equatable, Codable, Sendable {
    public var isLocked: Bool, isWordGoal: Bool, minutes: Int, words: Int, clipboard: ClipboardPolicy, sound: Soundscape?

    public init(isLocked: Bool = true, isWordGoal: Bool = false, minutes: Int = 25, words: Int = 500, clipboard: ClipboardPolicy = .off, sound: Soundscape? = nil) {
        (self.isLocked, self.isWordGoal, self.minutes, self.words, self.clipboard, self.sound) = (isLocked, isWordGoal, minutes, words, clipboard, sound)
    }

    public static let minuteChoices = [25, 45, 60, 90], wordChoices = [500, 1_000]

    public var goal: FocusGoal { isWordGoal ? .words(target: words) : .time(minutes: minutes) }
    /// A word goal only means something if pasting can't reach it.
    public var restrictions: FocusRestrictions {
        guard isLocked else { return FocusRestrictions() }
        return FocusRestrictions(clipboard: isWordGoal && clipboard == .off ? .blockExternalInsertion : clipboard)
    }

    public var amount: Int {
        get { isWordGoal ? words : minutes }
        set { if isWordGoal { words = newValue } else { minutes = newValue } }
    }
    public var range: ClosedRange<Int> { isWordGoal ? FocusGoal.wordRange : FocusGoal.timeRange }
    public var isPossible: Bool { range.contains(amount) }

    /// ↑ and ↓. What was typed is brought to the next round number first.
    public mutating func step(up: Bool) {
        let size = isWordGoal ? 50 : 5
        let next = up ? (amount / size + 1) * size : ((amount + size - 1) / size - 1) * size
        amount = min(max(next, range.lowerBound), range.upperBound)
    }

    // MARK: Words

    public var title: String { isWordGoal ? "\(words.formatted()) \(words == 1 ? "word" : "words")" : "\(minutes) \(minutes == 1 ? "minute" : "minutes")" }
    public var explanation: String {
        guard isLocked else { return "Everything else steps back. You can leave whenever you like." }
        let all = "This Mac stays on this page until then. You can always end early: it takes ten seconds, and your text stays."
        return isWordGoal ? all + " Only words you type count." : all
    }
    /// Why the goal can't be this one.
    public var problem: String? {
        isPossible ? nil : isWordGoal ? "Choose between 50 and 20,000 words." : "Choose between 1 and 240 minutes."
    }
}

/// A number typed without a field: the first digit begins it, the next ones go on.
public struct TypedGoal: Equatable, Sendable {
    private var isGoingOn = false
    public init() {}
    public mutating func type(_ digit: Int, into plan: inout FocusPlan) {
        let longer = plan.amount * 10 + digit
        if isGoingOn, longer <= plan.range.upperBound { plan.amount = longer } else if digit > 0 { plan.amount = digit } else { return }
        isGoingOn = true
    }
    public mutating func delete(from plan: inout FocusPlan) {
        plan.amount /= 10; isGoingOn = true
    }
    /// Anything else the hands do ends the number.
    public mutating func rest() { isGoingOn = false }
}

extension FocusState {
    /// How much of the line has burnt, 0 to 1. While a lock is left early it burns back.
    public var burnt: Double {
        let part = switch goal {
        case .time(let minutes): accumulatedActiveSeconds / Double(max(1, minutes) * 60)
        case .words(let target): Double(wordProgress) / Double(max(1, target))
        case nil: 0.0
        }
        let whole = phase == .completed ? 1 : min(max(part, 0), 1)
        return phase == .exiting ? whole * min(1, max(0, (exitCountdownRemaining ?? 0) / FocusReducer.emergencyExitSeconds)) : whole
    }

    /// Seconds until the line has to be drawn again, or nil if time doesn't move
    /// it. Never more often than once a second, and never past the goal.
    public func nextStep(width: Double, scale: Double) -> Double? {
        guard phase == .active, isCounting, case .time(let minutes) = goal else { return nil }
        let all = Double(minutes * 60), left = max(0, all - accumulatedActiveSeconds)
        let perPixel = all / max(1, width * scale)
        let steps = max(1, (1 / perPixel).rounded(.up)) * perPixel
        return min(max(1, steps), max(left, 0.001))
    }

    /// What somebody reads who asks.
    public var remaining: String {
        switch goal {
        case .time(let minutes):
            let left = max(1, Int(((Double(minutes * 60) - accumulatedActiveSeconds) / 60).rounded(.up)))
            return "Another \(left) \(left == 1 ? "minute" : "minutes")"
        case .words(let target):
            let left = max(1, target - wordProgress)
            return "Another \(left.formatted()) \(left == 1 ? "word" : "words")"
        case nil: return ""
        }
    }

    /// The last sentence. The same voice whether the goal was reached or not.
    public var farewell: String {
        let past = max(1, Int((allSeconds / 60).rounded(.down)))
        let minutes = "\(past) \(past == 1 ? "minute" : "minutes")", words = "\(typedWords.formatted()) \(typedWords == 1 ? "word" : "words")"
        let sentence: String
        if case .words(let target) = goal, phase == .completed { sentence = "\(target.formatted()) words in \(minutes)." }
        else { sentence = typedWords > 0 ? "\(minutes), \(words)." : "\(minutes)." }
        return mode == .locked ? sentence + " The Mac is yours again." : sentence
    }
}

/// When the end may be shown. The goal is often reached inside a sentence, and
/// that sentence comes first.
public enum SessionPause {
    /// Seconds without a key: three after a finished sentence, ten otherwise.
    public static func length(before caret: String) -> Double {
        let end = caret.reversed().drop { $0 == " " || $0.isNewline || "\"'”’»)*_".contains($0) }.first
        guard let end else { return 3 }
        return ".!?…。！？".contains(end) ? 3 : 10
    }
}
