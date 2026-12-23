import Foundation

/// What a line in ⌘O means beyond words to look for.
public enum Asked: Equatable, Sendable {
    /// Minutes of writing, with the page locked or not.
    case session(minutes: Int, isLocked: Bool)
    case words(Int)
    case sentence(Int)
    case size(Int)
    case paper(String)

    /// Everything the line can mean, the likeliest first. Words are looked for as well.
    public static func meanings(of line: String) -> [Asked] {
        let parts = line.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = parts.first, parts.count <= 2 else { return [] }
        if parts.count == 1 {
            if ["day", "lamp", "night"].contains(first) { return [.paper(first)] }
            if let number = Int(first), first.allSatisfy(\.isNumber), (1...99_999).contains(number) { return [.sentence(number)] }
            return []
        }
        guard let number = Int(parts[1]), number > 0 else { return [] }
        switch first {
        case "write":
            var found: [Asked] = number <= 240 ? [.session(minutes: number, isLocked: true), .session(minutes: number, isLocked: false)] : []
            // "write 45" can also mean ten times as many words: nobody aims at 45.
            let words = number < 100 ? number * 10 : number
            if words <= 100_000 { found.append(.words(words)) }
            return found
        case "size": return (14...32).contains(number) ? [.size(number)] : []
        default: return []
        }
    }

    public var title: String {
        switch self {
        case .session(let minutes, let isLocked): "Write for \(minutes) \(minutes == 1 ? "minute" : "minutes"), \(isLocked ? "locked" : "gently")"
        case .words(let count): "Write \(count) words"
        case .sentence(let number): "Go to sentence \(number)"
        case .size(let size): "Size \(size)"
        case .paper(let name): name.prefix(1).uppercased() + name.dropFirst()
        }
    }
}

/// When a text was last written, the way one would say it.
public enum When {
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    public static func said(_ moment: Date, now: Date, calendar: Calendar = .current, usesTwelveHours: Bool = false) -> String {
        let gone = now.timeIntervalSince(moment)
        if gone < 120 { return "now" }
        if calendar.isDate(moment, inSameDayAs: now) {
            let parts = calendar.dateComponents([.hour, .minute], from: moment), hour = parts.hour ?? 0, minute = String(format: "%02d", parts.minute ?? 0)
            guard usesTwelveHours else { return String(format: "%02d", hour) + ":" + minute }
            return "\(hour % 12 == 0 ? 12 : hour % 12):\(minute) \(hour < 12 ? "am" : "pm")"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(moment, inSameDayAs: yesterday) { return "yesterday" }
        return day(moment, now: now, calendar: calendar)
    }

    /// "12 December", with the year if it is another one.
    public static func day(_ moment: Date, now: Date, calendar: Calendar = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.day, .month, .year], from: moment), here = "\(parts.day ?? 1) \(months[(parts.month ?? 1) - 1])"
        return parts.year == gregorian.component(.year, from: now) ? here : "\(here) \(parts.year ?? 0)"
    }
}
