import AppKit
import SwiftUI
import WriterFoundation

/// Reading over a text, in the window: the lenses, the past of a sentence, what
/// lies beside the text, one's own words and listening.
extension WriterWindowController {
    // MARK: Lenses

    func beginRevise(_ lens: Lens? = nil) {
        guard revise == nil else { if let lens { revise?.show(lens) }; return }
        let new = ReviseController(page: page, frame: frame, reader: reader)
        new.onFooter = { [weak self] in self?.say($0) }
        new.onOwnWords = { [weak self] in self?.beginOwnWords($0) }
        new.onRecord = { [weak self] in self?.showRecord() }
        revise = new
        frame.showsLenses = true
        new.begin(lens)
    }

    func endRevise() {
        guard let revise else { return }
        self.revise = nil
        frame.showsLenses = false
        revise.end()
    }

    @objc func showChanges(_ sender: Any?) {
        guard writerDocument.place == .revise else { writerDocument.lens = .changes; go(to: .revise); return }
        revise?.show(.changes)
    }

    private func showRecord() {
        if writerDocument.recordingState == .off { (NSApp.delegate as? AppDelegate)?.showRecordSettings() } else { writerDocument.exportWritingRecord(nil) }
    }

    // MARK: The past of a sentence

    @objc func showEarlierWording(_ sender: Any?) {
        if let pastCard { pastCard.step(1); return }
        guard preview == nil, revise?.compare == nil, let card = SentencePastCard(page: page) else { return }
        reader.stop()
        pastCard = card
        card.onClose = { [weak self] in self?.closePast() }
        frame.rest(true)
        frame.set(.sheet, card)
        window?.makeFirstResponder(card)
    }
    @objc func showLaterWording(_ sender: Any?) { pastCard?.step(-1) }

    func closePast() {
        guard pastCard != nil else { return }
        pastCard = nil
        frame.set(.sheet, nil); frame.rest(false)
        window?.makeFirstResponder(page.editor)
    }

    // MARK: Set aside

    @objc func toggleAside(_ sender: Any?) {
        guard preview == nil else { return }
        if asideList != nil { closeAside(); return }
        showAside(stays: true)
    }

    func showAside(stays: Bool) {
        asideStays = stays
        if asideList == nil {
            let list = AsideList(page: page)
            list.onClose = { [weak self] in self?.closeAside() }
            asideList = list
        }
        showMargin()
        asideList?.write()
        if stays, let asideList { window?.makeFirstResponder(asideList) }
    }

    func closeAside() {
        guard let list = asideList else { return }
        let hadKeys = window?.firstResponder === list
        asideList = nil
        showMargin()
        if hadKeys { window?.makeFirstResponder(page.editor) }
    }

    // MARK: In one's own words

    @objc func sayInOwnWords(_ sender: Any?) {
        let selection = page.editor.selectedRange()
        if ownWords != nil { finishOwnWords(); return }
        guard selection.length > 0 else { writerDocument.notice = PageNotice(text: "Select the passage that you want to say in your own words."); return }
        beginOwnWords(at: selection.location..<NSMaxRange(selection))
    }

    private func beginOwnWords(_ mark: SourceMark) {
        guard let range = writerDocument.sourceMarks.first(where: { $0.0.id == mark.id })?.1 else { return }
        beginOwnWords(at: range)
    }

    private func beginOwnWords(at range: Range<Int>) {
        // A blank at the end of it belongs between the two.
        let passage = LensWork.trimmed(range.lowerBound..<range.upperBound, page.text.read(0..<page.text.length))
        guard !passage.isEmpty else { return }
        if writerDocument.place != .write { go(to: .write) }
        ownWords = OwnWords(page: page, passage: passage)
        page.editor.onKey = { [weak self] event in
            guard event.keyCode == 36, event.modifierFlags.contains(.option) else { return false }
            self?.finishOwnWords(); return true
        }
        showMargin()
    }

    func finishOwnWords() { let one = ownWords; leaveOwnWords(); one?.finish() }

    func leaveOwnWords() {
        guard let ownWords else { return }
        self.ownWords = nil
        ownWords.leave()
        page.editor.onKey = nil
        showMargin()
        window?.makeFirstResponder(page.editor)
    }

    var ownWordsNote: MarginNote? {
        guard ownWords != nil else { return nil }
        return .init(id: "own words", title: "In your own words", text: "It goes when you are done.", buttons: [
            .init(title: "Done", isStrong: true) { [weak self] in self?.finishOwnWords() }, .init(title: "Leave it", isStrong: false) { [weak self] in self?.leaveOwnWords() }])
    }

    // MARK: Listening

    @objc func listen(_ sender: Any?) {
        guard preview == nil, revise?.compare == nil else { return }
        if reader.isReading { reader.cancel(); return }
        reader.onEnd = { [weak self] in self?.revise?.draw() }
        if !ApplicationEnvironment.defaults.bool(forKey: "saidBetterVoices") {
            reader.onPlainVoice = { [weak self] in
                ApplicationEnvironment.defaults.set(true, forKey: "saidBetterVoices")
                self?.writerDocument.notice = PageNotice(text: "Better voices are in System Settings, under Accessibility, Spoken Content.")
            }
        }
        reader.begin(on: page)
    }

    // MARK: Where a passage came from

    @objc func markSource(_ sender: Any?) {
        let selection = page.editor.selectedRange()
        guard selection.length > 0, let start = page.text.byte(at: selection.location), let end = page.text.byte(at: NSMaxRange(selection)) else {
            writerDocument.notice = PageNotice(text: "Select the passage first."); return
        }
        let popover = NSPopover(), document = writerDocument
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: SourceQuestion { [weak self, weak popover] kind, from, link in
            popover?.close()
            document.say(here: start..<end, as: kind, from: from, link: link)
            self?.revise?.textChanged()
        })
        guard let line = page.editor.lines(of: selection.location..<NSMaxRange(selection)).last?.rect else { return }
        popover.show(relativeTo: line, of: page.editor, preferredEdge: .maxY)
    }
}

/// Four kinds, and two answers that may stay empty.
private struct SourceQuestion: View {
    let onDone: (SourceMark.Kind, String, String) -> Void
    @State private var kind = SourceMark.Kind.quotation
    @State private var from = ""
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $kind) {
                Text("Quotation").tag(SourceMark.Kind.quotation)
                Text("From a source").tag(SourceMark.Kind.source)
                Text("With help").tag(SourceMark.Kind.help)
                Text("Brought in").tag(SourceMark.Kind.broughtIn)
            }.pickerStyle(.radioGroup).labelsHidden()
            TextField("From", text: $from)
            TextField("Link", text: $link)
            HStack { Spacer(); Button("Mark") { onDone(kind, from, link) }.keyboardShortcut(.defaultAction) }
        }
        .textFieldStyle(.roundedBorder).frame(width: 240).padding(18)
    }
}
