import Foundation

/// What a text is called as long as its author hasn't named it.
public enum FileName {
    public static let longest = 60

    /// The first line, without Markdown. A first line that is still being
    /// written is no name yet; then it is the day.
    public static func suggested(for text: String, on day: Date, isStillWriting: Bool = false, calendar: Calendar = .current) -> String {
        guard let line = firstLine(of: text) else { return dayName(day, calendar: calendar) }
        if isStillWriting, !text.contains(where: \.isNewline), line.split(whereSeparator: \.isWhitespace).count < 3 { return dayName(day, calendar: calendar) }
        let name = clean(line)
        return name.isEmpty ? dayName(day, calendar: calendar) : name
    }

    public static func dayName(_ day: Date, calendar: Calendar = .current) -> String {
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.day, .month], from: day)
        return "Text of \(parts.day ?? 1) \(months[(parts.month ?? 1) - 1])"
    }

    /// The name itself, or with " 2", " 3" behind it if it is taken.
    public static func free(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !isTaken($0) }!
    }

    /// A name that every disk accepts.
    public static func clean(_ text: String) -> String {
        let letters = text.map { "/:\\".contains($0) || $0.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) ? " " : $0 }
        var words = String(letters).split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, first.hasPrefix(".") {
            let rest = String(first.drop { $0 == "." })
            words[0] = rest
            if rest.isEmpty { words.removeFirst() }
        }
        var name = ""
        for word in words {
            let longer = name.isEmpty ? word : name + " " + word
            if longer.count > longest || longer.utf8.count > 200 { break }
            name = longer
        }
        if name.isEmpty, let word = words.first {
            for letter in word where name.count < longest && name.utf8.count + letter.utf8.count <= 200 { name.append(letter) }
        }
        while let last = name.last, " .,;".contains(last) { name.removeLast() }
        return name
    }

    /// The first line with words, as a reader sees it. Of a whole paragraph it is
    /// the first sentence.
    public static func firstLine(of text: String) -> String? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}")))
            if line.hasPrefix("```") || line.hasPrefix("~~~") { continue }
            let words = withoutMarks(line)
            guard words.contains(where: { $0.isLetter || $0.isNumber || !$0.isASCII }) else { continue }
            if line.hasPrefix("#") || words.count <= longest { return words }
            let first = TextMerge.sentences(words).first.map { String(decoding: $0.words, as: UTF8.self) } ?? words
            return first.split(whereSeparator: \.isWhitespace).count >= 3 ? first : words
        }
        return nil
    }

    private static func withoutMarks(_ line: String) -> String {
        var line = Substring(line)
        // Quotations, lists, tasks and headings, also one inside the other.
        while true {
            let before = line
            if let match = line.prefixMatch(of: /\s*(>|#{1,6}(?=\s|$)|[-*+](?=\s)|\d{1,9}[.)](?=\s)|\[[ xX]\](?=\s))\s*/) { line = line[match.range.upperBound...] }
            if line == before { break }
        }
        var text = String(line)
        text.replace(/!?\[([^\]]*)\]\([^)]*\)/) { $0.output.1 }
        text.replace(/<[^>]+>/, with: "")
        text.replace(/(\*\*|__|~~|`)/, with: "")
        text.replace(/(^|[\s"“‘(])[*_](?=\S)/) { $0.output.1 }
        text.replace(/(\S)[*_](?=[\s"”’).,;:!?…]|$)/) { $0.output.1 }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
