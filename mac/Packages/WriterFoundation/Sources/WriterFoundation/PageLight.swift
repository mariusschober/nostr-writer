/// The light on the page: what is being written lies in it, the rest is quiet.
public struct PageLight: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable {
        case off, sentence, paragraph
        public var next: Mode { switch self { case .off: .sentence; case .sentence: .paragraph; case .paragraph: .off } }
    }
    public enum Level: Sendable { case full, near, rest }

    /// Nothing is lit when there is no light, and then everything has its full colour.
    public private(set) var lit: Range<Int>?
    /// The rest of the paragraph around a lit sentence.
    public private(set) var near: Range<Int>?

    public init() {}

    /// - Parameters:
    ///   - sentence: from the first to the last sentence that is touched
    ///   - paragraph: from the first to the last paragraph that is touched
    public init(_ mode: Mode, sentence: Range<Int>, paragraph: Range<Int>) {
        switch mode {
        case .off: break
        case .sentence: lit = sentence; near = paragraph
        case .paragraph: lit = paragraph; near = paragraph
        }
    }

    public func level(at place: Int) -> Level {
        guard let lit else { return .full }
        return lit.contains(place) ? .full : near?.contains(place) == true ? .near : .rest
    }

    public var edges: [Int] { [lit, near].compactMap { $0 }.flatMap { [$0.lowerBound, $0.upperBound] } }

    /// Whether the other light falls on the same words, so that nothing has to change slowly.
    public func isSame(as other: PageLight) -> Bool {
        switch (lit, other.lit) {
        case (nil, nil): true
        case (let one?, let two?): one.lowerBound == two.lowerBound || one.overlaps(two)
        default: false
        }
    }

    /// The text changed. The light goes along until it is set anew.
    public mutating func edited(_ span: EditSpan) { lit = lit?.moved(by: span); near = near?.moved(by: span) }
}

extension Range<Int> {
    /// Where a stretch of the text lies after a change. What is typed at its end is not part of it.
    public func moved(by span: EditSpan) -> Range<Int> {
        let delta = span.newEnd - span.oldEnd
        if upperBound <= span.start { return self }
        if lowerBound >= span.oldEnd { return (lowerBound + delta)..<(upperBound + delta) }
        let lower = Swift.min(lowerBound, span.start), upper = Swift.max(upperBound, span.oldEnd) + delta
        return lower..<Swift.max(lower, upper)
    }
}

extension EditSpan {
    /// Where a stretch lies after the change, or nil if nothing of it is left.
    public func moves(_ range: Range<Int>) -> Range<Int>? {
        let new = range.moved(by: self)
        return new.isEmpty || range.lowerBound >= start && range.upperBound <= oldEnd ? nil : new
    }
}
