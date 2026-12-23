import AppKit
import SwiftUI

/// The writing page: a centred column, one quiet line below it and, during a
/// focus session, one line above it.
@MainActor
final class WritingPage: NSViewController {
    let scroll = NSScrollView()
    let placeholder = NSTextField(labelWithString: "Write what you think.")
    let strip = NSStackView()
    private let notice = NSTextField(labelWithString: "")
    let noticeAction = NSButton(title: "", target: nil, action: nil)
    private let editor: MarkdownTextView
    private var scrollTop: NSLayoutConstraint?
    private var placeholderLeading: NSLayoutConstraint?
    private var placeholderTop: NSLayoutConstraint?
    private var bar: NSView?

    init(editor: MarkdownTextView) { self.editor = editor; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = PaperView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.documentView = editor
        placeholder.textColor = WriterColor.sign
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
        for item in [scroll, placeholder, foot] { item.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(item) }
        // Text ends below the toolbar, which has no background of its own.
        let scrollTop = scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        let leading = placeholder.leadingAnchor.constraint(equalTo: scroll.leadingAnchor), top = placeholder.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        self.scrollTop = scrollTop; placeholderLeading = leading; placeholderTop = top
        NSLayoutConstraint.activate([
            scrollTop, leading, top,
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -6),
            foot.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18), foot.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            foot.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            strip.widthAnchor.constraint(equalTo: foot.widthAnchor), strip.heightAnchor.constraint(equalToConstant: 20),
            news.widthAnchor.constraint(lessThanOrEqualTo: foot.widthAnchor)
        ])
        news.isHidden = true
        editor.onInsetChange = { [weak self] inset in
            self?.placeholderLeading?.constant = inset.width
            self?.placeholderTop?.constant = inset.height + (self?.bar == nil ? 0 : 46)
        }
    }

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
        editor.onInsetChange?(editor.textContainerInset)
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
    var onMouseMove: (() -> Void)?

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
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMouseMove?(); super.mouseMoved(with: event) }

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
        if view.window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { item.animator().isCollapsed = !shown }
        else { item.isCollapsed = !shown }
    }
}

/// Lets toolbar and status line fade while words are coming, and brings them
/// back with the first move of the mouse.
@MainActor
final class QuietChrome {
    private weak var window: NSWindow?
    private let strip: NSView
    private(set) var isQuiet = false

    init(window: NSWindow, strip: NSView) { self.window = window; self.strip = strip }

    func typing() {
        // With VoiceOver, everything stays where it can be found.
        guard !isQuiet, !NSWorkspace.shared.isVoiceOverEnabled, window?.attachedSheet == nil else { return }
        isQuiet = true
        fade(to: 0, over: 0.6)
    }

    func show() {
        guard isQuiet else { return }
        isQuiet = false
        fade(to: 1, over: 0.15)
    }

    private func fade(to alpha: CGFloat, over seconds: Double) {
        let titlebar = window?.standardWindowButton(.closeButton)?.superview
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : seconds
            strip.animator().alphaValue = alpha
            titlebar?.animator().alphaValue = alpha
        }
    }
}
