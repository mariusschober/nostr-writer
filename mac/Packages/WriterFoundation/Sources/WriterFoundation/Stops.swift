import Foundation

/// The few earlier versions of a text worth going back to, out of hundreds.
public struct Stop: Equatable, Sendable, Identifiable {
    /// What is known of a version without opening it.
    public struct Entry: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case plain, big, elsewhere, published }
        public let id: Int64
        /// Seconds since 1970.
        public let at: Double
        public let kind: Kind
        public let size: Int
        public init(id: Int64, at: Double, kind: Kind = .plain, size: Int = 0) { (self.id, self.at, self.kind, self.size) = (id, at, kind, size) }
    }

    /// Nil for the text as it is now.
    public let id: Int64?
    public let title: String
    /// Only where it is certain.
    public let note: String?
    public let at: Double

    /// A sitting ends after half an hour without a key.
    static let sitting = 1_800.0
    public static let most = 10

    /// - Parameter entries: the versions of one text, in the order they were kept.
    public static func choose(_ entries: [Entry], now: Double, calendar: Calendar = .current, locale: Locale = Locale(identifier: "en_GB")) -> [Stop] {
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: now))
        // A clock that was set back must not change the order: what was kept later is later.
        func day(_ entry: Entry) -> Int { calendar.dateComponents([.day], from: calendar.startOfDay(for: Date(timeIntervalSince1970: entry.at)), to: today).day ?? 0 }
        let first = entries.first?.id, published = entries.last { $0.kind == .published }?.id
        var chosen: [Int] = []
        for (place, entry) in entries.enumerated() {
            let next = place + 1 < entries.count ? entries[place + 1] : nil
            let isLastOfDay = next.map { day($0) != day(entry) } ?? true
            let endsSitting = next.map { $0.at - entry.at >= sitting } ?? true
            if entry.id == first || entry.id == published || isLastOfDay || day(entry) <= 1 && endsSitting { chosen.append(place) }
        }
        // The older days thin out first, evenly.
        while chosen.count > most - 1 {
            let old = chosen.indices.filter { place in
                let entry = entries[chosen[place]]
                return entry.id != first && entry.id != published && place < chosen.count - 1 && day(entry) > 1
            }
            let from = old.isEmpty ? chosen.indices.filter { entries[chosen[$0]].id != first && entries[chosen[$0]].id != published && $0 < chosen.count - 1 } : Array(old)
            // The one whose neighbours stand closest leaves the smallest hole.
            guard let least = from.min(by: { hole($0) < hole($1) }) else { break }
            chosen.remove(at: least)
        }
        func hole(_ place: Int) -> Double {
            let later = place + 1 < chosen.count ? entries[chosen[place + 1]].at : now, earlier = place > 0 ? entries[chosen[place - 1]].at : entries[chosen[place]].at
            return abs(later - earlier) / max(1, now - entries[chosen[place]].at)
        }
        let stops = chosen.reversed().map { place -> Stop in
            let entry = entries[place], next = place + 1 < entries.count ? entries[place + 1] : nil
            let note: String? = switch entry.kind {
            case .published where entry.id == published: "what readers have"
            case .big where next.map({ entry.size - $0.size > 200 }) == true: "before you cut a passage"
            case .elsewhere where next != nil: "before another app changed it"
            default: entry.id == first ? "the first sentence" : nil
            }
            return Stop(id: entry.id, title: title(entry, day: day(entry), calendar: calendar, locale: locale), note: note, at: entry.at)
        }
        return [Stop(id: nil, title: "Now", note: "as you left it", at: now)] + stops
    }

    /// Where one begins to look: what readers have, or else the last sitting before this one.
    public static func start(in stops: [Stop], now: Double) -> Int {
        if let place = stops.firstIndex(where: { $0.note == "what readers have" }) { return place }
        return stops.indices.dropFirst().first { now - stops[$0].at >= sitting } ?? min(1, stops.count - 1)
    }

    static func title(_ entry: Entry, day: Int, calendar: Calendar, locale: Locale) -> String {
        let date = Date(timeIntervalSince1970: entry.at), form = DateFormatter()
        form.locale = locale; form.calendar = calendar; form.timeZone = calendar.timeZone
        func written(_ pattern: String) -> String { form.dateFormat = pattern; return form.string(from: date) }
        let years = calendar.component(.year, from: date) != calendar.component(.year, from: Date(timeIntervalSince1970: entry.at + Double(day) * 86_400))
        let named = written(years ? "d MMMM yyyy" : "d MMMM")
        if entry.kind == .published { return "Published, \(day == 0 ? "today" : day == 1 ? "yesterday" : named)" }
        return day <= 0 ? "Today, \(written("H:mm"))" : day == 1 ? "Yesterday, \(written("H:mm"))" : named
    }
}
