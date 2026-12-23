import AppKit
import SwiftUI

/// The writing page: a centred column that fills the window and, at its lower
/// left, one sentence when something needs the author. During a focus session
/// one line stands above it.
@MainActor
final class WritingPage: NSViewController {
    let scroll = PageScroll()
    let placeholder = NSTextField(labelWithString: "Write what you think.")
    private let notice = NSTextField(labelWithString: "")
    let noticeAction = NSButton(title: "", target: nil, action: nil)
    private let editor: MarkdownTextView
    private var scrollTop: NSLayoutConstraint?
    private var bar: NSView?
    /// Where the first line begins, if not at 22 % of the window.
    var firstLine: CGFloat?
    private var noticeStart: NSLayoutConstraint?

    init(editor: MarkdownTextView) { self.editor = editor; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = PaperView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.documentView = editor
        // The first line begins at 22 % of the window, the last can be written well above its edge.
        scroll.automaticallyAdjustsContentInsets = false
        placeholder.setAccessibilityElement(false)
        notice.font = .systemFont(ofSize: 12.5); notice.textColor = WriterColor.quiet
        notice.lineBreakMode = .byTruncatingTail
        notice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notice.setAccessibilityIdentifier("notice")
        noticeAction.isBordered = false
        noticeAction.setAccessibilityIdentifier("notice-action")
        let news = NewsLine(views: [notice, noticeAction])
        news.spacing = 6; news.isHidden = true
        editor.addSubview(placeholder)
        for item in [scroll, news] { item.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(item) }
        let scrollTop = scroll.topAnchor.constraint(equalTo: view.topAnchor), noticeStart = news.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 60)
        (self.scrollTop, self.noticeStart) = (scrollTop, noticeStart)
        NSLayoutConstraint.activate([
            scrollTop, noticeStart,
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            news.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            news.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12)
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Six points of paper lie around the sentence, so that words behind it don't disturb.
        noticeStart?.constant = max(18, editor.convert(NSPoint(x: editor.columnStart, y: 0), to: view).x - 6)
        let height = view.bounds.height, above = height - scroll.frame.maxY
        let insets = NSEdgeInsets(top: max(0, (firstLine ?? (height * 0.22).rounded()) - above), left: 0, bottom: (height * 0.55).rounded(), right: 0)
        guard insets.top != scroll.contentInsets.top || insets.bottom != scroll.contentInsets.bottom else { return }
        let clip = scroll.contentView, wasAtTop = clip.bounds.minY <= -scroll.contentInsets.top + 0.5
        scroll.contentInsets = insets
        if wasAtTop { clip.scroll(to: NSPoint(x: clip.bounds.minX, y: -insets.top)); scroll.reflectScrolledClipView(clip) }
    }

    /// Behind the text and the line below it.
    func lay(_ glow: NSView) {
        glow.frame = view.bounds; glow.autoresizingMask = [.width, .height]
        view.addSubview(glow, positioned: .below, relativeTo: nil)
    }

    var onScrollByHand: (() -> Void)? { get { scroll.onScrollByHand } set { scroll.onScrollByHand = newValue } }

    func showPlaceholder(in font: NSFont) { placeholder.font = font; placeholder.sizeToFit(); placePlaceholder() }

    /// Where the first letter will be, a little behind the caret.
    func placePlaceholder() { placeholder.setFrameOrigin(NSPoint(x: editor.columnStart + 4, y: editor.textContainerOrigin.y)) }

    /// One sentence, and the one thing to do about it.
    func show(_ text: String, action: String?) {
        guard text != notice.stringValue || (action ?? "") != noticeAction.title else { return }
        notice.stringValue = text
        noticeAction.attributedTitle = NSAttributedString(string: action ?? "", attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: WriterColor.ink])
        notice.superview?.isHidden = text.isEmpty; noticeAction.isHidden = action == nil
        if !text.isEmpty { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
    }

    func showBar(_ new: NSView?) {
        bar?.removeFromSuperview()
        bar = new
        scrollTop?.isActive = false
        if let new {
            new.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(new)
            NSLayoutConstraint.activate([
                new.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), new.heightAnchor.constraint(equalToConstant: 46),
                new.leadingAnchor.constraint(equalTo: view.leadingAnchor), new.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            scrollTop = scroll.topAnchor.constraint(equalTo: new.bottomAnchor)
        } else { scrollTop = scroll.topAnchor.constraint(equalTo: view.topAnchor) }
        scrollTop?.isActive = true
        view.needsLayout = true
    }
}

private final class PaperView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = WriterColor.paper.cgColor }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { nil }
}

/// The sentence at the foot of the page, on a little paper of its own.
private final class NewsLine: NSStackView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6); layer?.cornerRadius = 6 }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = WriterColor.paper.cgColor }
}

/// Lets everything around the page leave while words are coming, and brings it
/// back when the mouse moves.
@MainActor
final class QuietChrome {
    private weak var window: NSWindow?
    private let around: [NSView], circles: NSView
    /// Where one reads over a text, the bar stays.
    var isHeld = false { didSet { if isHeld { show() } } }
    private(set) var isQuiet = false
    private var keys = 0
    private var mouse: NSPoint?

    init(window: NSWindow, around: [NSView], circles: NSView) { self.window = window; self.around = around; self.circles = circles }

    /// The first two keys may be a slip, the third is writing.
    func typing() {
        // With VoiceOver, everything stays where it can be found.
        guard !isQuiet, !isHeld, !NSWorkspace.shared.isVoiceOverEnabled, window?.attachedSheet == nil else { return }
        keys += 1
        guard keys >= 3 else { return }
        isQuiet = true; mouse = nil
        fade(to: 0, .barLeaves)
    }

    /// A hand that only touches the desk is no wish to see the bar.
    func mouseMoved(to place: NSPoint) {
        guard isQuiet else { return }
        guard let mouse else { mouse = place; return }
        if hypot(place.x - mouse.x, place.y - mouse.y) > 3 { show() }
    }

    func show() {
        keys = 0
        guard isQuiet else { return }
        isQuiet = false
        fade(to: 1, .barReturns)
    }

    private func fade(to alpha: CGFloat, _ motion: Motion) {
        let titlebar = window?.standardWindowButton(.closeButton)?.superview
        let hasLights = window?.styleMask.contains(.fullScreen) == false && window?.styleMask.contains(.closable) == true
        motion.run {
            for view in around { view.animator().alphaValue = alpha }
            titlebar?.animator().alphaValue = alpha
            circles.animator().alphaValue = hasLights ? 1 - alpha : 0
        }
    }
}

/// Stands where the red, yellow and green buttons are while those are away.
final class CirclesView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        WriterColor.line.setFill()
        for x in [0.0, 20, 40] { NSBezierPath(ovalIn: NSRect(x: x, y: 0, width: 12, height: 12)).fill() }
    }
}

/// The room around the text belongs to it: a click above or below puts the caret there.
final class PageScroll: NSScrollView {
    var onScrollByHand: (() -> Void)?

    /// The system sets its own choice again whenever a mouse comes or goes. A bar
    /// that takes room would push the column out of the middle.
    override var scrollerStyle: NSScroller.Style { get { .overlay } set { super.scrollerStyle = .overlay } }

    /// The system lays the find bar above the inset, which is half a page high here.
    override func tile() {
        super.tile()
        guard isFindBarVisible, let findBarView, findBarView.superview === self else { return }
        let y = isFlipped ? bounds.maxY - findBarView.frame.height : bounds.minY
        if findBarView.frame.minY != y { findBarView.setFrameOrigin(NSPoint(x: findBarView.frame.minX, y: y)) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let editor = documentView as? NSTextView else { return super.mouseDown(with: event) }
        let isAbove = editor.convert(event.locationInWindow, from: nil).y < 0
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: isAbove ? 0 : editor.textStorage?.length ?? 0, length: 0))
    }

    override func scrollWheel(with event: NSEvent) { onScrollByHand?(); super.scrollWheel(with: event) }
}
