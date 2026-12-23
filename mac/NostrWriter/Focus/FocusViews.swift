import SwiftUI
import WriterFoundation

/// Chooses a session. Everything it will do is on this one sheet.
struct FocusSetup: View {
    private let currentWords: Int
    @State private var plan: FocusPlan
    private let onStart: (FocusPlan) -> String?
    private let onCancel: () -> Void
    @State private var problem: String?

    init(currentWords: Int, plan: FocusPlan, onStart: @escaping (FocusPlan) -> String?, onCancel: @escaping () -> Void) {
        self.currentWords = currentWords
        _plan = State(initialValue: plan)
        self.onStart = onStart
        self.onCancel = onCancel
    }

    private static let minuteChoices = [15, 25, 45, 60, 90], wordChoices = [250, 500, 1_000, 2_000]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Time to write").font(.system(.largeTitle, design: .serif, weight: .semibold))
            HStack(spacing: 12) {
                card("Locked", "Nothing but this text until you reach your goal.", "lock", isOn: plan.isLocked) { plan.isLocked = true }
                card("Gentle", "Hides everything else. Leave with Escape.", "leaf", isOn: !plan.isLocked) { plan.isLocked = false }
            }
            if plan.isLocked {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Goal", selection: $plan.isWordGoal) { Text("Minutes").tag(false); Text("New words").tag(true) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("focus-goal-kind")
                    HStack(spacing: 8) {
                        ForEach(plan.isWordGoal ? Self.wordChoices : Self.minuteChoices, id: \.self) { value in
                            Button(value.formatted()) { if plan.isWordGoal { plan.words = value } else { plan.minutes = value } }
                                .buttonStyle(ChoiceButton(isOn: value == amount.wrappedValue))
                        }
                        Spacer(minLength: 8)
                        TextField("Goal", value: amount, format: .number).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                            .frame(width: 68).accessibilityLabel(plan.isWordGoal ? "New words" : "Minutes").accessibilityIdentifier("focus-amount")
                        Stepper("Goal", value: amount, in: plan.isWordGoal ? FocusGoal.wordRange : FocusGoal.timeRange, step: plan.isWordGoal ? 50 : 5).labelsHidden()
                    }
                }
                if plan.isWordGoal {
                    Text("Counts the words you type from now on, on top of the \(currentWords.formatted()) already here.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Picker("Clipboard", selection: $plan.clipboard) {
                    if !plan.isWordGoal { Text("Works as usual").tag(ClipboardPolicy.off) }
                    Text("No text from outside").tag(ClipboardPolicy.blockExternalInsertion)
                    Text("No copy, cut or paste").tag(ClipboardPolicy.blockCopyCutAndPaste)
                }
                .fixedSize().accessibilityIdentifier("focus-clipboard")
            }
            Picker("Sound", selection: $plan.sound) {
                Text("Silence").tag(Soundscape?.none)
                ForEach(Soundscape.allCases, id: \.self) { Text($0.name).tag(Soundscape?.some($0)) }
            }
            .fixedSize().accessibilityIdentifier("focus-sound")
            if plan.isLocked {
                Text("The Dock, the menu bar, app switching and your other displays are held back until then. You can always end early: it takes ten seconds. Force Quit and restarting keep working, so this helps your resolve, it doesn't replace it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Start") { problem = onStart(checked) }.keyboardShortcut(.defaultAction).accessibilityIdentifier("focus-start")
            }
            .controlSize(.large)
        }
        .padding(28).frame(width: 520)
        .onChange(of: plan.isWordGoal) { _, isWordGoal in if isWordGoal, plan.clipboard == .off { plan.clipboard = .blockExternalInsertion } }
    }

    private var amount: Binding<Int> { plan.isWordGoal ? $plan.words : $plan.minutes }
    private var checked: FocusPlan {
        var plan = plan
        plan.minutes = min(max(plan.minutes, FocusGoal.timeRange.lowerBound), FocusGoal.timeRange.upperBound)
        plan.words = min(max(plan.words, FocusGoal.wordRange.lowerBound), FocusGoal.wordRange.upperBound)
        return plan
    }

    private func card(_ title: String, _ detail: String, _ symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: symbol).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading).padding(14).contentShape(.rect)
            .background(isOn ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04), in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(isOn ? Color.accentColor : .clear, lineWidth: 1.5) }
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct ChoiceButton: ButtonStyle {
    let isOn: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.monospacedDigit().padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(isOn ? Color.white : .primary)
            .background(isOn ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.12 : 0.06), in: .capsule)
    }
}

/// The one line above the text during a session: how far, the sound, the way out.
struct FocusBar: View {
    @ObservedObject var center: FocusCenter
    @ObservedObject var sound: SoundPlayer
    @State private var showsSound = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(center: FocusCenter, sound: SoundPlayer) { self.center = center; self.sound = sound }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 14) {
                content
            }
            .padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity)
            GeometryReader { space in
                Rectangle().fill(Color.accentColor.opacity(0.75)).frame(width: space.size.width * progress)
                    .animation(reduceMotion ? nil : .linear(duration: 0.4), value: progress)
            }
            .frame(height: 2).accessibilityHidden(true)
        }
        .frame(height: 46)
    }

    @ViewBuilder private var content: some View {
        let state = center.state
        switch state.phase {
        case .exiting:
            Text("Ending in \(Int((state.exitCountdownRemaining ?? 0).rounded(.up))) seconds").monospacedDigit().accessibilityIdentifier("focus-countdown")
            Spacer()
            Button("Keep Writing") { center.cancelEnd() }.help("Escape").accessibilityIdentifier("focus-cancel-end")
        case .interrupted:
            Text("Paused while you were away").accessibilityIdentifier("focus-status")
            Text(remaining).foregroundStyle(.secondary)
            Spacer()
            Button("End Session…") { center.requestEnd() }.accessibilityIdentifier("focus-end")
            Button("Continue") { center.resume() }.accessibilityIdentifier("focus-continue")
        case .completed:
            Text(reached).fontWeight(.medium).accessibilityIdentifier("focus-status")
            Spacer()
            if state.isTimerGoal { Button("10 More Minutes") { center.afterGoal(.addTenMinutes) } }
            Button("Continue Writing") { center.afterGoal(.continueWriting) }.accessibilityIdentifier("focus-continue-writing")
            Button("End Session") { center.afterGoal(.endSession) }.accessibilityIdentifier("focus-end")
        default:
            Text(remaining).monospacedDigit().accessibilityIdentifier("focus-status")
            if let notice = center.notice { Text(notice).foregroundStyle(.secondary).transition(.opacity).accessibilityIdentifier("focus-notice") }
            Spacer()
            Button { showsSound.toggle() } label: { Image(systemName: sound.playing == nil || sound.isMuted ? "speaker.slash" : "speaker.wave.2") }
                .buttonStyle(.borderless).help("Sound").accessibilityLabel("Sound")
                .popover(isPresented: $showsSound, arrowEdge: .bottom) { SoundControls(sound: sound).padding(18) }
            Button(state.isLocked ? "End Session Early…" : "Done") { center.requestEnd() }.accessibilityIdentifier("focus-end")
        }
    }

    private var progress: Double {
        switch center.state.goal {
        case .time(let minutes): min(1, center.state.accumulatedActiveSeconds / Double(minutes * 60))
        case .words(let target): min(1, Double(center.state.wordProgress) / Double(target))
        case nil: 0
        }
    }
    private var remaining: String {
        if center.state.isUnlockedContinuation { return "Goal reached" }
        switch center.state.goal {
        case .time(let minutes):
            let seconds = max(0, Int((Double(minutes * 60) - center.state.accumulatedActiveSeconds).rounded(.up)))
            return "\(seconds / 60):\(String(format: "%02d", seconds % 60)) left"
        case .words(let target): return "\(center.state.wordProgress.formatted()) of \(target.formatted()) new words"
        case nil: return "Focus"
        }
    }
    private var reached: String {
        switch center.state.goal {
        case .time(let minutes): "\(minutes) \(minutes == 1 ? "minute" : "minutes") of writing. Well done."
        case .words(let target): "\(target.formatted()) new words. Well done."
        case nil: "Done"
        }
    }
}

struct SoundControls: View {
    @ObservedObject var sound: SoundPlayer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Soundscape.allCases, id: \.self) { item in
                Button { sound.toggle(item) } label: {
                    HStack {
                        Image(systemName: sound.playing == item ? "pause.circle.fill" : "play.circle").foregroundStyle(sound.playing == item ? Color.accentColor : .secondary)
                        Text(item.name)
                        Spacer()
                        if sound.playing == item, sound.isPreparing { ProgressView().controlSize(.mini) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(sound.playing == item ? .isSelected : [])
            }
            HStack {
                Image(systemName: "speaker").foregroundStyle(.secondary)
                Slider(value: $sound.volume, in: 0...1).accessibilityLabel("Volume")
                Image(systemName: "speaker.wave.3").foregroundStyle(.secondary)
            }
            Toggle("Mute", isOn: $sound.isMuted)
            if let problem = sound.problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(width: 220)
    }
}
