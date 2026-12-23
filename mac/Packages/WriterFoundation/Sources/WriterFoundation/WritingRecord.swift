import Foundation

/// How a text came about in the app, computed from its recorded edits.
///
/// This is a description, not a judgment. It says where the characters of the
/// final text entered the document and never that a person composed them: typed
/// text can be copied from elsewhere, and whoever holds the file can alter it.
/// Deleted wording is counted but never included.
public struct WritingRecord: Codable, Equatable, Sendable {
    /// Where characters of the final text came from.
    public enum Source: String, Codable, CaseIterable, Sendable, CodingKeyRepresentable {
        case typed, dictated, pasted, systemAssistance, commands, loaded, unknown, beforeRecording
    }

    public struct Session: Codable, Equatable, Sendable {
        public var start: Date
        public var end: Date
        /// Time spent editing. Pauses longer than two minutes don't count.
        public var activeSeconds: Double
        public var edits: Int
        public var typed: Int
        public var pasted: Int
        public var removed: Int
    }

    public struct MarkedSource: Codable, Equatable, Sendable {
        public var kind: String
        public var description: String
        public var url: String?
        public var characters: Int
        /// The wording changed after it was marked.
        public var needsReview: Bool
    }

    public static let format = "nostr-writer-writing-record/1"
    public static let statement = "This record describes how the text came about in Nostr Writer. It does not prove that a human wrote it: typed text can be copied from elsewhere, and anyone who holds this file could change it."

    public var format = WritingRecord.format
    public var statement = WritingRecord.statement
    public var title: String
    /// SHA-256 of the exact UTF-8 source this record describes.
    public var sourceSHA256: String
    public var sourceBytes: Int
    public var characters: Int
    public var words: Int
    public var createdAt: Date
    /// Characters of the final text by where they came from. Adds up to `characters`.
    public var composition: [Source: Int]
    public var charactersTyped: Int
    public var charactersPasted: Int
    public var charactersRemoved: Int
    public var edits: Int
    public var sessions: [Session]
    /// Times recording was paused, off or failed between the first and last edit.
    public var interruptions: Int
    /// True when every edit since recording began is accounted for, byte by byte.
    public var isContinuous: Bool
    public var markedSources: [MarkedSource]

    public var activeSeconds: Double { sessions.reduce(0) { $0 + $1.activeSeconds } }
    public func share(_ source: Source) -> Double { characters == 0 ? 0 : Double(composition[source] ?? 0) / Double(characters) }

    /// The record belongs to exactly this text and no other version of it.
    public func describes(_ source: SourceSnapshot) -> Bool { sourceSHA256 == source.digestHex && sourceBytes == source.byteCount }
}

extension WritingRecord {
    public static let pause: TimeInterval = 120
    public static let sessionBreak: TimeInterval = 1800

    /// `records` are in the order they were written. Nothing is trusted: the
    /// chain is walked back from the final text, and where it no longer fits,
    /// everything older counts as text from before the recording.
    public init(title: String, source: SourceSnapshot, records: [LocalEditRecord], gaps: [CaptureGap] = [],
                annotations: [SourceAnnotation] = [], createdAt: Date = Date()) {
        let (start, chain) = Self.connected(records, to: source.utf8)
        var replay = Replay(start: start)
        for record in chain { replay.apply(record) }

        self.title = title
        sourceSHA256 = source.digestHex; sourceBytes = source.byteCount
        characters = source.string.count
        words = source.string.split(whereSeparator: \.isWhitespace).count
        self.createdAt = createdAt
        composition = replay.composition(of: source.string)
        charactersTyped = replay.typed; charactersPasted = replay.pasted; charactersRemoved = replay.removed
        edits = chain.count
        sessions = replay.sessions
        let interrupting: Set<CaptureGapReason> = [.recordingOff, .userPaused, .ancestryLost, .storeFailure, .resourceLimit]
        let first = chain.first?.recordedAtEpochSeconds ?? .infinity, last = chain.last?.recordedAtEpochSeconds ?? -.infinity
        interruptions = gaps.count { interrupting.contains($0.reason) && $0.recordedAtEpochSeconds >= first && $0.recordedAtEpochSeconds <= last }
        isContinuous = chain.count == records.count && !records.isEmpty
        markedSources = annotations.compactMap { annotation in
            guard annotation.range.upperBound <= source.byteCount else { return nil }
            let text = String(decoding: source.utf8.subdata(in: annotation.range.lowerBound..<annotation.range.upperBound), as: UTF8.self)
            return MarkedSource(kind: annotation.kind.rawValue, description: annotation.description, url: annotation.url,
                                characters: text.count, needsReview: annotation.isStale)
        }
    }

    /// The longest run of edits that provably ends in `final`, and the text it began with.
    private static func connected(_ records: [LocalEditRecord], to final: Data) -> (start: Data, chain: [LocalEditRecord]) {
        var text = [UInt8](final)
        var first = records.count
        // Hashing every step would be quadratic; the byte comparison already
        // rejects a misfit, and the digest settles the places where it matters.
        var needsDigest = true
        while first > 0 {
            let record = records[first - 1]
            if needsDigest, SourceSnapshot.sha256(Data(text)) != record.postDigest { break }
            let lower = record.range.lowerBound, upper = lower + record.inserted.count
            guard upper <= text.count, text[lower..<upper].elementsEqual(record.inserted) else { break }
            text.replaceSubrange(lower..<upper, with: record.deleted)
            first -= 1
            needsDigest = first > 0 && (records[first - 1].epochID != record.epochID || records[first - 1].revision.next != record.revision)
        }
        return (Data(text), Array(records[first...]))
    }

    /// Follows each byte's source through the edits.
    private struct Replay {
        var text: [UInt8]
        var sources: [Source]
        var typed = 0, pasted = 0, removed = 0
        var sessions: [Session] = []
        /// Recently removed passages, so undo and cut-and-paste give characters back their source.
        private var removedPassages: [(text: [UInt8], sources: [Source])] = []

        init(start: Data) {
            text = [UInt8](start)
            sources = Array(repeating: .beforeRecording, count: start.count)
        }

        mutating func apply(_ record: LocalEditRecord) {
            // Some edits arrive as a replacement of a larger passage. Only what
            // really changed gets a new source.
            let old = [UInt8](record.deleted), new = [UInt8](record.inserted)
            var prefix = 0
            while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
            var suffix = 0
            while suffix < min(old.count, new.count) - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
            let range = (record.range.lowerBound + prefix)..<(record.range.lowerBound + old.count - suffix)
            let inserted = Array(new[prefix..<(new.count - suffix)])
            guard range.upperBound <= text.count else { return }

            let source = resolve(record, inserted)
            if !range.isEmpty {
                removedPassages.append((Array(text[range]), Array(sources[range])))
                if removedPassages.count > 400 { removedPassages.removeFirst(100) }
            }
            text.replaceSubrange(range, with: inserted)
            sources.replaceSubrange(range, with: source)
            count(record, inserted: Self.characters(inserted[...]), removed: Self.characters(old[prefix..<(old.count - suffix)]))
        }

        private func resolve(_ record: LocalEditRecord, _ inserted: [UInt8]) -> [Source] {
            func all(_ source: Source) -> [Source] { Array(repeating: source, count: inserted.count) }
            guard !inserted.isEmpty else { return [] }
            switch record.originCategory {
            case .directNativeInput, .nativeIMEUpdate, .nativeIMECommit: return all(.typed)
            case .assistance: return all(record.assistanceKind == .dictation ? .dictated : .systemAssistance)
            case .pasteExternal, .drop: return all(.pasted)
            case .formatting, .findReplace: return all(.commands)
            case .externalReload, .recover: return all(.loaded)
            case .undo, .redo, .cut, .internalMove, .internalCopy: return earlier(inserted) ?? all(.unknown)
            case .unknown: return all(.unknown)
            }
        }

        /// The source these exact characters had when they were last seen.
        private func earlier(_ passage: [UInt8]) -> [Source]? {
            for removed in removedPassages.reversed() {
                if let at = Self.find(passage, in: removed.text) { return Array(removed.sources[at..<(at + passage.count)]) }
            }
            return Self.find(passage, in: text).map { Array(sources[$0..<($0 + passage.count)]) }
        }

        private static func find(_ needle: [UInt8], in text: [UInt8]) -> Int? {
            guard needle.count <= text.count else { return nil }
            if needle.count == text.count { return needle == text ? 0 : nil }
            return Data(text).range(of: Data(needle))?.lowerBound
        }

        /// Counts UTF-8 lead bytes, which is one per Unicode scalar.
        private static func characters(_ bytes: ArraySlice<UInt8>) -> Int { bytes.count { $0 & 0xC0 != 0x80 } }

        private mutating func count(_ record: LocalEditRecord, inserted: Int, removed count: Int) {
            let time = Date(timeIntervalSince1970: record.recordedAtEpochSeconds)
            if let last = sessions.last, time.timeIntervalSince(last.end) < WritingRecord.sessionBreak {
                let step = max(0, time.timeIntervalSince(last.end))
                if step <= WritingRecord.pause { sessions[sessions.count - 1].activeSeconds += step }
                sessions[sessions.count - 1].end = max(last.end, time)
            } else { sessions.append(Session(start: time, end: time, activeSeconds: 0, edits: 0, typed: 0, pasted: 0, removed: 0)) }
            let index = sessions.count - 1
            sessions[index].edits += 1
            switch record.originCategory {
            case .directNativeInput, .nativeIMECommit: typed += inserted; sessions[index].typed += inserted
            case .pasteExternal, .drop: pasted += inserted; sessions[index].pasted += inserted
            default: break
            }
            removed += count; sessions[index].removed += count
        }

        /// One entry per character as a reader counts them, by the source of its first byte.
        func composition(of string: String) -> [Source: Int] {
            var result: [Source: Int] = [:]
            var offset = 0
            for character in string {
                if offset < sources.count { result[sources[offset], default: 0] += 1 }
                offset += character.utf8.count
            }
            return result
        }
    }
}

// MARK: - Reading and writing the file

extension WritingRecord {
    private static let opening = #"<script type="application/json" id="writing-record">"#

    private static let signatureOpening = #"<script type="application/json" id="author-signature">"#

    /// An author's signature over the exact data in the file.
    public struct Signature: Sendable {
        /// The signed Nostr event, which any Nostr tool can check.
        public var event: String
        public var signer: String
        public init(event: String, signer: String) { self.event = event; self.signer = signer }
    }

    /// The data exactly as the file carries it, and as a signature covers it.
    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return Data(String(decoding: try encoder.encode(self), as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c").utf8)
    }

    /// The data and the signed event of a file, as they stand in it.
    public static func parts(of html: Data) throws -> (data: Data, signature: String?) {
        let text = String(decoding: html, as: UTF8.self)
        func block(_ opening: String) -> String? {
            guard let start = text.range(of: opening), let end = text.range(of: "\n</script>", range: start.upperBound..<text.endIndex),
                  text.range(of: opening, range: start.upperBound..<text.endIndex) == nil else { return nil }
            return String(text[start.upperBound..<end.lowerBound].dropFirst())
        }
        guard html.count <= 16 << 20, let data = block(opening) else { throw ContractError.unsupported("This file is not a writing record.") }
        return (Data(data.utf8), block(signatureOpening))
    }

    /// One self-contained page that opens in any browser and carries the exact data.
    public func html(signature: Signature? = nil, locale: Locale = .current, timeZone: TimeZone = .current) throws -> Data {
        let json = String(decoding: try data(), as: UTF8.self)
        let signed = signature.map { """
        <p>The author signed this record with the Nostr key<br><code>\(Self.escape($0.signer))</code><br>The signature says who stands behind the record. It doesn't say that a human wrote the text. This page can't check it by itself: Nostr Writer can, and so can any Nostr tool with the event stored in this file.</p>
        """ } ?? ""
        let signatureBlock = signature.map { "\n\(Self.signatureOpening)\n\($0.event.replacingOccurrences(of: "<", with: "\\u003c"))\n</script>" } ?? ""
        let day = Date.FormatStyle(date: .long, time: .omitted, locale: locale, timeZone: timeZone)
        let time = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)
        let parts = Source.allCases.filter { (composition[$0] ?? 0) > 0 }
        let bar = parts.map { "<i class=\"\($0.rawValue)\" style=\"width:\(Self.decimal(share($0) * 100))%\"></i>" }.joined()
        let legend = parts.map { "<li><i class=\"\($0.rawValue)\"></i><b>\(Self.percent(share($0)))</b> \(Self.escape($0.label))</li>" }.joined()
        let rows = sessions.map {
            "<tr><td>\(Self.escape($0.start.formatted(time)))</td><td>\(Self.duration($0.activeSeconds))</td><td>\($0.typed.formatted(.number.locale(locale)))</td><td>\($0.pasted.formatted(.number.locale(locale)))</td><td>\($0.removed.formatted(.number.locale(locale)))</td></tr>"
        }.joined(separator: "\n")
        let marked = markedSources.isEmpty ? "" : "<h2>Sources the author marked</h2><ul class=\"marked\">" + markedSources.map { source in
            "<li>\(Self.escape(source.description)) <span>\(Self.escape(source.kind)), \(source.characters) characters\(source.url.map { ", " + Self.escape($0) } ?? "")\(source.needsReview ? ", wording changed since" : "")</span></li>"
        }.joined() + "</ul>"
        let limits = notes.map { "<p>\(Self.escape($0))</p>" }.joined()
        return Data("""
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>Writing record: \(Self.escape(title))</title>
        <style>
        :root{color-scheme:light dark;--ink:#1d1c1a;--soft:#6d6a64;--line:#dedad2;--page:#fbfaf7}
        @media(prefers-color-scheme:dark){:root{--ink:#ece9e2;--soft:#a19d94;--line:#3a3833;--page:#1b1a18}}
        body{font:17px/1.6 Georgia,serif;color:var(--ink);background:var(--page);max-width:680px;margin:72px auto;padding:0 24px}
        h1{font-size:34px;line-height:1.2;margin:0 0 4px}h2{font-size:20px;margin:44px 0 10px}
        .lead,.marked span,small,.limits{color:var(--soft)}
        .bar{display:flex;height:16px;border-radius:8px;overflow:hidden;margin:36px 0 14px}.bar i{display:block}
        ul{list-style:none;padding:0;margin:0}.legend li{display:inline-block;margin-right:22px}
        .legend i{display:inline-block;width:10px;height:10px;border-radius:5px;margin-right:7px}
        .typed{background:#2f6f62}.dictated{background:#6aa893}.pasted{background:#c4622d}.systemAssistance{background:#d9a441}
        .commands{background:#8c8577}.loaded{background:#7a6bb0}.unknown{background:#b5b0a5}.beforeRecording{background:#d3cec2}
        table{border-collapse:collapse;width:100%;font-size:15px;font-variant-numeric:tabular-nums}
        th,td{text-align:right;padding:7px 0;border-bottom:1px solid var(--line)}th:first-child,td:first-child{text-align:left}th{font-weight:normal;color:var(--soft)}
        code{font:12px/1.5 ui-monospace,monospace;word-break:break-all}.limits{margin-top:44px;border-top:1px solid var(--line);padding-top:18px;font-size:15px}
        </style></head><body>
        <h1>\(Self.escape(title.isEmpty ? "Untitled" : title))</h1>
        <p class="lead">Writing record, \(Self.escape(createdAt.formatted(day)))</p>
        <p>\(Self.escape(summary))</p>
        <div class="bar">\(bar)</div><ul class="legend">\(legend)</ul>
        <h2>Sessions</h2>
        <table><tr><th>Started</th><th>Active</th><th>Typed</th><th>Pasted</th><th>Removed</th></tr>
        \(rows)</table>
        \(marked)
        <div class="limits"><p>\(Self.escape(statement))</p>\(limits)
        <p>It belongs to one exact version of the text, with this SHA-256:<br><code>\(sourceSHA256)</code></p>\(signed)</div>
        \(Self.opening)
        \(json)
        </script>\(signatureBlock)</body></html>
        """.utf8)
    }

    public init(html: Data) throws {
        let data = try Self.parts(of: html).data
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(WritingRecord.self, from: data)
        guard record.format == Self.format else { throw ContractError.unsupported("This writing record comes from a newer version of the app.") }
        self = record
    }

    /// The record in two or three sentences.
    public var summary: String {
        guard edits > 0 else { return "Nothing was recorded for this version of the text." }
        let days = Set(sessions.map { Calendar.current.startOfDay(for: $0.start) }).count
        var text = "\(words.formatted()) \(words == 1 ? "word" : "words"), written in \(sessions.count) \(sessions.count == 1 ? "session" : "sessions")"
        if days > 1 { text += " over \(days) days" }
        text += " with \(Self.duration(activeSeconds)) of active writing. "
        text += "\(Self.percent(share(.typed))) of the characters were typed in the app"
        let pastedShare = share(.pasted)
        text += pastedShare > 0 ? " and \(Self.percent(pastedShare)) were pasted." : "; none were pasted."
        if charactersRemoved > 0 { text += " Along the way, \(charactersRemoved.formatted()) characters were removed again." }
        return text
    }

    /// What a careful reader should know about the limits of this particular record.
    public var notes: [String] {
        var notes: [String] = []
        if (composition[.beforeRecording] ?? 0) > 0 { notes.append("Part of the text was already there when recording began. Its origin isn't known.") }
        if (composition[.unknown] ?? 0) > 0 { notes.append("Some changes reached the document in a way the app couldn't identify.") }
        if !isContinuous, edits > 0 { notes.append("Older recorded edits don't connect to this version without a gap, so they are left out.") }
        if interruptions > 0 { notes.append("Recording was interrupted \(interruptions == 1 ? "once" : "\(interruptions) times").") }
        return notes
    }

    static func percent(_ share: Double) -> String {
        // Never round a small remainder away: 99.8% typed is not "100%".
        if share > 0, share < 0.01 { return "less than 1%" }
        if share < 1, share > 0.99 { return "more than 99%" }
        return "\(Int((share * 100).rounded()))%"
    }
    private static func decimal(_ value: Double) -> String { String((value * 1000).rounded() / 1000) }
    static func duration(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under a minute" }
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension WritingRecord.Source {
    public var label: String {
        switch self {
        case .typed: "typed"
        case .dictated: "dictated"
        case .pasted: "pasted or dropped in"
        case .systemAssistance: "from spelling and other system help"
        case .commands: "from formatting and replace commands"
        case .loaded: "loaded from a changed file"
        case .unknown: "of unknown origin"
        case .beforeRecording: "there before recording"
        }
    }
}
