import AppKit
import WriterFoundation
import WriterStorage

/// What reading over a text leaves beside it, in the side file.
extension WriterDocument {
    var lens: Lens {
        get { note.lens.flatMap(Lens.init) ?? .rhythm }
        set { guard newValue != lens else { return }; note.lens = newValue == .rhythm ? nil : newValue.rawValue; keepBeside() }
    }

    private func keepBeside() { if hasFile { keepNote(); desk.secondCopy.changed(documentID.rawValue) } }

    // MARK: Let be

    var meant: Set<Meant> { Set(note.meant ?? []) }
    func mean(_ one: Meant) {
        guard !meant.contains(one) else { return }
        // A thousand sentences that were let be are enough to remember.
        note.meant = ((note.meant ?? []) + [one]).suffix(1_000)
        keepBeside()
    }

    // MARK: Where the words came from

    /// Looks at what is known when the text is opened.
    func beginSources(_ opened: Data) {
        let now = Date().timeIntervalSince1970
        guard let known = note.sources else {
            note.sources = note.isMadeByApp == true || opened.isEmpty || !hasFile ? SourceMarks() : .foundHere(bytes: opened.count, at: now)
            return
        }
        guard let digest = known.digest, digest != SourceSnapshot.sha256(opened) else { return }
        // Somebody changed the file meanwhile. The newest version tells what.
        let number = documentID.rawValue
        Task { [weak self, desk] in
            let last = await desk.versions.lastText(of: number)
            let new = await Task.detached {
                var marks = known
                marks.comesBack(from: last.flatMap { SourceSnapshot.sha256($0) == digest ? $0 : nil }, to: opened, now: now)
                return marks
            }.value
            guard let self, !isClosed, documentID.rawValue == number, let current = sessionSnapshot?.utf8 else { return }
            var marks = new
            if current != opened { marks.edit(at: 0, gone: opened, come: current, origin: .recover, now: now) }
            note.sources = marks
            pageController?.onSources?()
        }
    }

    /// Every edit passes here, once.
    func noteSources(_ receipt: MutationReceipt) {
        guard note.sources != nil else { return }
        var origin = receipt.command.origin
        if isPuttingBack, case .externalReload = origin { origin = .recover }
        let now = Date().timeIntervalSince1970, gone = receipt.deleted, come = receipt.inserted, place = receipt.command.range.lowerBound
        var from: String?
        switch origin {
        case .pasteExternal: from = ClipboardOrigin.shared.name
        case .internalCopy, .internalMove: if let one = OwnClipboard.carried { note.sources?.remember(one) }
        default: break
        }
        // Only what goes in one go can be longer than a sentence.
        if gone.count > 12 || come.count > 12 { origin = passAside(gone, come, at: place, origin) }
        note.sources?.edit(at: place, gone: gone, come: come, origin: origin, now: now, from: from)
    }

    /// Marks and where they stand on the page.
    var sourceMarks: [(SourceMark, Range<Int>)] {
        guard let page = pageController?.text, let marks = note.sources?.marks else { return [] }
        return marks.compactMap { mark in
            guard let start = page.position(atByte: mark.range.lowerBound), let end = page.position(atByte: mark.range.upperBound) else { return nil }
            return (mark, start..<end)
        }
    }
    var quotations: [Range<Int>] { sourceMarks.filter { $0.0.kind == .quotation }.map(\.1) }
    var sourceTally: String { (note.sources ?? SourceMarks()).count(in: Array((sessionSnapshot?.string ?? "").utf16)).said }

    func carry(_ range: NSRange) -> SourceMarks.Carried? {
        guard let page = pageController?.text, range.length > 0, let start = page.byte(at: range.location), let sources = note.sources else { return nil }
        return sources.carry(NativeText.utf8(of: page.read(range.location..<NSMaxRange(range))), at: start)
    }

    /// What the author says about a passage.
    func say(_ mark: SourceMark, as kind: SourceMark.Kind, from: String?, link: String?) {
        guard let here = note.sources?.marks.first(where: { $0.id == mark.id }) else { return say(here: mark.range, as: kind, from: from, link: link, when: mark.when) }
        say(here: here.range, as: kind, from: from, link: link, when: here.when)
    }

    func say(here range: Range<Int>, as kind: SourceMark.Kind, from: String?, link: String?, when: Double? = Date().timeIntervalSince1970) {
        func filled(_ text: String?) -> String? { let text = text?.trimmingCharacters(in: .whitespacesAndNewlines); return text?.isEmpty == false ? text : nil }
        if note.sources == nil { note.sources = SourceMarks() }
        note.sources?.say(SourceMark(range: range, kind: kind, when: when, from: filled(from), link: filled(link)))
        // The writing record names such passages as well.
        let told: AnnotationKind? = switch kind { case .quotation: .quotation; case .source: .citation; case .help: .assisted; case .broughtIn: .imported; default: nil }
        if let told, let bytes = try? ByteRange(lowerBound: range.lowerBound, upperBound: range.upperBound) { addAnnotation(kind: told, range: bytes, description: filled(from) ?? "", url: filled(link)) }
        keepBeside()
    }

    /// Passages that were marked before there was this list.
    func takeInAnnotations() {
        for one in annotations where !one.isStale {
            let kind: SourceMark.Kind = switch one.kind { case .quotation: .quotation; case .citation: .source; case .assisted: .help; case .imported: .broughtIn }
            let range = one.range.lowerBound..<one.range.upperBound
            guard range.upperBound <= sessionSnapshot?.byteCount ?? 0, note.sources?.marks.contains(where: { $0.kind == kind && $0.range.overlaps(range) }) != true else { continue }
            if note.sources == nil { note.sources = SourceMarks() }
            note.sources?.say(SourceMark(range: range, kind: kind, when: nil, from: one.description.isEmpty ? nil : one.description, link: one.url))
        }
    }

    // MARK: Set aside

    var aside: SetAside { note.aside ?? SetAside() }

    func changeAside(_ body: (inout SetAside) -> Void) {
        var new = aside
        body(&new)
        guard new != aside else { return }
        note.aside = new.passages.isEmpty ? nil : new
        keepBeside()
        pageController?.onAside?()
    }

    /// What is taken out in one go lies beside the text; what comes back leaves the list.
    private func passAside(_ gone: Data, _ come: Data, at place: Int, _ origin: EditOrigin) -> EditOrigin {
        switch origin {
        case .externalReload, .recover, .formatting,
             .internalMove where !gone.isEmpty && !come.isEmpty: return origin
        default: break
        }
        if gone.isEmpty, !come.isEmpty, note.aside != nil {
            let words = String(decoding: come, as: UTF8.self)
            guard let one = aside.passages.first(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == words.trimmingCharacters(in: .whitespacesAndNewlines) }) else { return origin }
            changeAside { $0.take(one.id) }
            if let marks = one.source { note.sources?.remember(SourceMarks(marks).carry(Data(one.text.utf8), at: 0)) }
            return .internalMove(UUID())
        }
        guard !gone.isEmpty, !isParking else { return origin }
        switch origin { case .directNativeInput, .cut: break; default: return origin }
        let words = String(decoding: gone, as: UTF8.self)
        guard SetAside.isWorthKeeping(words) else { return origin }
        let after = sentence(before: place), source = note.sources?.carry(gone, at: place).marks
        changeAside { $0.cut(words, at: Date().timeIntervalSince1970, after: after, source: source?.isEmpty == false ? source : nil) }
        return origin
    }

    /// The sentence before a byte, looked for in the lines just above it.
    func sentence(before place: Int) -> String? {
        guard let text = sessionSnapshot?.utf8, place > 0, place <= text.count else { return nil }
        var start = max(0, place - 4_000)
        while start > 0, text[text.startIndex + start] & 0xC0 == 0x80 { start -= 1 }
        let letters = Array(String(decoding: text[(text.startIndex + start)..<(text.startIndex + place)], as: UTF8.self).utf16)
        return SetAside.sentence(before: letters.count, in: letters)
    }
}

/// Which app the words on the clipboard come from. The words themselves are never
/// read for this: it only counts that the clipboard changed while an app was in front.
@MainActor
final class ClipboardOrigin {
    static let shared = ClipboardOrigin()
    private var seen = 0, count = -1, app: String?

    func begin() {
        seen = NSPasteboard.general.changeCount
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(left(_:)), name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
    }

    @objc private func left(_ notification: Notification) {
        let now = NSPasteboard.general.changeCount
        defer { seen = now }
        guard now != seen, let left = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, left != .current else { return }
        (count, app) = (now, left.localizedName)
    }

    /// Nil if it isn't certain.
    var name: String? { NSPasteboard.general.changeCount == count ? app : nil }
}
