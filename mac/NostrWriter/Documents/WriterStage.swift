import AppKit
import SwiftUI

/// The writing page: a centred column, one quiet line below it and, during a
/// focus session, one line above it.
@MainActor
final class WritingPage: NSViewController {
    let scroll = PageScroll()
    let placeholder = NSTextField(labelWithString: "Write what you think.")
    let strip = NSStackView()
    private let notice = NSTextField(labelWithString: "")
    let noticeAction = NSButton(title: "", target: nil, action: nil)
    private let editor: MarkdownTextView
    private var scrollTop: NSLayoutConstraint?
    private var bar: NSView?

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
        strip.orientation = .horizontal; strip.spacing = 14
        notice.font = .systemFont(ofSize: 11); notice.textColor = WriterColor.quiet
        notice.lineBreakMode = .byTruncatingTail
        notice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notice.setAccessibilityIdentifier("notice")
        noticeAction.isBordered = false; noticeAction.controlSize = .small
        noticeAction.setAccessibilityIdentifier("notice-action")
        let news = NSStackView(views: [notice, noticeAction])
        news.spacing = 6
        let foot = NSStackView(views: [news, strip])
        foot.orientation = .vertical; foot.alignment = .leading; foot.spacing = 2
        editor.addSubview(placeholder)
        for item in [scroll, foot] { item.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(item) }
        // Text ends below the toolbar, which has no background of its own.
        let scrollTop = scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        self.scrollTop = scrollTop
        NSLayoutConstraint.activate([
            scrollTop,
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -6),
            foot.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18), foot.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            foot.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            strip.widthAnchor.constraint(equalTo: foot.widthAnchor), strip.heightAnchor.constraint(equalToConstant: 20),
            news.widthAnchor.constraint(lessThanOrEqualTo: foot.widthAnchor)
        ])
        news.isHidden = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let height = view.bounds.height, above = height - scroll.frame.maxY
        let insets = NSEdgeInsets(top: max(0, (height * 0.22).rounded() - above), left: 0, bottom: (height * 0.55).rounded(), right: 0)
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
        noticeAction.attributedTitle = NSAttributedString(string: action ?? "", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: WriterColor.link])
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
        } else { scrollTop = scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor) }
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

/// A place beside the page that is empty until somebody wants to see it.
@MainActor
final class LatePane: NSViewController {
    private var make: (@MainActor () -> NSViewController)?

    init(_ make: @escaping @MainActor () -> NSViewController) { self.make = make; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { nil }
    override func loadView() { view = NSView() }

    func fill() {
        guard let make else { return }
        self.make = nil
        let pane = make()
        addChild(pane)
        pane.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pane.view)
        NSLayoutConstraint.activate([
            pane.view.topAnchor.constraint(equalTo: view.topAnchor), pane.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pane.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), pane.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }
}

/// Library, page and passage inspector, side by side as the system draws them.
@MainActor
final class WriterStage: NSViewController {
    let page: WritingPage
    private let split = NSSplitViewController()
    private let sidebar: NSSplitViewItem
    private let inspector: NSSplitViewItem
    /// The author moved the mouse, so everything is wanted back.
    var onMouseMove: ((NSPoint) -> Void)?
    let circles = CirclesView(frame: NSRect(x: 0, y: 0, width: 52, height: 12))

    init(page: WritingPage, sidebar: LatePane, inspector: LatePane) {
        self.page = page
        self.sidebar = NSSplitViewItem(sidebarWithViewController: sidebar)
        self.inspector = NSSplitViewItem(inspectorWithViewController: inspector)
        super.init(nibName: nil, bundle: nil)
        self.sidebar.minimumThickness = 180; self.sidebar.maximumThickness = 300
        self.sidebar.isCollapsed = !ApplicationEnvironment.defaults.bool(forKey: "showsLibrary")
        self.inspector.minimumThickness = 260; self.inspector.maximumThickness = 420
        self.inspector.isCollapsed = true
        if !self.sidebar.isCollapsed { sidebar.fill() }
        let middle = NSSplitViewItem(viewController: page)
        middle.minimumThickness = 320
        split.splitViewItems = [self.sidebar, middle, self.inspector]
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        addChild(split)
        split.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(split.view)
        NSLayoutConstraint.activate([
            split.view.topAnchor.constraint(equalTo: view.topAnchor), split.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            split.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), split.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        circles.translatesAutoresizingMaskIntoConstraints = false; circles.alphaValue = 0
        circles.setAccessibilityElement(false)
        view.addSubview(circles)
        NSLayoutConstraint.activate([
            circles.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), circles.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            circles.widthAnchor.constraint(equalToConstant: 52), circles.heightAnchor.constraint(equalToConstant: 12)
        ])
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMouseMove?(event.locationInWindow); super.mouseMoved(with: event) }

    var showsSidebar: Bool {
        get { !sidebar.isCollapsed }
        set { set(sidebar, newValue) }
    }
    var showsInspector: Bool {
        get { !inspector.isCollapsed }
        set { set(inspector, newValue) }
    }

    private func set(_ item: NSSplitViewItem, _ shown: Bool) {
        guard item.isCollapsed == shown else { return }
        if shown { (item.viewController as? LatePane)?.fill() }
        if view.window?.isVisible == true, !Motion.isReduced { Motion.drawer.run { item.animator().isCollapsed = !shown } }
        else { item.isCollapsed = !shown }
    }
}

/// Lets the bar and the line below the page leave while words are coming, and
/// brings them back when the mouse moves.
@MainActor
final class QuietChrome {
    private weak var window: NSWindow?
    private let strip: NSView, circles: NSView
    private(set) var isQuiet = false
    private var keys = 0
    private var mouse: NSPoint?

    init(window: NSWindow, strip: NSView, circles: NSView) { self.window = window; self.strip = strip; self.circles = circles }

    /// The first two keys may be a slip, the third is writing.
    func typing() {
        // With VoiceOver, everything stays where it can be found.
        guard !isQuiet, !NSWorkspace.shared.isVoiceOverEnabled, window?.attachedSheet == nil else { return }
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
            strip.animator().alphaValue = alpha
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
