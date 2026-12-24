import AppKit
import WriterFoundation

/// How the page looks at this moment: the paper, the ink that dries, the light on
/// a sentence, the caret, and the height the hands write at.
///
/// The text itself knows only what each piece is. The colour is given when a
/// paragraph is laid out, and again when the look of it changes, so nothing here
/// ever touches a letter, the undo steps or the layout, and only what is in sight
/// costs anything.
@MainActor
final class PageLook: NSObject {
    private let editor: MarkdownTextView
    let caret = CaretView()
    /// Lies behind the whole page, so that no edge of the text cuts it.
    let glow = GlowView()
    private var lamp = CGPoint.zero
    private(set) var paper = Paper(.day)
    private(set) var ink = InkState(), light = PageLight()
    /// The light as it was, while it goes over to the new place.
    private var lightBefore: PageLight?, lightSince = 0.0
    /// The light is going on or off, which concerns the whole page.
    private var isWide = false
    private var line = WritingLine()
    /// Stretches that have a colour of their own while one reads over the text.
    struct Passage: Equatable { var range: Range<Int>; let colour: Ink; var strength = 1.0 }
    private(set) var passages: [Passage] = []
    /// While a mark is chosen, the caret stands nowhere.
    var hidesCaret = false { didSet { if hidesCaret != oldValue { showCaret() } } }
    private var mode = PageLight.Mode.off, hasInk = true
    private var size: CGFloat = 20
    private var link: CADisplayLink?
    private var waiting: Task<Void, Never>?
    private var lastCaret = 0
    var clock: () -> Double = { CACurrentMediaTime() }
    /// Whether something is drawn step by step right now.
    var isMoving: Bool { link != nil }

    init(editor: MarkdownTextView) {
        self.editor = editor
        super.init()
        editor.insertionPointColor = .clear
        editor.drawsBackground = false
        caret.frame = editor.bounds; caret.autoresizingMask = [.width, .height]
        editor.addSubview(caret, positioned: .above, relativeTo: nil)
        editor.textLayoutManager?.renderingAttributesValidator = { [weak self] layout, fragment in
            MainActor.assumeIsolated { self?.wasLaidOut(fragment, in: layout) }
        }
    }

    // MARK: What is chosen

    func use(_ paper: Paper, light mode: PageLight.Mode, ink hasInk: Bool, keepsLine: Bool, size: CGFloat) {
        let isOther = paper != self.paper, turned = mode != self.mode, held = keepsLine != line.isOn
        self.paper = paper; self.mode = mode; self.hasInk = hasInk; self.size = size
        editor.backgroundColor = paper.paper.colour
        editor.selectedTextAttributes = [.backgroundColor: paper.select.colour]
        caret.colour = paper.caret.colour
        caret.glow = paper.isDark ? NSColor(srgbRed: 1, green: 138 / 255, blue: 79 / 255, alpha: 0.45) : nil
        glow.isHidden = !(paper.isDark && mode != .off)
        if !hasInk { ink.dryAtOnce() }
        if turned { turnLight(to: here) }
        if isOther { lightBefore = nil; recolour(nil) }
        line.isOn = keepsLine
        if held, keepsLine { follow(.switchedOn) }
        showCaret(.stepped)
    }

    // MARK: What the author does

    /// A key did its work and the paragraph is dressed.
    func textChanged(byHand: Bool) {
        endGlide()
        let here = here, now = clock()
        if byHand, hasInk { ink.changed(here.sentence, ending: here.ending, at: now) } else { ink.visits(here.sentence, at: now) }
        if Motion.isReduced { ink.endDrying() }
        turnLight(to: here)
        // Finding the caret lays its paragraph out, and that gives it its colours.
        freshlyLaidOut = nil
        let place = caretPlace
        if freshlyLaidOut != here.paragraph { recolour(here.paragraph) }
        showCaret(.typed, at: place)
        if byHand { follow(.typing, to: place) }
        keepTime()
    }

    /// The caret went somewhere else, or on with the words.
    func caretMoved(whileTyping: Bool = false) {
        let here = here
        ink.visits(here.sentence, at: clock())
        if Motion.isReduced, ink.isDrying { let last = ink.drying.map(\.range); ink.endDrying(); last.forEach { recolour($0) } }
        turnLight(to: here)
        let place = editor.selectedRange().location
        showCaret(whileTyping ? .typed : abs(place - lastCaret) > 1 ? .jumped : .stepped)
        if !whileTyping { line.pause() }
        keepTime()
    }

    /// Everything behind a change moves along.
    func edited(_ span: EditSpan) {
        ink.edited(span); light.edited(span); lightBefore?.edited(span)
        // One place earlier rather than one paragraph missed.
        if let place = uncoloured, span.start < place { uncoloured = max(span.start, place + span.newEnd - span.oldEnd - 1) }
        if !passages.isEmpty { passages = passages.compactMap { one in span.moves(one.range).map { Passage(range: $0, colour: one.colour, strength: one.strength) } } }
    }

    func scrolledByHand() { line.pause() }

    func paint(_ new: [Passage]) {
        let old = passages
        guard new != old else { return }
        passages = new
        let changed = old.filter { !new.contains($0) } + new.filter { !old.contains($0) }
        if changed.count > 40 { recolour(nil) } else { for one in changed { recolour(one.range) } }
    }

    // MARK: Where the caret is

    private var here: PagePlace {
        guard let text = editor.textStorage?.mutableString else { return PagePlace() }
        let selection = editor.selectedRange(), end = min(NSMaxRange(selection), text.length), start = min(selection.location, end)
        var place = PagePlace(at: start, in: text)
        // The end of a selection touches the sentence before it, not the one after.
        if end > start {
            let last = PagePlace(at: end - 1, in: text)
            place.sentence = place.sentence.lowerBound..<max(place.sentence.upperBound, last.sentence.upperBound)
            place.paragraph = place.paragraph.lowerBound..<max(place.paragraph.upperBound, last.paragraph.upperBound)
        }
        return place
    }

    // MARK: Colour

    /// The paragraph that got its colours last because it was laid out.
    private var freshlyLaidOut: Range<Int>?

    private func wasLaidOut(_ fragment: NSTextLayoutFragment, in layout: NSTextLayoutManager) {
        freshlyLaidOut = colour(fragment, in: layout)
    }

    @discardableResult
    private func colour(_ fragment: NSTextLayoutFragment, in layout: NSTextLayoutManager) -> Range<Int>? {
        guard let content = layout.textContentManager, let element = fragment.textElement?.elementRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: element.location)
        let stretch = start..<(start + content.offset(from: element.location, to: element.endLocation))
        colour(stretch, in: layout, content)
        return stretch
    }

    private func colour(_ stretch: Range<Int>, in layout: NSTextLayoutManager, _ content: NSTextContentManager) {
        guard let storage = editor.textStorage else { return }
        let start = stretch.lowerBound, end = min(storage.length, stretch.upperBound)
        guard start >= 0, start < end, let first = content.location(content.documentRange.location, offsetBy: start) else { return }
        let now = clock(), part = lightBefore == nil ? 1 : Motion.eased((now - lightSince) / Motion.light.seconds)
        let near = passages.filter { $0.range.lowerBound < end && $0.range.upperBound > start }
        let edges = (ink.edges + light.edges + (lightBefore?.edges ?? []) + near.flatMap { [$0.range.lowerBound, $0.range.upperBound] }).filter { $0 > start && $0 < end }.sorted()
        storage.enumerateAttribute(.writerRole, in: NSRange(location: start, length: end - start), options: .longestEffectiveRangeNotRequired) { value, run, _ in
            let role = (value as? Int).flatMap(Paper.Role.init) ?? .words
            var from = run.location
            for to in edges.filter({ $0 > run.location && $0 < NSMaxRange(run) }) + [NSMaxRange(run)] where to > from {
                let wetness = ink.wetness(at: from, now: now)
                var colour = paper.colour(role, light.level(at: from), wetness: wetness)
                if let lightBefore { colour = paper.colour(role, lightBefore.level(at: from), wetness: wetness).mixed(with: colour, part) }
                if let one = near.last(where: { $0.range.contains(from) }) { colour = colour.mixed(with: one.colour, one.strength) }
                if let lower = content.location(first, offsetBy: from - start), let upper = content.location(first, offsetBy: to - start),
                   let range = NSTextRange(location: lower, end: upper) {
                    layout.setRenderingAttributes([.foregroundColor: colour.colour], for: range)
                }
                from = to
            }
        }
    }

    /// Gives new colours, in one stretch or everywhere.
    ///
    /// `invalidateRenderingAttributes` only takes colours away: TextKit asks for them
    /// when it lays a paragraph out, and never again for one that is laid out already.
    private func recolour(_ range: Range<Int>?) {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager else { return }
        if let range { colour(range, in: layout, content); redraw(range, in: layout, content); return }
        colourSight()
        // While the light goes over, only what is in sight. In the end, also what has been in sight.
        if lightBefore == nil { uncoloured = 0; colourRest() }
    }

    private func colourSight() {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager, let sight = layout.textViewportLayoutController.viewportRange else { return }
        let start = content.offset(from: content.documentRange.location, to: sight.location)
        let range = start..<(start + content.offset(from: sight.location, to: sight.endLocation))
        colour(range, in: layout, content); redraw(range, in: layout, content)
    }

    /// From here on, what was laid out earlier still has older colours.
    private var uncoloured: Int?
    private var colouring: Task<Void, Never>?
    var isColouring: Bool { uncoloured != nil }

    /// In a book this takes half a second, so it is done in slices no key has to wait for.
    private func colourRest() {
        colouring?.cancel(); colouring = nil
        guard let start = uncoloured, let layout = editor.textLayoutManager, let content = layout.textContentManager,
              let place = content.location(content.documentRange.location, offsetBy: min(start, editor.textStorage?.length ?? 0)) else { uncoloured = nil; return }
        let began = ContinuousClock.now
        // At least one paragraph each time, however slow the Mac is.
        var next: Int?, isFirst = true
        layout.enumerateTextLayoutFragments(from: place, options: []) { fragment in
            guard isFirst || began.duration(to: .now) < .milliseconds(4) else {
                next = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
                return false
            }
            isFirst = false
            if fragment.state == .layoutAvailable { colour(fragment, in: layout) }
            return true
        }
        uncoloured = next
        guard next != nil else { return }
        colouring = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(8))) != nil, let self else { return }
            colourRest()
            // Somebody may have gone where the colours were still old.
            if uncoloured == nil { colourSight() }
        }
    }

    /// Each paragraph has a view of its own inside the text view, and a new colour alone draws none of them again.
    private func redraw(_ range: Range<Int>, in layout: NSTextLayoutManager, _ content: NSTextContentManager) {
        guard let start = content.location(content.documentRange.location, offsetBy: range.lowerBound) else { return }
        var area = CGRect.null
        layout.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            guard content.offset(from: start, to: fragment.rangeInElement.location) < range.count else { return false }
            area = area.union(fragment.layoutFragmentFrame)
            return true
        }
        guard !area.isNull else { return }
        area = area.offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y).insetBy(dx: -8, dy: 0)
        editor.setNeedsDisplay(area)
        func mark(_ view: NSView) {
            guard view !== caret, view.convert(view.bounds, to: editor).intersects(area) else { return }
            if view.subviews.isEmpty { view.needsDisplay = true } else { view.subviews.forEach(mark) }
        }
        editor.subviews.forEach(mark)
    }

    private func turnLight(to here: PagePlace) {
        let new = PageLight(mode, sentence: here.sentence, paragraph: here.paragraph)
        guard new != light else { return }
        if new.isSame(as: light) {
            let old = light
            light = new
            if old.edges != new.edges { show(old, new) }
            return
        }
        lightBefore = Motion.isReduced ? nil : light
        lightSince = clock()
        let old = light
        light = new
        show(old, new)
    }

    /// Draws again what one light or the other lies on.
    private func show(_ old: PageLight, _ new: PageLight) {
        guard !isWide, let before = old.near, let after = new.near else {
            // Until it is over, also if the caret moves on meanwhile.
            isWide = lightBefore != nil
            return recolour(nil)
        }
        recolour(before)
        if after != before { recolour(after) }
    }

    // MARK: Time

    /// Runs only while something dries or the light goes over.
    private func keepTime() {
        waiting?.cancel(); waiting = nil
        if let due = ink.due {
            waiting = Task { [weak self] in
                guard let pause = self.map({ max(0, due - $0.clock()) }), (try? await Task.sleep(for: .seconds(pause))) != nil, let self else { return }
                step(at: clock())
                if ink.isDrying { keepTime() }
            }
        }
        if ink.isDrying || lightBefore != nil {
            guard link == nil else { return }
            let new = editor.displayLink(target: self, selector: #selector(tick(_:)))
            new.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            new.add(to: .main, forMode: .common)
            link = new
        }
    }

    @objc private func tick(_ link: CADisplayLink) { step(at: clock()) }

    /// One step of what is changing by itself.
    func step(at now: Double) {
        let wasDrying = ink.drying.map(\.range)
        ink.passes(at: now)
        if Motion.isReduced { ink.endDrying() }
        for range in Set(wasDrying + ink.drying.map(\.range)) { recolour(range) }
        if let before = lightBefore {
            if now >= lightSince + Motion.light.seconds { lightBefore = nil }
            show(before, light)
        }
        if !ink.isDrying, lightBefore == nil { link?.invalidate(); link = nil }
    }

    func stop() { waiting?.cancel(); colouring?.cancel(); uncoloured = nil; link?.invalidate(); link = nil; endGlide(); caret.hide() }

    // MARK: Caret

    /// The line the caret stands in, and the caret, in the view.
    private var caretPlace: (line: CGRect, caret: CGRect)? {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager, let storage = editor.textStorage else { return nil }
        let marked = editor.markedRange(), place = min(editor.hasMarkedText() ? NSMaxRange(marked) : editor.selectedRange().location, storage.length)
        guard let location = content.location(content.documentRange.location, offsetBy: place) else { return nil }
        let spot = NSTextRange(location: location), origin = editor.textContainerOrigin
        layout.ensureLayout(for: spot)
        var found: (CGRect, CGFloat)?
        layout.enumerateTextSegments(in: spot, type: .standard, options: editor.selectionAffinity == .upstream ? .upstreamAffinity : []) { _, frame, baseline, _ in
            found = (frame, baseline); return false
        }
        // An empty page has no line of its own yet.
        if found == nil, let window = editor.window {
            let onScreen = editor.firstRect(forCharacterRange: NSRange(location: place, length: 0), actualRange: nil)
            if onScreen.origin.y.isFinite, onScreen != .zero {
                let rect = editor.convert(window.convertFromScreen(onScreen), from: nil).offsetBy(dx: -origin.x, dy: -origin.y)
                found = (rect, editor.font?.ascender ?? size)
            }
        }
        guard let (frame, baseline) = found else { return nil }
        let isLarge = storage.length > 0 && LineMark(NativeText.characters(of: storage.mutableString, in: Range(storage.mutableString.paragraphRange(for: NSRange(location: place, length: 0)))!)).kind == .heading(1)
        let letters = isLarge ? size * 1.35 : size, height = isLarge ? size * 1.65 : size * 1.35
        let x = min(origin.x + frame.minX, editor.columnStart + editor.column + 8), middle = origin.y + frame.minY + baseline - 0.35 * letters
        return (CGRect(x: x, y: origin.y + frame.minY, width: 0, height: frame.height), CGRect(x: x - 1.25, y: middle - height / 2, width: 2.5, height: height))
    }

    func showCaret(_ move: CaretView.Move = .stepped) { showCaret(move, at: caretPlace) }

    private func showCaret(_ move: CaretView.Move, at place: (line: CGRect, caret: CGRect)?) {
        lastCaret = editor.selectedRange().location
        guard !hidesCaret, let window = editor.window, window.isKeyWindow || alwaysShowsCaret, window.firstResponder === editor || showsBehindNight, editor.selectedRange().length == 0 || editor.hasMarkedText(),
              let place else { caret.hide(); shine(on: place); return }
        caret.isComposing = editor.hasMarkedText()
        caret.show(at: place.caret, move)
        lamp = CGPoint(x: editor.columnStart + editor.column / 2, y: place.caret.midY)
        pageMoved()
    }

    /// The light stays with its line while the page moves.
    func pageMoved() { if !glow.isHidden { glow.shine(on: glow.convert(lamp, from: editor)) } }

    /// The page itself moved, perhaps to where the colours are still old.
    func scrolled() { pageMoved(); if isColouring { colourSight() } }

    /// Seen through the keyhole, while the keys belong to what stands beside it.
    var showsBehindNight = false
    /// The caret, in the view of the text.
    var caretOnPage: CGRect? { caretPlace?.caret }

    /// For pictures of a window that isn't in front.
    var alwaysShowsCaret = false

    private func shine(on place: (line: CGRect, caret: CGRect)?) {
        guard !glow.isHidden, let place else { return }
        lamp = CGPoint(x: editor.columnStart + editor.column / 2, y: place.caret.midY)
        pageMoved()
    }

    // MARK: The writing line

    private var goal: CGFloat?

    private func follow(_ reason: WritingLine.Reason) { follow(reason, to: caretPlace) }

    private func follow(_ reason: WritingLine.Reason, to place: (line: CGRect, caret: CGRect)?) {
        guard let scroll = editor.enclosingScrollView, editor.window != nil, let place else { return }
        let visible = scroll.contentView.bounds
        let new = line.follow(caret: (place.line.minY, place.line.height), visible: (goal ?? visible.minY, visible.height), reason)
        if let new { glide(to: new, scroll) }
    }

    /// Moves the page so that a place can be read, if it can't be already.
    func bring(_ place: Int, spare: CGFloat = 90) {
        guard let scroll = editor.enclosingScrollView, let height = editor.height(of: place) else { return }
        let visible = scroll.contentView.bounds, wanted = (visible.height * 0.38).rounded()
        guard height < spare || height > visible.height - spare - 60 else { return }
        line.pause()
        if abs(height) > visible.height * 3 { editor.put(place, at: wanted) } else { glide(to: visible.minY + height - wanted, scroll) }
    }

    private func glide(to y: CGFloat, _ scroll: NSScrollView) {
        let clip = scroll.contentView, y = clip.nearest(y)
        guard abs(y - clip.bounds.minY) >= 0.5 else { return }
        let point = NSPoint(x: clip.bounds.minX, y: y)
        guard Motion.writingLine.seconds > 0, editor.window?.isVisible == true else {
            clip.setBoundsOrigin(point); scroll.reflectScrolledClipView(clip); return
        }
        goal = y
        Motion.writingLine.run({ clip.animator().setBoundsOrigin(point) }, then: { [weak self, weak scroll] in
            guard let self, let scroll, goal == y else { return }
            goal = nil
            scroll.reflectScrolledClipView(scroll.contentView)
        })
    }

    /// The next key ends any movement at its goal.
    private func endGlide() {
        guard let goal, let scroll = editor.enclosingScrollView else { return }
        self.goal = nil
        let clip = scroll.contentView
        NSAnimationContext.runAnimationGroup { $0.duration = 0; clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: goal)) }
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: goal))
        scroll.reflectScrolledClipView(clip)
    }
}

/// The sentence and the paragraph at a place of the page.
struct PagePlace {
    var sentence = 0..<0, paragraph = 0..<0
    var ending = (isFinished: false, hasSpace: false)

    init() {}

    init(at place: Int, in text: NSMutableString) {
        let range = text.paragraphRange(for: NSRange(location: min(place, text.length), length: 0)), from = range.location
        var letters = NativeText.characters(of: text, in: from..<NSMaxRange(range))
        while let last = letters.last, last == 10 || last == 13 || last == 0x2029 { letters.removeLast() }
        let sentences = Sentences.ranges(in: letters, from: LineMark(letters).length)
        paragraph = from..<NSMaxRange(range)
        if let index = Sentences.index(of: place - from, in: sentences) {
            let one = sentences[index]
            sentence = (from + one.lowerBound)..<(from + one.upperBound)
            ending = Sentences.ending(of: letters[one])
        } else { sentence = (from + letters.count)..<(from + letters.count) }
    }
}
