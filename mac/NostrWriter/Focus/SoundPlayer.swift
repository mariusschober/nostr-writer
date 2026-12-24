import AVFoundation
import WriterFoundation

/// Plays one computed sound at a time. It never opens a microphone, never
/// touches the network and never starts by itself.
@MainActor
final class SoundPlayer: ObservableObject {
    @Published private(set) var playing: Soundscape?
    @Published private(set) var isPreparing = false
    @Published private(set) var problem: String?
    @Published var volume: Double {
        didSet { defaults.set(volume, forKey: "soundVolume"); if playing != nil, !isMuted { fade(to: level, over: 0.08) } }
    }
    @Published var isMuted = false {
        didSet { if playing != nil { fade(to: isMuted ? 0 : level, over: Self.fade) } }
    }

    /// Heard while it is chosen, not yet listened to.
    var isInBackground = false { didSet { if isInBackground != oldValue, playing != nil, !isMuted { fade(to: level, over: Self.fade) } } }

    static let fade = 0.25
    private let defaults: UserDefaults
    // Made only once a sound is wanted; most writing happens in silence.
    private lazy var engine = AVAudioEngine()
    private lazy var node = AVAudioPlayerNode()
    private var buffers: [Soundscape: AVAudioPCMBuffer] = [:]
    private var starting: Task<Void, Never>?
    private var fading: Task<Void, Never>?
    private var isWired = false

    init(defaults: UserDefaults? = nil) {
        let defaults = defaults ?? ApplicationEnvironment.defaults
        self.defaults = defaults
        volume = min(max(defaults.object(forKey: "soundVolume") as? Double ?? 0.5, 0), 1)
    }

    /// Ears hear volume roughly as a square, so the middle of the slider sounds like half.
    private var level: Float { Float(volume * volume) * (isInBackground ? 0.35 : 1) }

    func play(_ sound: Soundscape) {
        guard playing != sound else { return }
        starting?.cancel()
        problem = nil
        playing = sound
        starting = Task { [weak self] in
            guard let self else { return }
            do {
                if self.isWired, self.node.isPlaying { await self.fadeOut() }
                let buffer = try await self.buffer(for: sound)
                guard !Task.isCancelled, self.playing == sound else { return }
                try self.start(buffer)
            } catch is CancellationError {
            } catch {
                // A sound that can't play must never get in the way of writing.
                self.playing = nil
                self.problem = "The sound can’t be played on this output right now."
            }
        }
    }

    /// At the goal it goes as slowly as the line does.
    func stop(over seconds: Double = SoundPlayer.fade) {
        starting?.cancel()
        guard playing != nil else { return }
        playing = nil
        starting = Task { [weak self] in
            await self?.fadeOut(over: seconds)
            guard !Task.isCancelled else { return }
            self?.halt()
        }
    }

    func toggle(_ sound: Soundscape) { if playing == sound { stop() } else { play(sound) } }

    private func start(_ buffer: AVAudioPCMBuffer) throws {
        if !isWired {
            engine.attach(node); isWired = true
            NotificationCenter.default.addObserver(self, selector: #selector(outputChanged(_:)), name: .AVAudioEngineConfigurationChange, object: engine)
        }
        engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
        node.volume = 0
        node.scheduleBuffer(buffer, at: nil, options: .loops)
        try engine.start()
        node.play()
        fade(to: isMuted ? 0 : level, over: Self.fade)
    }

    private func halt() {
        fading?.cancel()
        guard isWired else { return }
        node.stop()
        // A stopped engine uses no processor time and lets the audio device sleep.
        engine.stop()
    }

    private func fade(to target: Float, over seconds: Double) {
        fading?.cancel()
        fading = Task { [weak self] in await self?.ramp(to: target, over: seconds) }
    }

    private func fadeOut(over seconds: Double = SoundPlayer.fade) async {
        fading?.cancel()
        guard isWired else { return }
        await ramp(to: 0, over: seconds)
        node.stop()
    }

    private func ramp(to target: Float, over seconds: Double) async {
        guard isWired else { return }
        let from = node.volume, steps = max(1, Int(seconds / 0.01))
        for step in 1...steps {
            guard !Task.isCancelled else { return }
            node.volume = from + (target - from) * Float(step) / Float(steps)
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func buffer(for sound: Soundscape) async throws -> AVAudioPCMBuffer {
        if let buffer = buffers[sound] { return buffer }
        isPreparing = true
        defer { isPreparing = false }
        let work = Task.detached(priority: .userInitiated) { try sound.loop() }
        let loop = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Soundscape.sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(loop.left.count)), let channels = buffer.floatChannelData else {
            throw CocoaError(.featureUnsupported)
        }
        buffer.frameLength = buffer.frameCapacity
        loop.left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: $0.count) }
        loop.right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: $0.count) }
        // One sound at a time is enough to keep.
        buffers = [sound: buffer]
        return buffer
    }

    /// Headphones came out or the output changed. Silence is the safe answer:
    /// the sound must not burst out of the speakers of a quiet room.
    @objc private nonisolated func outputChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.playing != nil else { return }
            self.starting?.cancel()
            self.playing = nil
            self.halt()
        }
    }
}
