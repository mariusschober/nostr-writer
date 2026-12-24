import Foundation
import WriterFoundation
import WriterNostr

/// What the page Copies says. It never says more than what was fetched back.
enum CopiesWords {
    static func title(_ name: String) -> String { ((name as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// The folder all of these lay in, if it was one.
    static func folder(of names: [String]) -> String? {
        let folders = Set(names.map { ($0 as NSString).deletingLastPathComponent.split(separator: "/").first.map(String.init) ?? "" })
        guard folders.count == 1, let one = folders.first, !one.isEmpty else { return nil }
        return one
    }

    static func moment(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened) : When.day(date, now: now)
    }

    static func clock(_ ahead: Double) -> String {
        let size = abs(ahead), (count, unit) = size >= 86_400 ? (Int((size / 86_400).rounded()), "day") : size >= 3_600 ? (Int((size / 3_600).rounded()), "hour") : (Int((size / 60).rounded()), "minute")
        return "This Mac’s clock is \(count) \(unit)\(count == 1 ? "" : "s") \(ahead > 0 ? "ahead" : "behind")."
    }

    static func number(_ count: Int) -> String { ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"].indices.contains(count) ? ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"][count] : count.formatted() }
    static func texts(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "text" : "texts")" }

    /// Relays that gave back everything.
    static func whole(_ status: SyncStatus) -> [SyncStatus.Relay] { status.relays.filter { status.texts > 0 && $0.missing == 0 && $0.kept == status.texts } }

    static func head(_ status: SyncStatus, isOn: Bool, count: Int) -> String {
        guard isOn, !status.relays.isEmpty else {
            return count == 0 ? "What you write here is on this Mac, and nowhere else." : count == 1 ? "Your text is on this Mac, and nowhere else." : "All \(count.formatted()) texts are on this Mac, and nowhere else."
        }
        let all = status.texts, whole = whole(status)
        if all == 0 { return "There is nothing to copy yet." }
        if !whole.isEmpty { return "\(all == 1 ? "Your text is" : "All \(all.formatted()) texts are") in at least \(number(whole.count + 1)) places." }
        let best = status.relays.map(\.kept).max() ?? 0
        return best == 0 ? "Your texts are on this Mac, and on their way to your relays." : "\(best.formatted()) of \(texts(all)) are in a second place. The rest is on its way."
    }

    static func below(_ status: SyncStatus, isOn: Bool, now: Date = Date()) -> String {
        guard isOn, !status.relays.isEmpty else { return "A relay is a small computer on the internet that keeps what it is given. It gets your texts closed, and only your Macs and one sheet of paper can open them." }
        let whole = whole(status)
        guard !whole.isEmpty, let oldest = whole.compactMap(\.checked).min() else { return "A text counts only once the app has fetched it back from a relay and compared it with this Mac." }
        let isToday = Calendar.current.isDate(oldest, inSameDayAs: now), what = status.texts == 1 ? "it" : "every one of them"
        return "The app fetched \(what) back from \(whole.count == 1 ? "a relay" : "\(number(whole.count)) relays") \(isToday ? "today at \(oldest.formatted(date: .omitted, time: .shortened))" : "and looked at the oldest one on \(When.day(oldest, now: now))"), and compared it with this Mac, sentence by sentence."
    }

    /// - Returns: what stands under a relay, and whether all is well there
    static func relay(_ one: SyncStatus.Relay, of status: SyncStatus) -> (text: String, isWell: Bool) {
        let login = one.relay.login.namesAuthor ? " The app logs in as you." : "", counted = "\(one.kept.formatted()) of \(texts(status.texts)) read back."
        let isWhole = one.missing == 0 && one.kept == status.texts
        switch one.state {
        case .resting, .asking, .inStep: return (counted + login, isWhole)
        case .waiting: return (counted + " It asked for a pause, and the app goes on by itself.", isWhole)
        case .failing: return (counted + " It doesn’t answer now, and the app keeps trying.", false)
        case .refusing(let why):
            let others = whole(status).filter { $0.id != one.id }.count
            let rest = others == 0 ? "" : others == 1 ? " The other one has it." : " The other \(number(others)) have it."
            if isTooLarge(why) { return ("Refused something: too large for it." + rest, false) }
            if isAboutPeople(why) { return ("It only takes texts from people it knows." + rest, false) }
            return ("It did not take everything: “\(plain(why))”." + rest, false)
        case .wrongClock(let ahead): return (clock(ahead) + " Your texts wait here until it is right.", false)
        }
    }

    static func isTooLarge(_ why: String) -> Bool { ["too large", "too big", "too long", "size"].contains { why.lowercased().contains($0) } }
    static func isAboutPeople(_ why: String) -> Bool { ["auth-required", "restricted"].contains { why.hasPrefix($0) } }
    /// Without the word for machines in front.
    private static func plain(_ why: String) -> String {
        guard let end = why.firstIndex(of: ":"), why[..<end].allSatisfy({ $0.isLetter || $0 == "-" }) else { return why }
        return why[why.index(after: end)...].trimmingCharacters(in: .whitespaces)
    }

    static func trial(_ outcome: RelayTrial.Outcome, _ address: String) -> String {
        let host = SyncRelay(address: address).host
        return switch outcome {
        case .works: "\(host) took a test, gave it back, and forgot it again."
        case .wantsName: "\(host) only takes texts from people it knows."
        case .givesNothingBack: "\(host) takes texts, but doesn’t give them back. It doesn’t count."
        case .wantsPayment: "\(host) wants to be paid first."
        case .refuses(let why): why.isEmpty ? "\(host) did not take a test." : "\(host) did not take a test: “\(plain(why))”."
        case .unreachable(let why): "\(host): \(why)"
        case .wrongClock(let ahead): clock(ahead)
        }
    }

    static func mac(_ card: LibraryItem.MacCard, now: Date = Date()) -> String {
        "Last wrote \(lastWrote(card, now))." + (card.drive.map { " It keeps its texts in \($0)." } ?? "")
    }
    private static func lastWrote(_ card: LibraryItem.MacCard, _ now: Date) -> String {
        let said = When.said(Date(timeIntervalSince1970: Double(card.wrote)), now: now)
        return said == "now" ? "just now" : said == "yesterday" ? said : said.first?.isNumber == true && said.contains(":") ? "at \(said)" : "on \(said)"
    }

    static let whatARelaySees = "What a relay can see: that something was stored, when, roughly how much, and the internet address it came from. Not one word, no title, and not whose text it is, unless you have it log in as you."
}
