/// Where the page stands so that the hands write at one height. A pure decision:
/// it knows only the caret, the visible part and what happened.
public struct WritingLine: Equatable, Sendable {
    public enum Reason: Sendable { case typing, switchedOn }

    /// The height, from the upper edge of the window, at which typing began.
    public private(set) var anchor: Double?
    public var isOn = false

    public static let place = 0.45, margin = 130.0

    public init(isOn: Bool = false) { self.isOn = isOn }

    /// The author looks elsewhere: the next key sets a new height.
    public mutating func pause() { anchor = nil }

    /// The new upper edge of the visible part, or nil if the page stays.
    /// - Parameters:
    ///   - caret: upper edge and height of the line with the caret, in the page
    ///   - visible: upper edge and height of what is in sight, in the page
    public mutating func follow(caret: (y: Double, height: Double), visible: (y: Double, height: Double), _ reason: Reason) -> Double? {
        let middle = visible.height * Self.place
        let isOutside = caret.y + caret.height <= visible.y || caret.y >= visible.y + visible.height
        switch reason {
        case .switchedOn:
            guard isOn else { anchor = nil; return nil }
            anchor = middle
            return changed(caret.y - middle, visible.y)
        case .typing where isOn:
            if isOutside { anchor = middle }
            guard let anchor else { anchor = caret.y - visible.y; return nil }
            return changed(caret.y - anchor, visible.y)
        case .typing:
            if isOutside { return changed(caret.y - middle, visible.y) }
            let margin = min(Self.margin, visible.height / 3)
            let below = caret.y + caret.height + margin - (visible.y + visible.height)
            return below > 0 ? changed(visible.y + below, visible.y) : nil
        }
    }

    private func changed(_ new: Double, _ old: Double) -> Double? { abs(new - old) < 0.5 ? nil : new }
}
