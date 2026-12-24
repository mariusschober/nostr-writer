import AppKit
import WriterFoundation

/// The article as its reader will have it. Only the title and the sentence
/// below it can be written on; the text itself is changed where one writes.
@MainActor
final class ReaderPage: NSView, NSTextViewDelegate {
    struct Tint: Equatable { enum Kind: Equatable { case new, marked }; let range: NSRange, kind: Kind }
    static let widest: CGFloat = 640

    let scroll = NSScrollView()
    private let sheet = Sheet()
    let title = Line(), summary = Line()
    private let byline = NSTextField(labelWithString: ""), offer = NSTextField(labelWithString: "Add a sentence below the title")
    let body = ReaderBody.make()
    private let fade = Fade()
    private var isNear = false, isLaying = false

    var onTitle: ((String) -> Void)?, onSummary: ((String) -> Void)?, onMove: (() -> Void)?
    /// What can be done with an article that is out.
    var bylineMenu: NSMenu? { didSet { byline.menu = bylineMenu; byline.toolTip = bylineMenu == nil ? nil : "Click for more" } }
    /// The column inside this view.
    var column: ClosedRange<CGFloat> = 280...920 { didSet { if column != oldValue { needsLayout = true } } }
    /// The first line stands here.
    static let top: CGFloat = 28

    init() {
        super.init(frame: .zero)
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true
        scroll.documentView = sheet
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        for (line, name, id) in [(title, "Title", "publish-title"), (summary, "Sentence below the title", "publish-summary")] {
            line.delegate = self; line.setAccessibilityLabel(name); line.setAccessibilityIdentifier(id)
        }
        byline.font = .systemFont(ofSize: 14); byline.textColor = WriterColor.quiet; byline.lineBreakMode = .byTruncatingTail
        byline.setAccessibilityIdentifier("publish-byline")
        offer.font = WriterFace.reader(24, isItalic: true); offer.textColor = WriterColor.rest; offer.alphaValue = 0; offer.isHidden = true
        body.setAccessibilityLabel("The article"); body.setAccessibilityIdentifier("publish-article")
        for one in [title, summary, byline, offer, body] as [NSView] { sheet.addSubview(one) }
        byline.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(bylineClicked)))
        offer.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(writeSummary)))
        addSubview(scroll); addSubview(fade)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    // MARK: What stands on it

    func show(title new: String, summary words: String, byline said: String) {
        // Nothing is taken from under the author's hands.
        if !title.isWriting { title.set(new.isEmpty ? "" : new, Self.titleLook(isWide)) }
        if !summary.isWriting { summary.set(words, Self.summaryLook) }
        byline.stringValue = said
        needsLayout = true
    }

    func show(article: NSAttributedString) {
        guard body.textStorage?.isEqual(to: article) != true else { return }
        let place = scroll.contentView.bounds.origin
        body.textStorage?.setAttributedString(article)
        lay()
        put(place.y)
    }

    var tints: [Tint] = [] { didSet { if tints != oldValue { body.tints = tints; body.needsDisplay = true } } }
    var isTitleOpen = true { didSet { title.isEditable = isTitleOpen } }

    private var width: CGFloat { column.upperBound - column.lowerBound }
    private var isWide: Bool { width >= 560 }

    private static func titleLook(_ isWide: Bool) -> [NSAttributedString.Key: Any] {
        let size: CGFloat = isWide ? 56 : 44, line: CGFloat = isWide ? 60 : 48, style = NSMutableParagraphStyle()
        style.minimumLineHeight = line; style.maximumLineHeight = line
        var look = ReaderText.attributes(WriterFace.reader(size, weight: 480), line: line, style: style)
        look[.kern] = -0.018 * size; look[.baselineOffset] = 0
        return look
    }
    private static var summaryLook: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 33; style.maximumLineHeight = 33
        return ReaderText.attributes(WriterFace.reader(24, isItalic: true), line: 33, colour: WriterColor.quiet, style: style)
    }

    // MARK: Where it stands

    override func layout() { super.layout(); lay() }

    private func lay() {
        guard !isLaying else { return }
        isLaying = true
        defer { isLaying = false }
        scroll.frame = bounds
        fade.frame = NSRect(x: 0, y: bounds.height - 70, width: bounds.width, height: 70)
        let x = column.lowerBound
        if !title.isWriting, title.isWide != isWide { title.isWide = isWide; title.set(title.string, Self.titleLook(isWide)) }
        var y = Self.top
        title.frame = NSRect(x: x, y: y, width: width, height: title.height(in: width, least: isWide ? 60 : 48))
        y = title.frame.maxY
        summary.isHidden = summary.string.isEmpty && !summary.isWriting
        if !summary.isHidden {
            summary.frame = NSRect(x: x, y: y + 12, width: width, height: summary.height(in: width, least: 33))
            y = summary.frame.maxY
        }
        byline.frame = NSRect(x: x - 2, y: y + 18, width: width + 4, height: 20)
        offer.frame = NSRect(x: x - 2, y: y + 9, width: width + 4, height: 36)
        y += 18 + 20 + 34
        let tall = body.height(in: width)
        body.frame = NSRect(x: x, y: y, width: width, height: tall)
        sheet.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, y + tall + 120))
        onMove?()
    }

    func put(_ y: CGFloat) {
        let most = max(0, sheet.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), most)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The middle of the line a letter stands on, in this view.
    func middle(of place: Int) -> CGFloat? { body.rects(of: NSRange(location: place, length: 1)).first.map { convert(NSPoint(x: 0, y: $0.midY), from: body).y } }

    /// Shows a stretch of the article, a third down the page.
    func go(to range: NSRange) {
        layoutSubtreeIfNeeded()
        guard let rect = body.rects(of: range).first else { return }
        put(sheet.convert(rect, from: body).minY - bounds.height * 0.3)
    }

    @objc private func moved() { onMove?() }

    // MARK: The mouse

    override func mouseMoved(with event: NSEvent) { near(sheet.convert(event.locationInWindow, from: nil).y < byline.frame.maxY + 16) }
    override func mouseExited(with event: NSEvent) { near(false) }

    /// The place for a sentence shows itself, without moving a line.
    private func near(_ isNear: Bool) {
        let shows = isNear && summary.isHidden && isTitleOpen
        guard shows != self.isNear else { return }
        self.isNear = shows
        offer.isHidden = false
        Motion.light.run { offer.animator().alphaValue = shows ? 1 : 0; byline.animator().alphaValue = shows ? 0 : 1 } then: { [weak self] in
            guard let self else { return }
            offer.isHidden = !self.isNear
        }
    }

    @objc func writeSummary() {
        near(false)
        summary.isWriting = true
        summary.typingAttributes = Self.summaryLook
        lay()
        window?.makeFirstResponder(summary)
    }

    @objc private func bylineClicked() {
        guard let bylineMenu else { return }
        bylineMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: byline.bounds.maxY + 6), in: byline)
    }

    // MARK: Writing the title and the sentence

    func textDidBeginEditing(_ notification: Notification) { (notification.object as? Line)?.isWriting = true }
    func textDidChange(_ notification: Notification) { lay() }
    func textDidEndEditing(_ notification: Notification) { if let line = notification.object as? Line { finish(line) } }

    func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let line = view as? Line else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): window?.makeFirstResponder(body); return true
        case #selector(NSResponder.cancelOperation(_:)): line.takeBack(); window?.makeFirstResponder(body); return true
        default: return false
        }
    }

    private func finish(_ line: Line) {
        guard line.isWriting else { return }
        line.isWriting = false
        let words = line.string.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if words != line.before { line === title ? words.isEmpty ? line.takeBack() : onTitle?(words) : onSummary?(words) }
        lay()
    }

    func dress() { needsDisplay = true; for one in [title, summary, body, byline, fade] as [NSView] { one.needsDisplay = true } }

    // MARK: Its parts

    private final class Sheet: NSView { override var isFlipped: Bool { true } }

    private final class Fade: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            let paper = WriterColor.paper.usingColorSpace(.sRGB) ?? WriterColor.paper
            NSGradient(starting: paper, ending: paper.withAlphaComponent(0))?.draw(in: bounds, angle: 90)
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }

    /// One line that can be written on, which grows downwards.
    final class Line: NSTextView {
        var isWriting = false
        fileprivate var isWide = true
        private(set) var before = ""

        convenience init() {
            let storage = NSTextStorage(), layout = NSLayoutManager(), room = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
            storage.addLayoutManager(layout); layout.addTextContainer(room)
            room.lineFragmentPadding = 0; room.widthTracksTextView = true
            self.init(frame: .zero, textContainer: room)
            drawsBackground = false; isRichText = false; textContainerInset = .zero; insertionPointColor = WriterColor.caret; allowsUndo = true
            // Nobody writes here but the author.
            isAutomaticTextReplacementEnabled = false; isAutomaticSpellingCorrectionEnabled = false; isAutomaticTextCompletionEnabled = false
            isAutomaticQuoteSubstitutionEnabled = false; isAutomaticDashSubstitutionEnabled = false; isContinuousSpellCheckingEnabled = false
            if #available(macOS 15.0, *) { writingToolsBehavior = .none }
            if #available(macOS 14.0, *) { inlinePredictionType = .no }
            isVerticallyResizable = false
        }

        func set(_ words: String, _ look: [NSAttributedString.Key: Any]) {
            before = words
            if string != words || textStorage?.length ?? 0 > 0 { textStorage?.setAttributedString(NSAttributedString(string: words, attributes: look)) }
            typingAttributes = look
        }
        fileprivate func takeBack() { string = before; isWriting = false }

        func height(in width: CGFloat, least: CGFloat) -> CGFloat {
            guard let layoutManager, let textContainer else { return least }
            textContainer.size.width = width
            layoutManager.ensureLayout(for: textContainer)
            return max(least, layoutManager.usedRect(for: textContainer).height.rounded(.up))
        }
        /// Words come in as words, whatever they looked like elsewhere.
        override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    }
}

/// The text of the article. It can be marked and copied, never changed.
@MainActor
final class ReaderBody: NSTextView {
    fileprivate var tints: [ReaderPage.Tint] = []

    static func make() -> ReaderBody {
        let storage = NSTextStorage(), layout = NSLayoutManager(), room = NSTextContainer(size: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout); layout.addTextContainer(room)
        room.lineFragmentPadding = 0; room.widthTracksTextView = true
        let view = ReaderBody(frame: .zero, textContainer: room)
        view.isEditable = false; view.isSelectable = true; view.drawsBackground = false; view.textContainerInset = .zero; view.isVerticallyResizable = false
        view.linkTextAttributes = [.foregroundColor: WriterColor.link, .cursor: NSCursor.pointingHand]
        view.selectedTextAttributes = [.backgroundColor: WriterColor.select]
        return view
    }

    func height(in width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        textContainer.size.width = width
        layoutManager.ensureLayout(for: textContainer)
        return layoutManager.usedRect(for: textContainer).height.rounded(.up)
    }

    /// The lines a stretch covers.
    func rects(of range: NSRange) -> [NSRect] {
        guard let layoutManager, let textContainer, range.location >= 0, NSMaxRange(range) <= textStorage?.length ?? 0 else { return [] }
        var found: [NSRect] = []
        let origin = textContainerOrigin
        layoutManager.enumerateEnclosingRects(forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
            found.append(rect.offsetBy(dx: origin.x, dy: origin.y))
        }
        return found
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        for tint in tints {
            (tint.kind == .new ? WriterColor.insertion : WriterColor.readerHighlight).setFill()
            for line in rects(of: tint.range) where line.insetBy(dx: -3, dy: 0).intersects(rect) {
                // As high as the letters, not as the line.
                let height = min(line.height, 32)
                NSBezierPath(roundedRect: NSRect(x: line.minX - 3, y: line.midY - height / 2 + 0.5, width: line.width + 6, height: height - 1), xRadius: 3, yRadius: 3).fill()
            }
        }
    }

    // MARK: Copying

    /// Formatted, for a mail or another editor, and without the colours of the paper.
    static func board(_ words: NSAttributedString, _ board: NSPasteboard) {
        let clean = NSMutableAttributedString(attributedString: words), whole = NSRange(location: 0, length: words.length)
        clean.removeAttribute(.foregroundColor, range: whole); clean.removeAttribute(.backgroundColor, range: whole); clean.removeAttribute(.baselineOffset, range: whole)
        board.clearContents()
        let item = NSPasteboardItem()
        if let rtf = clean.rtf(from: whole, documentAttributes: [:]) { item.setData(rtf, forType: .rtf) }
        if let html = try? clean.data(from: whole, documentAttributes: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue]) { item.setData(html, forType: .html) }
        item.setString(clean.string.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: ""), forType: .string)
        board.writeObjects([item])
    }

    override func copy(_ sender: Any?) {
        guard selectedRange().length > 0, let words = textStorage?.attributedSubstring(from: selectedRange()) else { return }
        Self.board(words, .general)
    }

    /// A link leaves the app only after its address was seen.
    override func clicked(onLink link: Any, at charIndex: Int) {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init) else { return }
        LinkQuestion.ask(url, in: window)
    }
}

/// Shows where a link leads before anything opens.
@MainActor
enum LinkQuestion {
    static func ask(_ url: URL, in window: NSWindow?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Open this link?"
        alert.informativeText = url.absoluteString
        alert.addButton(withTitle: "Open"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { NSWorkspace.shared.open(url) } }
    }
}
