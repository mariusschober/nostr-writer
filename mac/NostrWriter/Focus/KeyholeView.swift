import AppKit
import Combine
import SwiftUI
import WriterFoundation

/// What is chosen before a session.
@MainActor
final class KeyholeModel: ObservableObject {
    enum Row: Int, CaseIterable { case goal, way, sound }
    @Published var plan: FocusPlan { didSet { if plan.sound != oldValue.sound { listen() }; if plan != oldValue { problem = nil } } }
    @Published var row = Row.goal
    /// Something that has to be solved first.
    @Published var problem: String?
    @Published var isBeginning = false
    let title: String, isFirstLock: Bool
    private var typed = TypedGoal()
    private let sound: SoundPlayer, before: Soundscape?
    var onBegin: ((FocusPlan) async -> String?)?
    var onLeave: (() -> Void)?

    init(plan: FocusPlan, title: String, isFirstLock: Bool, sound: SoundPlayer) {
        self.plan = plan; self.title = title; self.isFirstLock = isFirstLock; self.sound = sound; before = sound.playing
    }

    static let sounds: [Soundscape?] = [nil] + Soundscape.allCases.map { $0 }
    struct Goal: Hashable { let isWords: Bool, amount: Int; var name: String { isWords ? "\(amount.formatted()) words" : "\(amount)" } }
    static let goals = FocusPlan.minuteChoices.map { Goal(isWords: false, amount: $0) } + FocusPlan.wordChoices.map { Goal(isWords: true, amount: $0) }
    var goal: Goal { Goal(isWords: plan.isWordGoal, amount: plan.amount) }

    /// In the place of the explanation, if something stands in the way.
    var trouble: String? { problem ?? plan.problem }

    func choose(_ goal: Goal) { typed.rest(); row = .goal; plan.isWordGoal = goal.isWords; plan.amount = goal.amount }
    func turnUnit() { typed.rest(); row = .goal; plan.isWordGoal.toggle() }
    func type(_ digit: Int) { row = .goal; typed.type(digit, into: &plan) }
    func delete() { row = .goal; typed.delete(from: &plan) }
    func step(up: Bool) { typed.rest(); row = .goal; plan.step(up: up) }
    func nextRow(back: Bool = false) { typed.rest(); row = Row(rawValue: (row.rawValue + (back ? 2 : 1)) % 3)! }
    func move(_ by: Int) {
        typed.rest()
        func next<One: Equatable>(_ list: [One], _ now: One) -> One { list[min(list.count - 1, max(0, (list.firstIndex(of: now) ?? (by > 0 ? -1 : list.count)) + by))] }
        switch row {
        case .goal: choose(next(Self.goals, goal))
        case .way: plan.isLocked = next([false, true], plan.isLocked)
        case .sound: plan.sound = next(Self.sounds, plan.sound)
        }
    }

    /// A chosen sound is heard at once, quietly.
    private func listen() {
        if let wanted = plan.sound { sound.isInBackground = true; sound.play(wanted) } else { sound.stop() }
    }

    func begin() {
        guard !isBeginning, plan.isPossible, let onBegin else { return }
        isBeginning = true
        Task {
            problem = await onBegin(plan)
            isBeginning = false
        }
    }
    func leave() {
        if sound.isInBackground { sound.isInBackground = false; if let before { sound.play(before) } else { sound.stop() } }
        onLeave?()
    }
}

/// The night with a keyhole in it. Through the hole one sees the real page.
@MainActor
final class KeyholeView: NSView {
    let model: KeyholeModel?
    private let night = CALayer(), sky = CAGradientLayer(), glow = CAGradientLayer(), body = CAGradientLayer(), bodyShape = CAShapeLayer(), mask = CAShapeLayer()
    private var words: NSView?
    /// Where the hole is when no words stand beside it.
    private let caret: CGPoint?
    private(set) var middle = CGPoint.zero, unit: CGFloat = 1
    private(set) var isOpening = false
    private var done: (() -> Void)?
    /// The hole lies somewhere else now.
    var onPlace: (() -> Void)?

    /// With words beside it, or just around the caret.
    init(_ model: KeyholeModel?, around caret: CGPoint? = nil) {
        self.model = model; self.caret = caret
        super.init(frame: .zero)
        wantsLayer = true
        sky.colors = Night.sky.map(\.cgColor); sky.locations = Night.stops.map { NSNumber(value: $0) }
        glow.type = .radial; glow.startPoint = CGPoint(x: 0.5, y: 0.5); glow.endPoint = CGPoint(x: 1, y: 1)
        glow.colors = [(255, 138, 89, 0.30), (255, 138, 89, 0.13), (139, 92, 246, 0.05), (139, 92, 246, 0)].map { NSColor(srgbRed: $0.0 / 255, green: $0.1 / 255, blue: $0.2 / 255, alpha: $0.3).cgColor }
        glow.locations = [0, 0.45, 0.75, 1]
        body.colors = [Night.amber, Night.coral, Night.violet].map(\.cgColor); body.startPoint = CGPoint(x: 0.5, y: 0); body.endPoint = CGPoint(x: 0.5, y: 1)
        body.mask = bodyShape
        mask.fillRule = .evenOdd
        for one in [sky, glow, body] { night.addSublayer(one) }
        night.mask = mask
        layer?.addSublayer(night)
        if let model {
            let words = NSHostingView.laid(KeyholeWords(model: model), label: "Begin a session")
            words.sizingOptions = [.intrinsicContentSize]
            self.words = words
            addSubview(words)
        }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    /// A narrow window has no room for the page beside the words.
    var isNarrow: Bool { caret == nil && bounds.width < 1_000 }

    override func layout() {
        super.layout()
        guard !isOpening, bounds.width > 0 else { return }
        let size = bounds.size, scale = min(1, size.height / 800), left = (size.width - 1_240) / 2, top = (size.height - 800 * scale) / 2
        if let caret { middle = caret; unit = 2.6 }
        else {
            unit = 694 / 100 * scale
            let start = isNarrow ? (size.width - 62 * unit) / 2 : max(24, left + 96)
            middle = CGPoint(x: start + 31 * unit, y: top + 53 * scale + 31 * unit)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        night.frame = bounds; sky.frame = bounds
        (sky.startPoint, sky.endPoint) = Night.ends(in: size)
        let shine = 920 * unit / 6.94
        glow.bounds = CGRect(x: 0, y: 0, width: shine, height: shine); glow.position = CGPoint(x: middle.x, y: middle.y + 24 * unit)
        body.frame = CGRect(x: middle.x - 31 * unit, y: middle.y - 31 * unit, width: 62 * unit, height: 100 * unit)
        bodyShape.path = Keyhole.body(at: CGPoint(x: 31 * unit, y: 31 * unit), unit: unit)
        body.opacity = isNarrow ? 0.25 : 1
        mask.frame = bounds
        mask.path = outline(hole: isNarrow ? 0 : unit)
        CATransaction.commit()
        if let words {
            let wanted = words.fittingSize
            let x = isNarrow ? (size.width - 460) / 2 : max(middle.x + 31 * unit + 60, left + 680)
            words.frame = NSRect(x: x.rounded(), y: max(24, min(top + 128 * scale, size.height - wanted.height - 24)).rounded(), width: 460, height: wanted.height)
        }
        onPlace?()
    }

    private func outline(hole unit: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addRect(bounds.insetBy(dx: -1, dy: -1))
        path.addPath(Keyhole.hole(at: middle, unit: max(0.001, unit)))
        return path
    }

    /// The keyhole grows from its middle until the page is all there is.
    func open(then done: @escaping () -> Void) {
        guard !isOpening else { return }
        layoutSubtreeIfNeeded()
        isOpening = true
        self.done = done
        let words = words
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.isReduced ? 0 : 0.12; words?.animator().alphaValue = 0 }
        guard !Motion.isReduced, window?.isVisible == true else {
            NSAnimationContext.runAnimationGroup({ $0.duration = window?.isVisible == true ? 0.15 : 0; animator().alphaValue = 0 }, completionHandler: { [weak self] in MainActor.assumeIsolated { self?.finish() } })
            return
        }
        let far = [CGPoint.zero, CGPoint(x: bounds.maxX, y: 0), CGPoint(x: 0, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY)].map { hypot($0.x - middle.x, $0.y - middle.y) }.max() ?? 0
        let end = max(unit, (far + 8) / 28.8), growth = end / unit
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        CATransaction.setAnimationDuration(Motion.keyholeOpens.seconds); CATransaction.setAnimationTimingFunction(Motion.curve)
        let hole = CABasicAnimation(keyPath: "path")
        hole.fromValue = mask.path; hole.toValue = outline(hole: end)
        mask.add(hole, forKey: "open"); mask.path = outline(hole: end)
        // The body stays around its hole, so it grows around the same point.
        CATransaction.setDisableActions(true)
        body.anchorPoint = CGPoint(x: 0.5, y: 0.31); body.position = middle
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1; grow.toValue = growth
        body.add(grow, forKey: "open"); body.transform = CATransform3DMakeScale(growth, growth, 1)
        CATransaction.commit()
    }

    /// The first key doesn't wait for the movement.
    func finish() {
        guard let done else { return }
        self.done = nil
        done()
    }

    // MARK: Hands

    override var acceptsFirstResponder: Bool { model != nil && !isOpening }
    override func hitTest(_ point: NSPoint) -> NSView? { isOpening ? nil : super.hitTest(point) }
    override func mouseDown(with event: NSEvent) { if !isOpening { window?.makeFirstResponder(self) } }
    override func cancelOperation(_ sender: Any?) { model?.leave() }

    override func keyDown(with event: NSEvent) {
        guard let model, !isOpening else { return super.keyDown(with: event) }
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return super.keyDown(with: event) }
        if let digit = event.characters.flatMap({ $0.count == 1 ? Int($0) : nil }), (0...9).contains(digit) { return model.type(digit) }
        switch event.keyCode {
        case 36, 76: model.begin()
        case 53: model.leave()
        case 48: model.nextRow(back: event.modifierFlags.contains(.shift))
        case 51: model.delete()
        case 123: model.move(-1)
        case 124: model.move(1)
        case 125: model.step(up: false)
        case 126: model.step(up: true)
        default: break
        }
    }
}

/// Everything a session will do, in a few words.
private struct KeyholeWords: View {
    @ObservedObject var model: KeyholeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.title).font(.system(size: 15)).foregroundStyle(cream2).lineLimit(1).frame(height: 22)
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                Text(number)
                Button { model.turnUnit() } label: { Text(unit) }.buttonStyle(.plain).help(model.plan.isWordGoal ? "Minutes instead" : "Words instead").accessibilityIdentifier("focus-unit")
            }
            .font(.custom("Newsreader", fixedSize: 84)).tracking(-2.1).foregroundStyle(cream).lineLimit(1).minimumScaleFactor(0.6)
            .frame(height: 92).padding(.top, 4).accessibilityElement(children: .contain).accessibilityLabel(model.plan.title).accessibilityIdentifier("focus-goal")
            choices(.goal, KeyholeModel.goals, model.goal, \.name) { model.choose($0) }.padding(.top, 10)
            choices(.way, [false, true], model.plan.isLocked, { $0 ? "Locked" : "Gently" }) { model.row = .way; model.plan.isLocked = $0 }.padding(.top, 44)
            Text(said).font(.system(size: 15)).foregroundStyle(model.trouble == nil ? cream2 : Color(nsColor: Night.ember)).lineSpacing(4)
                .frame(maxWidth: 400, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.top, 8).accessibilityIdentifier("focus-said")
            choices(.sound, KeyholeModel.sounds, model.plan.sound, { $0?.name ?? "Silence" }) { model.row = .sound; model.plan.sound = $0 }.padding(.top, 36)
            HStack(spacing: 22) {
                Button { model.begin() } label: {
                    Text("Begin").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color(nsColor: Night.ink)).padding(.horizontal, 26).frame(height: 46)
                        .background(cream, in: .rect(cornerRadius: 10)).contentShape(.rect)
                }
                .buttonStyle(.plain).opacity(model.plan.isPossible && !model.isBeginning ? 1 : 0.5).disabled(!model.plan.isPossible || model.isBeginning).accessibilityIdentifier("focus-start")
                Button { model.leave() } label: { Text("Not now").font(.system(size: 16)).foregroundStyle(Color(nsColor: Night.quiet)).contentShape(.rect) }.buttonStyle(.plain).accessibilityIdentifier("focus-not-now")
            }
            .padding(.top, 56)
        }
        .frame(width: 460, alignment: .leading)
    }

    private var cream: Color { Color(nsColor: Night.cream) }
    private var cream2: Color { Color(nsColor: Night.cream2) }
    private var number: String { model.plan.amount.formatted() }
    private var unit: String { model.plan.isWordGoal ? model.plan.amount == 1 ? "word" : "words" : model.plan.amount == 1 ? "minute" : "minutes" }
    private var said: String {
        if let trouble = model.trouble { return trouble }
        let all = model.plan.explanation
        return model.plan.isLocked && model.isFirstLock ? all + "\nMessages from other apps can still appear. Do Not Disturb is in Control Centre." : all
    }

    private func choices<One: Hashable>(_ row: KeyholeModel.Row, _ all: [One], _ chosen: One, _ name: @escaping (One) -> String, _ choose: @escaping (One) -> Void) -> some View {
        HStack(spacing: 20) {
            ForEach(all, id: \.self) { one in
                let isChosen = one == chosen
                Button { choose(one) } label: {
                    Text(name(one)).font(.system(size: 16, weight: isChosen ? .semibold : .regular)).foregroundStyle(isChosen ? cream : Color(nsColor: Night.quiet)).lineLimit(1).fixedSize()
                        .frame(height: 26).overlay(alignment: .bottom) { Rectangle().fill(isChosen ? Color(nsColor: Night.coral) : .clear).frame(height: model.row == row ? 2.5 : 1.5).offset(y: 1.5) }.contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }
}
