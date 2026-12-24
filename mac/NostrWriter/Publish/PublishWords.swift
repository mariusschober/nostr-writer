import Foundation
import WriterFoundation
import WriterNostr

/// What the page Publish says, in one place, so that it can be read and tested
/// without a window.
enum PublishWords {
    static func day(_ seconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(seconds))
        return calendar.isDate(date, inSameDayAs: now) ? "today" : When.day(date, now: now, calendar: calendar)
    }
    static func fullDay(_ date: Date, calendar: Calendar = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_GB"); format.timeZone = calendar.timeZone; format.dateFormat = "d MMMM yyyy"
        return format.string(from: date)
    }
    static func on(_ seconds: Int64, now: Date = Date()) -> String { let day = day(seconds, now: now); return day == "today" ? day : "on \(day)" }
    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func byline(_ name: String, publishedAt: Int64?, isRevision: Bool, revisedAt: Int64? = nil, now: Date = Date()) -> String {
        let first = publishedAt.map { Date(timeIntervalSince1970: Double($0)) } ?? now
        var said = [name, fullDay(first)].filter { !$0.isEmpty }.joined(separator: ", ")
        if isRevision, publishedAt != nil { if !Calendar.current.isDate(first, inSameDayAs: now) { said += ", revised today" } }
        else if let revisedAt, let publishedAt, revisedAt - publishedAt > 86_400 { said += ", revised \(day(revisedAt, now: now))" }
        return said
    }

    /// "Four sentences are new, one changed, three are gone."
    static func changes(new: Int, changed: Int, gone: Int) -> String {
        var parts: [String] = []
        func say(_ count: Int, _ one: String, _ many: String) {
            guard count > 0 else { return }
            let word = SentenceDiff.inWords(count)
            parts.append(parts.isEmpty ? "\(word) \(count == 1 ? "sentence" : "sentences") \(count == 1 ? one : many)" : "\(word) \(count == 1 ? one : many)")
        }
        say(new, "is new", "are new"); say(changed, "changed", "changed"); say(gone, "is gone", "are gone")
        guard let first = parts.first else { return "Not a word is different." }
        return first.prefix(1).uppercased() + first.dropFirst() + (parts.count > 1 ? ", " + parts.dropFirst().joined(separator: ", ") : "") + "."
    }

    static func relays(_ count: Int, of total: Int) -> String {
        count == total ? total == 1 ? "the relay" : total == 2 ? "both relays" : "all \(SentenceDiff.inWords(total)) relays" : "\(SentenceDiff.inWords(count)) of \(SentenceDiff.inWords(total)) relays"
    }

    struct Arrival: Equatable { var title: String, text: String; var isOut = false; var relay: String?; var isWell = true }

    /// What became of something that was sent.
    static func arrival(_ item: OutboxItem, name: String = "", verb: String = "Published") -> Arrival {
        let total = item.deliveries.count, arrived = item.arrived
        if let problem = item.keyProblem { return .init(title: "Waiting for your key", text: problem, isWell: false) }
        let login = item.deliveries.first { $0.status == .needsLogin }.map(\.relay)
        let open = item.isCancelled ? [] : item.deliveries.filter { $0.status == .waiting || $0.status == .unreachable || ($0.status == .accepted && $0.readBack != .returned && $0.readBack != .absent) }
        let silent = item.deliveries.filter { $0.status == .accepted && $0.readBack == .absent }
        let refused = item.deliveries.filter { $0.status == .rejected || $0.status == .needsLogin }
        var said: [String] = []
        if let first = refused.first {
            said.append(first.status == .needsLogin ? "\(RelayName.short(first.relay)) only takes texts from people it knows." : RelayReason(first.message).sentence(RelayName.short(first.relay)))
            if refused.count > 1 { said.append("So did \(refused.count == 2 ? "another one" : "\(SentenceDiff.inWords(refused.count - 1)) more").") }
        }
        if !silent.isEmpty { said.append("\(names(silent.map(\.relay))) took it, but \(silent.count == 1 ? "doesn’t" : "don’t") give it back.") }
        if arrived > 0 {
            let when = item.deliveries.filter { $0.readBack == .returned }.compactMap(\.lastAttempt).min() ?? item.createdAt
            if arrived == total { return .init(title: "\(verb) at \(time(when))", text: "Read back from \(relays(arrived, of: total)).", isOut: true) }
            if !open.isEmpty { said.append("\(names(open.map(\.relay))) \(open.count == 1 ? "has" : "have") not answered yet, and the app keeps trying.") }
            return .init(title: "\(verb) on \(relays(arrived, of: total))", text: said.joined(separator: " "), isOut: true, relay: login, isWell: refused.isEmpty)
        }
        if item.isCancelled { return .init(title: "Stopped", text: item.accepted > 0 ? "A relay may have it already." : "No relay has it.", isWell: false) }
        if !open.isEmpty {
            let isTrying = open.contains { $0.status == .waiting && $0.attempts < 3 } || open.contains { $0.status == .accepted }
            return .init(title: "On its way", text: isTrying && refused.isEmpty ? "" : (said + ["No relay has answered yet. The app keeps trying."]).joined(separator: " "), relay: login)
        }
        return .init(title: "No relay took it", text: said.joined(separator: " ") + " Your text is unchanged.", relay: login, isWell: false)
    }

    static func names(_ relays: [String]) -> String {
        let names = relays.map(RelayName.short)
        return names.count > 2 ? "\(names[0]), \(names[1]) and \(SentenceDiff.inWords(names.count - 2)) more" : names.joined(separator: " and ")
    }

    static func tooLarge(_ relay: String, most: Int, this: Int) -> String {
        "\(RelayName.short(relay)) takes at most \(most / 1024) KB. This has \(Int((Double(this) / 1024).rounded(.up)))."
    }

    // MARK: Links

    static let pattern = "https://njump.me/{naddr}", patternKey = "linksOpenAt"
    /// The address people can open without Nostr.
    static func link(_ naddr: String, identifier: String, pattern: String?) -> String {
        let chosen = pattern?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let used = chosen.hasPrefix("https://") && (chosen.contains("{naddr}") || chosen.contains("{d}")) ? chosen : Self.pattern
        let name = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(.init(charactersIn: "/"))) ?? identifier
        return used.replacingOccurrences(of: "{naddr}", with: naddr).replacingOccurrences(of: "{d}", with: name)
    }
}
