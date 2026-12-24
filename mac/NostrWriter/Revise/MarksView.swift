import AppKit
import WriterFoundation

/// Bars, tints and lines around the words. It lies under the text, scrolls with
/// it, and holds shapes instead of pictures, so a book costs what a page does.
@MainActor
final class MarksView: NSView {
    struct Shape {
        let path = CGMutablePath(), colour: NSColor
        init(colour: NSColor) { self.colour = colour }
    }
    private var shapes: [CAShapeLayer] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ new: [Shape]) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while shapes.count < new.count { let one = CAShapeLayer(); layer?.addSublayer(one); shapes.append(one) }
        for (place, one) in shapes.enumerated() {
            one.path = new.indices.contains(place) ? new[place].path : nil
            if new.indices.contains(place) { one.fillColor = new[place].colour.cgColor }
        }
    }
    /// For tests.
    var shown: [CGRect] { shapes.compactMap { $0.path?.boundingBox } }
}

extension MarkdownTextView {
    /// The lines a stretch of the text covers, in the view, and where their letters stand.
    func lines(of range: Range<Int>) -> [(rect: CGRect, baseline: CGFloat)] {
        guard let layout = textLayoutManager, let content = layout.textContentManager, let storage = textStorage, range.lowerBound <= storage.length,
              let start = content.location(content.documentRange.location, offsetBy: range.lowerBound),
              let end = content.location(start, offsetBy: min(range.upperBound, storage.length) - range.lowerBound), let there = NSTextRange(location: start, end: end) else { return [] }
        layout.ensureLayout(for: there)
        var out: [(CGRect, CGFloat)] = []
        let origin = textContainerOrigin
        layout.enumerateTextSegments(in: there, type: .standard, options: []) { _, frame, baseline, _ in
            out.append((frame.offsetBy(dx: origin.x, dy: origin.y), origin.y + frame.minY + baseline)); return true
        }
        return out
    }

    /// The letters in sight, and a good page above and below.
    var nearby: Range<Int> {
        let length = textStorage?.length ?? 0
        guard let clip = enclosingScrollView?.contentView, length > 0 else { return 0..<length }
        let first = firstVisible, last = max(first, characterIndexForInsertion(at: NSPoint(x: columnStart + column, y: clip.bounds.maxY)))
        return max(0, first - 1_500)..<min(length, last + 1_500)
    }
}

extension CGMutablePath {
    func add(tint lines: [(rect: CGRect, baseline: CGFloat)]) {
        for (rect, _) in lines where rect.width > 0 {
            addRoundedRect(in: CGRect(x: rect.minX - 3, y: rect.midY - 15, width: rect.width + 6, height: 30), cornerWidth: 6, cornerHeight: 6)
        }
    }
    func add(dots lines: [(rect: CGRect, baseline: CGFloat)]) {
        for (rect, baseline) in lines { for x in stride(from: rect.minX, to: rect.maxX - 1, by: 5) { addEllipse(in: CGRect(x: x, y: baseline + 6, width: 2, height: 2)) } }
    }
    func add(line lines: [(rect: CGRect, baseline: CGFloat)]) {
        for (rect, baseline) in lines where rect.width > 0 { addRect(CGRect(x: rect.minX, y: baseline + 6, width: rect.width, height: 1.5)) }
    }
}
