import AppKit
import SwiftUI
import WriterFoundation

/// What one sees of a session in its window: the keyhole before it, the line
/// while it runs, the way out for who asks, and the end.
@MainActor
final class SessionController {
    private unowned let window: WriterWindowController
    private let center: FocusCenter
    private var frame: WriterFrame { window.frame }
    private var page: PageController { window.page }
    private(set) var night: KeyholeView?
    private(set) var line: BurnLine?
    private(set) var edge: EdgeHost?
    private(set) var farewell: NSView?
    private var leaving: Task<Void, Never>?, resting: Task<Void, Never>?, pausing: Task<Void, Never>?
    private var isBurningBack = false
    /// What the end will say, kept while the last sentence is finished.
    private var ending: WriterFoundation.FocusState?
    private var isLastSentence: Bool { ending != nil && farewell == nil }
    private var mouse: NSPoint?

    init(window: WriterWindowController, center: FocusCenter) { self.window = window; self.center = center }

    // MARK: Through the keyhole

    /// Asks what the session shall be. With `isDecided` it begins at once, except
    /// the very first lock: everybody has read once what it does.
    func ask(for plan: FocusPlan, title: String, isDecided: Bool = false) {
        guard night == nil else { return }
        let isFirst = !center.hasLocked
        endFarewell()
        page.look.showsBehindNight = true
        if isDecided, !(plan.isLocked && isFirst) {
            bringCaretIntoSight()
            let new = KeyholeView(nil, around: caret)
            show(new)
            Task {
                guard let problem = await begin(plan) else { return }
                closeNight(); center.show(problem, for: 8)
            }
            return
        }
        let model = KeyholeModel(plan: plan, title: title, isFirstLock: isFirst, sound: center.sound)
        model.onBegin = { [weak self] in await self?.begin($0) }
        model.onLeave = { [weak self] in self?.closeNight() }
        let new = KeyholeView(model)
        new.onPlace = { [weak self] in self?.placePage() }
        bringCaretIntoSight()
        show(new)
        NSAccessibility.post(element: new, notification: .layoutChanged)
    }

    private func show(_ new: KeyholeView) {
        night = new
        frame.night = new
        window.hideChrome()
        window.window?.makeFirstResponder(new)
        page.look.showCaret()
        placePage()
    }

    private var caret: CGPoint {
        let place = page.look.caretOnPage.map { page.editor.convert($0, to: frame.view) }
        return place.map { CGPoint(x: $0.midX - frame.pageShift.x, y: $0.midY - frame.pageShift.y) } ?? CGPoint(x: frame.view.bounds.midX, y: frame.view.bounds.height * 0.38)
    }
    private func bringCaretIntoSight() {
        let place = page.editor.selectedRange().location
        if !page.editor.isInSight(place) { page.editor.put(place, at: (frame.view.bounds.height * 0.38).rounded()) }
    }

    /// The caret stands in the keyhole, a little right of its middle.
    private func placePage() {
        guard let night, !night.isOpening else { return }
        guard !night.isNarrow, night.unit > 0 else { frame.pageShift = .zero; return }
        let now = caret
        frame.pageShift = CGPoint(x: (night.middle.x + 60 - now.x).rounded(), y: (night.middle.y + 2 * night.unit - now.y).rounded())
    }

    /// Nil once the session runs, otherwise what stands in the way.
    private func begin(_ plan: FocusPlan) async -> String? {
        let document = window.writerDocument
        guard await document.saveNow() else { return FocusCenter.unsaved }
        guard night != nil, window.writerDocument === document else { return nil }
        document.keepVersion(.begin)
        if let problem = center.begin(plan, in: window) { return problem }
        // The window has grown behind the night before it opens.
        DispatchQueue.main.async { [weak self] in self?.openNight() }
        return nil
    }

    private func openNight() {
        guard let night else { return }
        frame.view.layoutSubtreeIfNeeded()
        window.window?.makeFirstResponder(page.editor)
        night.open { [weak self] in self?.nightIsOver() }
        frame.glidePage()
    }

    private func nightIsOver() {
        frame.night = nil; night = nil
        page.look.showsBehindNight = false
        frame.stopPage()
        page.look.showCaret()
    }

    /// "Not now", or something else is wanted.
    func closeNight() {
        guard let night else { return }
        if night.isOpening { night.finish(); return }
        nightIsOver()
        window.window?.makeFirstResponder(page.editor)
        window.showChrome()
    }
    func leaveNight() { if let model = night?.leaves { model() } else { closeNight() } }

    // MARK: While it runs

    func began() {
        let new = BurnLine()
        line = new; frame.line = new
        ending = nil
    }

    func changed(_ state: WriterFoundation.FocusState) {
        switch state.phase {
        case .active:
            if isBurningBack { isBurningBack = false; line?.burn(to: state.burnt, over: Motion.writingLine.seconds) }
            line?.burn(to: state.burnt, over: state.isTimerGoal ? 0 : Motion.writingLine.seconds)
            if edge?.isPinned == true { closeEdge() }
        case .exiting:
            if !isBurningBack { isBurningBack = true; line?.burnBack(over: state.exitCountdownRemaining ?? 0) }
            showEdge(isPinned: true)
            // Return or Escape stays. Any other key goes on writing.
            if edge?.isAsking == false, let edge { edge.isAsking = true; window.window?.makeFirstResponder(edge) }
        case .interrupted: showEdge(isPinned: true)
        case .completed:
            guard ending == nil else { ending = state; return }
            ending = state
            closeEdge()
            line?.arrive { [weak self, weak line] in
                guard let self, let line, self.line === line else { return }
                frame.line = nil; self.line = nil
            }
            waitForSentence()
        default: break
        }
        frame.view.needsLayout = true
    }

    /// How far, and the way out. For who asks.
    func showEdge(isPinned: Bool = false) {
        guard center.state.phase.isRunning else { return }
        leaving?.cancel()
        if edge == nil {
            let new = EdgeHost(rootView: SessionEdge(center: center, sound: center.sound))
            new.safeAreaRegions = []
            new.onStay = { [weak self] in self?.center.cancelEnd() }
            new.onKey = { [weak self] event in
                guard let self else { return }
                window.window?.makeFirstResponder(page.editor); page.editor.keyDown(with: event)
            }
            edge = new; frame.edge = new
            window.showChrome()
        }
        edge?.isPinned = isPinned
        guard !isPinned else { return }
        leaving = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            self?.closeEdge()
        }
    }

    func closeEdge() {
        leaving?.cancel()
        guard let edge else { return }
        let hadKeys = window.window?.firstResponder === edge
        self.edge = nil; frame.edge = nil
        if hadKeys { window.window?.makeFirstResponder(page.editor) }
    }

    /// Escape, once nothing else is left to close. Returns false if there is no session.
    func escape() -> Bool {
        if farewell != nil { done(); return true }
        switch center.state.phase {
        case .exiting: center.cancelEnd()
        case .interrupted, .preparing: break
        case .active: if edge == nil { showEdge() } else { closeEdge() }
        case .completed: showFarewell()
        default: return false
        }
        return true
    }

    func typed() {
        if night?.isOpening == true { night?.finish() }
        if edge?.isPinned == false { closeEdge() }
        if farewell != nil {
            // Who simply writes on has answered.
            if pausing == nil { pausing = Task { [weak self] in guard (try? await Task.sleep(for: .seconds(10))) != nil else { return }; self?.done() } }
        } else if isLastSentence { waitForSentence() }
    }

    func mouseMoved(to place: NSPoint) {
        let moved = mouse.map { hypot(place.x - $0.x, place.y - $0.y) > 3 } ?? false
        mouse = place
        if isLastSentence, moved { showFarewell(); return }
        guard center.state.phase == .active, edge == nil, place.y < 6 else { resting?.cancel(); resting = nil; return }
        guard resting == nil else { return }
        resting = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            self?.resting = nil; self?.showEdge()
        }
    }

    // MARK: The end

    /// The goal is often reached in the middle of a sentence, and that comes first.
    private func waitForSentence() {
        pausing?.cancel()
        mouse = nil
        let caret = page.editor.selectedRange().location, before = page.text.read(max(0, caret - 40)..<caret)
        let wait = SessionPause.length(before: String(decoding: before, as: UTF16.self))
        pausing = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
            self?.showFarewell()
        }
    }

    /// The session is over by the author's own wish.
    func ended(_ state: WriterFoundation.FocusState) {
        closeEdge()
        frame.line = nil; line = nil; isBurningBack = false
        guard ending == nil else { return }
        ending = state
        showFarewell()
    }

    private func showFarewell() {
        guard let ending, farewell == nil else { return }
        pausing?.cancel(); pausing = nil
        // The last sentence was counted since then.
        let state = center.state.phase == .completed ? center.state : ending, words = state.farewell
        let view = Farewell(words: words, canGoOn: state.phase == .completed && state.isTimerGoal, onDone: { [weak self] in self?.done() }, onMore: { [weak self] in self?.goOn() })
        let host = NSHostingView.laid(view, label: "The session is over")
        farewell = host; frame.farewell = host
        page.nextLine.offers = true
        page.look.bring(page.editor.selectedRange().location, spare: host.fittingSize.height + 60)
        window.showChrome()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func done() {
        guard ending != nil else { return }
        endFarewell()
        window.window?.makeFirstResponder(page.editor)
    }

    private func goOn() {
        closeFarewell()
        began()
        window.hideChrome()
        center.afterGoal(.addTenMinutes)
        if center.state.phase != .active { center.endNow(); return }
        window.window?.makeFirstResponder(page.editor)
    }

    private func closeFarewell() {
        pausing?.cancel(); pausing = nil
        farewell = nil; frame.farewell = nil; ending = nil
        page.nextLine.offers = false
    }

    /// Whatever comes next, the end has been said and the window is as it was.
    func endFarewell() {
        guard ending != nil else { return }
        closeFarewell()
        // Ending it puts the window back as well.
        if center.state.phase == .completed { center.afterGoal(.endSession) } else { center.putBack() }
    }

    /// Nothing of a session is left. The keyhole stays if it has to say why.
    func clear() {
        leaving?.cancel(); resting?.cancel()
        closeFarewell(); closeEdge()
        frame.line = nil; line = nil; isBurningBack = false
    }
    func close() { clear(); if night != nil { leaveNight() } }
}

extension KeyholeView {
    var leaves: (() -> Void)? { isOpening ? nil : model.map { model in { model.leave() } } }
}

/// Stands where the places are, and takes the keys only while a lock is left.
final class EdgeHost: NSHostingView<SessionEdge> {
    var isPinned = false, isAsking = false
    var onStay: (() -> Void)?, onKey: ((NSEvent) -> Void)?
    override var acceptsFirstResponder: Bool { isAsking }
    override func keyDown(with event: NSEvent) {
        guard isAsking else { return super.keyDown(with: event) }
        if [36, 76, 53].contains(event.keyCode) { onStay?() } else { onKey?(event) }
    }
    override func cancelOperation(_ sender: Any?) { onStay?() }
}

struct SessionEdge: View {
    @ObservedObject var center: FocusCenter
    @ObservedObject var sound: SoundPlayer
    @State private var showsSound = false

    var body: some View {
        HStack(spacing: 18) {
            switch center.state.phase {
            case .exiting:
                let left = max(1, Int((center.state.exitCountdownRemaining ?? 0).rounded(.up)))
                said("The Mac is yours in \(left) \(left == 1 ? "second" : "seconds"). Your text stays.").monospacedDigit().accessibilityIdentifier("focus-countdown")
                WordButton("Keep writing", isStrong: true) { center.cancelEnd() }.accessibilityIdentifier("focus-cancel-end")
            case .interrupted:
                said("Paused. Nothing is locked.").accessibilityIdentifier("focus-status")
                WordButton("Go on", isStrong: true) { center.resume() }.accessibilityIdentifier("focus-continue")
                WordButton("End") { center.requestEnd() }.accessibilityIdentifier("focus-end")
            default:
                said(center.state.remaining).monospacedDigit().accessibilityIdentifier("focus-status")
                WordButton(center.isLocked ? "End early" : "End", isStrong: true) { center.requestEnd() }.accessibilityIdentifier("focus-end")
                WordButton(sound.playing.map { sound.isMuted ? "\($0.name), muted" : $0.name } ?? "Silence") { showsSound.toggle() }
                    .popover(isPresented: $showsSound, arrowEdge: .bottom) { SoundControls(sound: sound).padding(18) }.accessibilityLabel("Sound").accessibilityIdentifier("focus-sound")
            }
        }
        .frame(height: 28).fixedSize()
    }
    private func said(_ words: String) -> some View { Text(words).font(.system(size: 13 * Around.scale, weight: .medium)).foregroundStyle(Color(nsColor: WriterColor.ink)) }
}

/// The end, on the paper below the words.
struct Farewell: View {
    static let side: CGFloat = 48
    let words: String, canGoOn: Bool, onDone: () -> Void, onMore: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color(nsColor: WriterColor.line)).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(words).font(.custom("Newsreader", fixedSize: 25)).lineSpacing(3).foregroundStyle(Color(nsColor: WriterColor.ink)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("focus-farewell")
                Spacer(minLength: 12)
                WordButton("Done", isStrong: true, act: onDone).accessibilityIdentifier("focus-done")
                if canGoOn { WordButton("Ten more minutes", act: onMore).accessibilityIdentifier("focus-more") }
            }
            .padding(.top, 18).padding(.bottom, 30)
        }
        .padding(.top, 6).padding(.horizontal, Self.side)
        .background(Color(nsColor: WriterColor.paper))
    }
}
