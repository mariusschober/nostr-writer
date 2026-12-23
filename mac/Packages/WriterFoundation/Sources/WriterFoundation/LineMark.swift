/// The sign a line begins with, such as "## ", "> " or "- [ ] ". It hangs outside
/// the column, and it belongs to no sentence.
public struct LineMark: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case none, heading(Int), quote, list }

    public var kind = Kind.none
    /// UTF-16 of the spaces before the sign, the sign and the space after it.
    public var length = 0
    /// How deep a list lies in another, at most 4.
    public var level = 0

    public init() {}

    /// - Parameter line: with or without its end.
    public init(_ line: [UInt16]) {
        func at(_ place: Int) -> UInt16 { place < line.count ? line[place] : 0 }
        func isSpace(_ one: UInt16) -> Bool { one == 32 || one == 9 }
        var place = 0
        if at(0) == 35 { // #
            while at(place) == 35 { place += 1 }
            if place <= 6, isSpace(at(place)) { kind = .heading(place); length = place + 1 }
            return
        }
        if at(0) == 62 { // >
            while at(place) == 62 { place += 1; if at(place) == 32 { place += 1 } }
            kind = .quote; length = place
            return
        }
        var depth = 0
        while isSpace(at(place)) { depth += at(place) == 9 ? 2 : 1; place += 1 }
        let sign = at(place)
        if sign == 45 || sign == 42 || sign == 43 { place += 1 } // - * +
        else {
            let digits = place
            while (48...57).contains(at(place)) { place += 1 }
            guard (1...9).contains(place - digits), at(place) == 46 || at(place) == 41 else { return } // . )
            place += 1
        }
        guard isSpace(at(place)) else { return }
        while isSpace(at(place)) { place += 1 }
        // A box to tick is part of the sign.
        if at(place) == 91, [32, 88, 120].contains(at(place + 1)), at(place + 2) == 93, isSpace(at(place + 3)) {
            place += 3
            while isSpace(at(place)) { place += 1 }
        }
        kind = .list; length = place; level = min(4, depth / 2)
    }
}
