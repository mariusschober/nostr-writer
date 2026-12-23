/// Everything that changed between two versions of a text, as one stretch. A text
/// storage reports each change in the text as it is by then; together they are the
/// stretch from the first change to the last. Positions are UTF-16.
public struct EditSpan: Equatable, Sendable {
    public private(set) var start: Int
    /// Where the stretch ends in the earlier version, and where in the later one.
    public private(set) var oldEnd: Int, newEnd: Int

    /// - Parameter new: where the change is, in the text after it.
    public init(_ new: Range<Int>, delta: Int) { start = new.lowerBound; newEnd = new.upperBound; oldEnd = new.upperBound - delta }

    public mutating func add(_ new: Range<Int>, delta: Int) {
        let before = max(newEnd, new.upperBound - delta)
        oldEnd += before - newEnd
        newEnd = before + delta
        start = min(start, new.lowerBound)
    }
}
