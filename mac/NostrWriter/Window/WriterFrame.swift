import AppKit
import SwiftUI
import WriterFoundation

/// The page fills the window. Everything else lies over its margins, by the
/// numbers of the design, and never moves the column by a point.
@MainActor
final class WriterFrame: NSViewController {
    private(set) var page: PageController?
    let places = PlacesBar()
    let footer = FootLine(labelWithString: "")
    let circles = CirclesView(frame: NSRect(x: 20, y: 24, width: 52, height: 12))
    let name = NameLine()
    let lenses = LensBar()
    /// Notes level with the lines they belong to.
    let beside = BesideView()
    private let veil = VeilView()
    /// Publish: another view of the same text, in front of the page.
    private var other: NSView?
    private(set) var drawer: NSView?, margin: NSView?, sheet: NSView?, keys: NSView?
    /// The author moved the mouse, so everything is wanted back.
    var onMouseMove: ((NSPoint) -> Void)?
    /// A window with narrow margins lays them over the page.
    var onRoomChange: (() -> Void)?
    private(set) var isNarrow = false

    // MARK: A session

    /// Over everything, before a session.
    var night: KeyholeView? { didSet { lay(night, for: oldValue) } }
    /// The way out, where the places are otherwise.
    var edge: NSView? { didSet { lay(edge, for: oldValue); places.isHidden = edge != nil } }
    /// At the upper edge, over everything.
    var line: NSView? { didSet { lay(line, for: oldValue) } }
    /// On the paper below the words.
    var farewell: NSView? { didSet { lay(farewell, for: oldValue, fades: true) } }
    /// The page moved so that its caret stands in the keyhole.
    var pageShift = CGPoint.zero { didSet { if pageShift != oldValue { page?.view.setFrameOrigin(pageShift) } } }

    private func lay(_ new: NSView?, for old: NSView?, fades: Bool = false) {
        guard new !== old else { return }
        if let old {
            if fades, old.window?.isVisible == true { Motion.barLeaves.run { old.animator().alphaValue = 0 } then: { old.removeFromSuperview() } } else { old.removeFromSuperview() }
        }
        guard let new else { return }
        view.addSubview(new, positioned: .above, relativeTo: nil)
        if let line, line !== new { view.addSubview(line, positioned: .above, relativeTo: nil) }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        if fades, view.window?.isVisible == true { new.alphaValue = 0; Motion.places.run { new.animator().alphaValue = 1 } }
    }

    /// To its place, while the keyhole opens.
    func glidePage() {
        guard pageShift != .zero, let page else { return }
        let from = pageShift
        pageShift = .zero
        page.view.setFrameOrigin(from)
        Motion.keyholeOpens.run { page.view.animator().setFrameOrigin(.zero) }
    }
    func stopPage() {
        pageShift = .zero
        guard let view = page?.view else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0; view.animator().setFrameOrigin(.zero) }
        view.setFrameOrigin(.zero)
    }

    override func loadView() {
        view = FlippedView()
        footer.font = .monospacedDigitSystemFont(ofSize: 12.5 * Around.scale, weight: .regular); footer.textColor = WriterColor.quiet; footer.alignment = .right
        footer.setAccessibilityIdentifier("footer")
        circles.alphaValue = 0; circles.setAccessibilityElement(false)
        lenses.isHidden = true
        for one in [beside, veil, footer, places, circles, name, lenses] as [NSView] { view.addSubview(one) }
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMouseMove?(event.locationInWindow); super.mouseMoved(with: event) }

    /// What leaves while words are coming.
    var around: [NSView] { [places, footer, name, veil, lenses] }

    // MARK: What lies in it

    func show(_ new: PageController) {
        if let page { page.view.removeFromSuperview(); page.removeFromParent() }
        page = new
        addChild(new)
        new.view.frame = view.bounds
        view.addSubview(new.view, positioned: .below, relativeTo: beside)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }

    func showOther(_ new: NSView?) {
        let old = other
        other = new
        if let new {
            new.frame = otherRoom
            view.addSubview(new, positioned: .below, relativeTo: beside)
            new.alphaValue = 0
        }
        Motion.places.run { new?.animator().alphaValue = 1; old?.animator().alphaValue = 0; page?.view.animator().alphaValue = new == nil ? 1 : 0 } then: { [weak self] in
            old?.removeFromSuperview()
            self?.page?.view.isHidden = self?.other != nil
        }
        if new == nil { page?.view.isHidden = false }
        view.needsLayout = true
    }

    private var otherRoom: NSRect { NSRect(x: 0, y: 56, width: view.bounds.width, height: max(0, view.bounds.height - 56)) }

    enum Part { case drawer, margin, sheet, keys }

    /// Puts something into a margin, or takes it away.
    func set(_ part: Part, _ new: NSView?) {
        let path: ReferenceWritableKeyPath<WriterFrame, NSView?> = switch part { case .drawer: \.drawer; case .margin: \.margin; case .sheet: \.sheet; case .keys: \.keys }
        let old = self[keyPath: path]
        guard old !== new else { return }
        self[keyPath: path] = new
        if let new {
            view.addSubview(new)
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        }
        guard view.window?.isVisible == true else { old?.removeFromSuperview(); return }
        // One thing takes the place of another without a flicker.
        if old != nil, new != nil { old?.removeFromSuperview(); return }
        new?.alphaValue = 0
        Motion.drawer.run { new?.animator().alphaValue = 1; old?.animator().alphaValue = 0 } then: { old?.removeFromSuperview() }
    }

    func isShown(_ part: Part) -> Bool {
        let view = switch part { case .drawer: drawer; case .margin: margin; case .sheet: sheet; case .keys: keys }
        return view != nil
    }

    // MARK: Where it lies

    /// The words of the column, from edge to edge.
    var column: ClosedRange<CGFloat> {
        guard let editor = page?.editor else { return 280...960 }
        let width = min(editor.column, view.bounds.width - 120), start = ((view.bounds.width - width) / 2).rounded(.down)
        return start...(start + max(0, width))
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let size = view.bounds.size, column = column
        page?.view.frame = view.bounds.offsetBy(dx: pageShift.x, dy: pageShift.y)
        night?.frame = view.bounds
        line?.frame = NSRect(x: 0, y: 0, width: size.width, height: BurnLine.height)
        if let edge { let wanted = edge.fittingSize; edge.frame = NSRect(x: ((size.width - wanted.width) / 2).rounded(), y: 16, width: wanted.width, height: PlacesBar.height) }
        if let farewell {
            let width = max(320, column.upperBound - column.lowerBound), height = farewell.fittingSize.height
            // Its paper also covers the signs that hang left of the column.
            farewell.frame = NSRect(x: ((size.width - width) / 2).rounded(.down) - Farewell.side, y: size.height - height, width: width + 2 * Farewell.side, height: height)
        }
        other?.frame = otherRoom
        veil.frame = NSRect(x: 0, y: 0, width: size.width, height: 72)
        let bar = places.width, bars = lenses.width
        lenses.frame = NSRect(x: size.width - 24 - bars, y: 16, width: bars, height: 28)
        // In a narrow window the places make room for the lenses.
        let middle = ((size.width - bar) / 2).rounded(), last = showsLenses ? lenses.frame.minX - 24 - bar : middle
        places.frame = NSRect(x: max(86, min(middle, last)), y: 16, width: bar, height: PlacesBar.height)
        name.frame = NSRect(x: 86, y: 16, width: max(0, min(260, places.frame.minX - 106)), height: 28)
        placeFooter()
        // A note needs its own width, the air before it and the edge of the window.
        let isNarrow = column.lowerBound < 32 + 224 + 24
        if isNarrow != self.isNarrow { self.isNarrow = isNarrow; DispatchQueue.main.async { [weak self] in self?.onRoomChange?() } }
        beside.frame = view.bounds; beside.column = column; beside.isNarrow = isNarrow; beside.needsLayout = true
        if let drawer { drawer.frame = isNarrow ? NSRect(x: 8, y: 56, width: 252, height: max(0, size.height - 64)) : NSRect(x: 16, y: 74, width: 228, height: max(0, size.height - 74 - 18)) }
        if let margin {
            let wanted = margin.fittingSize, height = min(wanted.height, size.height - 84 - 40)
            margin.frame = isNarrow ? NSRect(x: size.width - 256 - 16, y: 56, width: 256, height: min(wanted.height, size.height - 72)) : NSRect(x: column.upperBound + 32, y: 84, width: 224, height: height)
        }
        sheet?.frame = view.bounds
        if let keys {
            let wanted = keys.fittingSize
            keys.frame = NSRect(x: ((size.width - wanted.width) / 2).rounded(), y: size.height - wanted.height - 28, width: wanted.width, height: wanted.height)
        }
    }

    func placeFooter() {
        let size = footer.fittingSize, air = FootLine.air
        footer.frame = NSRect(x: view.bounds.width - 24 + air - size.width, y: view.bounds.height - 18 + air - size.height, width: size.width, height: size.height)
        // Where the page says something on the left and there is no room for both, this stands above it.
        if let news = page?.page.newsWidth, column.lowerBound - 6 + news + 12 > footer.frame.minX { footer.frame.origin.y -= size.height }
    }

    func say(_ words: String) {
        guard footer.stringValue != words else { return }
        footer.stringValue = words
        placeFooter()
    }

    /// During a session only the text is left, and the line above it. The places come with the mouse.
    var isBare = false { didSet { footer.isHidden = isBare; name.isHidden = true } }
    var showsLenses = false { didSet { lenses.isHidden = !showsLenses; view.needsLayout = true } }

    /// The page steps back behind what lies over it.
    func rest(_ isResting: Bool) { Motion.light.run { page?.view.animator().alphaValue = isResting ? 0.4 : 1 } }

    /// From the page to the notes, the sentence at the lower edge, the ways to look and the places, and back.
    func leavePage(_ isForward: Bool) {
        guard let window = view.window, let editor = page?.editor else { return }
        var stops: [NSView] = [editor] + beside.inOrder
        for one in [drawer, margin, page?.page.noticeAction] as [NSView?] { if let one, !one.isHiddenOrHasHiddenAncestor { stops.append(one) } }
        for bar in [lenses, places] as [WordRow] where !bar.isHidden { stops += bar.views }
        for (one, next) in zip(stops, stops.dropFirst() + [editor]) { Self.last(of: one).nextKeyView = next }
        if isForward { window.selectKeyView(following: editor) } else { window.selectKeyView(preceding: editor) }
    }

    /// A view of notes has a ring of its own inside. What comes after it hangs on its last link.
    private static func last(of view: NSView) -> NSView {
        var last = view, seen: Set<ObjectIdentifier> = [ObjectIdentifier(view)]
        while let next = last.nextKeyView, next !== view, next.isDescendant(of: view), seen.insert(ObjectIdentifier(next)).inserted { last = next }
        return last
    }

    func dress() { places.dress(); lenses.dress(); veil.needsDisplay = true; footer.textColor = WriterColor.quiet; footer.font = .monospacedDigitSystemFont(ofSize: 12.5 * Around.scale, weight: .regular); view.needsLayout = true; circles.needsDisplay = true }
}

/// Holds something over the whole page. A click beside it takes it away.
final class Backdrop: NSView {
    private let content: NSView, width: CGFloat, top: CGFloat, air: CGFloat
    var onClick: (() -> Void)?

    init(_ content: NSView, width: CGFloat, top: CGFloat, shadow: CGFloat) {
        self.content = content; self.width = width; self.top = top; air = shadow
        super.init(frame: .zero)
        addSubview(content)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        // The view is larger than the paper by the room its shadow needs.
        let width = min(width, bounds.width - 48), height = min(content.fittingSize.height, bounds.height - top + air)
        content.frame = NSRect(x: ((bounds.width - width) / 2).rounded(.down) - air, y: top - air, width: width + 2 * air, height: height)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let here = superview.map { convert(point, from: $0) } ?? point
        return content.frame.insetBy(dx: air, dy: air).contains(here) ? super.hitTest(point) : self
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// What is said at the lower right, on a little paper of its own, so that words behind it don't disturb.
final class FootLine: NSTextField {
    static let air: CGFloat = 6
    override class var cellClass: AnyClass? { get { Cell.self } set {} }
    override var stringValue: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    private final class Cell: NSTextFieldCell {
        override func cellSize(forBounds rect: NSRect) -> NSSize { let size = super.cellSize(forBounds: rect); return NSSize(width: size.width + 2 * air, height: size.height + 2 * air) }
        override func drawingRect(forBounds rect: NSRect) -> NSRect { super.drawingRect(forBounds: rect.insetBy(dx: air, dy: air)) }
        override func draw(withFrame frame: NSRect, in view: NSView) {
            if !stringValue.isEmpty { WriterColor.paper.setFill(); NSBezierPath(roundedRect: frame, xRadius: air, yRadius: air).fill() }
            super.draw(withFrame: frame, in: view)
        }
    }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// The upper edge of the paper, over words that scroll away below the places.
private final class VeilView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let paper = WriterColor.paper.usingColorSpace(.sRGB) ?? WriterColor.paper
        NSGradient(colorsAndLocations: (paper, 0), (paper, 0.66), (paper.withAlphaComponent(0), 1))?.draw(in: bounds, angle: 90)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// The name of the text beside the lights, with its picture to drag. It comes
/// when the mouse rests there.
@MainActor
final class NameLine: NSView, NSDraggingSource {
    private let icon = NSImageView(), button = NSButton(title: "", target: nil, action: nil)
    private(set) var url: URL?
    var onRename: (() -> Void)?

    init() {
        super.init(frame: .zero)
        icon.frame = NSRect(x: 0, y: 6, width: 16, height: 16); icon.unregisterDraggedTypes(); icon.setAccessibilityElement(false); icon.cell?.setAccessibilityElement(false)
        button.isBordered = false; button.target = self; button.action = #selector(rename); button.alignment = .left
        button.lineBreakMode = .byTruncatingMiddle; button.toolTip = "Rename"
        addSubview(icon); addSubview(button)
        isHidden = true
    }
    required init?(coder: NSCoder) { nil }

    func show(_ name: String, _ url: URL?) {
        self.url = url
        button.attributedTitle = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 12.5 * Around.scale), .foregroundColor: WriterColor.quiet])
        button.setAccessibilityLabel("Rename \(name)")
        icon.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let start: CGFloat = icon.image == nil ? 0 : 22
        button.frame = NSRect(x: start, y: 4, width: min(button.fittingSize.width, max(0, bounds.width - start)), height: 20)
    }

    @objc private func rename() { onRename?() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let here = superview.map { convert(point, from: $0) } ?? point
        if icon.frame.contains(here) { return self }
        return button.frame.contains(here) ? button : nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let url else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(icon.frame, contents: icon.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? [.copy, .link, .generic] : .copy }
}

/// Something in a margin. Where the margin is too narrow, it lies on a paper of
/// its own over the page.
struct InMargin<Content: View>: View {
    let isRaised: Bool
    @ViewBuilder var content: Content

    var body: some View {
        if isRaised {
            // In a low window it is scrolled, never cut.
            ViewThatFits(in: .vertical) {
                content.padding(16)
                ScrollView(.vertical, showsIndicators: false) { content.padding(16) }
            }
                .background(Color(nsColor: WriterColor.raise), in: .rect(cornerRadius: 12))
                .shadow(color: Color(nsColor: WriterColor.shade).opacity(0.08), radius: 3, y: 2)
                .shadow(color: Color(nsColor: WriterColor.shade).opacity(0.16), radius: 20, y: 12)
        } else { content }
    }
}

extension NSHostingView {
    /// Lies where it is put, also below the title bar.
    static func laid(_ content: Content, label: String? = nil) -> NSHostingView {
        let view = NSHostingView(rootView: content)
        view.safeAreaRegions = []
        if let label { view.setAccessibilityLabel(label) }
        return view
    }
}

/// Something the app has to say about a text, in the margin.
struct MarginNote: Identifiable {
    struct Button { let title: String, isStrong: Bool, action: @MainActor () -> Void }
    let id: String
    var title: String?
    let text: String
    var buttons: [Button] = []
}

struct MarginNotes: View {
    let notes: [MarginNote]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(notes) { note in
                VStack(alignment: .leading, spacing: 4) {
                    if let title = note.title { Text(title).fontWeight(.semibold).foregroundStyle(Color(nsColor: WriterColor.ink)) }
                    Text(note.text).foregroundStyle(.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    if !note.buttons.isEmpty {
                        HStack(spacing: 14) {
                            ForEach(note.buttons, id: \.title) { button in
                                Button(button.title) { button.action() }.buttonStyle(.plain).fontWeight(button.isStrong ? .semibold : .regular)
                                    .foregroundStyle(Color(nsColor: button.isStrong ? WriterColor.ink : WriterColor.quiet))
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .font(.system(size: 13 * Around.scale)).frame(width: 224, alignment: .leading)
    }
}
