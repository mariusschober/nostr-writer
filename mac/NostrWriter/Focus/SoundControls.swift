import SwiftUI
import WriterFoundation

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
                Image(systemName: "speaker").foregroundStyle(.quiet)
                Slider(value: $sound.volume, in: 0...1).accessibilityLabel("Volume")
                Image(systemName: "speaker.wave.3").foregroundStyle(.quiet)
            }
            Toggle("Mute", isOn: $sound.isMuted)
            if let problem = sound.problem { Text(problem).font(.callout).foregroundStyle(.quiet) }
        }
        .frame(width: 220)
    }
}

/// Whether text from outside may come in during a locked session.
struct ClipboardChoice: View {
    @AppStorage(FocusCenter.clipboardKey, store: ApplicationEnvironment.defaults) private var choice = ClipboardPolicy.off.rawValue

    var body: some View {
        Picker("In a locked session", selection: $choice) {
            Text("Pasting works").tag(ClipboardPolicy.off.rawValue)
            Text("No text from outside").tag(ClipboardPolicy.blockExternalInsertion.rawValue)
            Text("No copying either").tag(ClipboardPolicy.blockCopyCutAndPaste.rawValue)
        }
        .accessibilityIdentifier("focus-clipboard")
        Text("With a goal in words, text from outside always waits.").font(.callout).foregroundStyle(.quiet)
    }
}
