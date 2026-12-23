import Foundation

/// Sounds for writing, computed on this Mac. Nothing is recorded, licensed or
/// downloaded, and the café holds no real voices.
public enum Soundscape: String, CaseIterable, Codable, Sendable {
    case tick, rain, cafe, brownNoise

    public var name: String {
        switch self {
        case .tick: "Tick"
        case .rain: "Rain"
        case .cafe: "Café"
        case .brownNoise: "Brown Noise"
        }
    }

    public static let sampleRate = 44_100.0

    /// A stereo piece whose end runs into its beginning without a seam.
    public struct Loop: Sendable, Equatable {
        public var left: [Float]
        public var right: [Float]
    }

    /// The same seed always gives the same sound.
    public func loop(seed: UInt64 = 21) throws -> Loop {
        var random = Seeded(state: seed &+ UInt64(Self.allCases.firstIndex(of: self)!) &* 7919)
        let loop: Loop
        switch self {
        case .tick: loop = Self.ticking(&random)
        case .rain: loop = try Self.rain(&random)
        case .cafe: loop = try Self.cafe(&random)
        case .brownNoise: loop = try Self.brown(&random)
        }
        // Bright sounds seem louder than dark ones at the same level.
        let loudness: Double? = switch self { case .tick: nil; case .rain: 0.055; case .cafe: 0.1; case .brownNoise: 0.12 }
        return Self.finished(loop, loudness: loudness)
    }

    // MARK: - Building blocks

    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        /// Evenly spread between -1 and 1.
        mutating func noise() -> Float { Float(Int64(bitPattern: next()) >> 40) / 8_388_608 }
        mutating func between(_ low: Double, _ high: Double) -> Double { low + (high - low) * Double(next() >> 11) / 9_007_199_254_740_992 }
    }

    /// A resonant filter: lets a band around one frequency through.
    struct Band {
        private var a1: Float, a2: Float, b0: Float, x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
        init(_ frequency: Double, width: Double) {
            let w = 2 * Double.pi * frequency / sampleRate, alpha = sin(w) * sinh(log(2) / 2 * width * w / sin(w)), a0 = 1 + alpha
            b0 = Float(alpha / a0); a1 = Float(-2 * cos(w) / a0); a2 = Float((1 - alpha) / a0)
        }
        mutating func callAsFunction(_ x: Float) -> Float {
            let y = b0 * (x - x2) - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    struct LowPass {
        private let k: Float
        private var y: Float = 0
        init(_ frequency: Double) { k = Float(1 - exp(-2 * Double.pi * frequency / sampleRate)) }
        mutating func callAsFunction(_ x: Float) -> Float { y += k * (x - y); return y }
    }

    /// Fades the surplus at the end into the start. Equal power suits noise.
    private static func seamless(_ samples: [Float], length: Int) -> [Float] {
        var result = Array(samples[0..<length])
        let overlap = samples.count - length
        for index in 0..<overlap {
            let t = Float(index) / Float(overlap) * .pi / 2
            result[index] = samples[index] * sin(t) + samples[length + index] * cos(t)
        }
        return result
    }

    /// Adds a short sound that may run over the end into the beginning.
    private static func add(_ sound: [Float], to buffer: inout [Float], at start: Int, gain: Float) {
        for (index, value) in sound.enumerated() { buffer[(start + index) % buffer.count] += value * gain }
    }

    /// Removes any offset and leaves headroom. The volume control never goes above this.
    private static func finished(_ loop: Loop, loudness: Double?) -> Loop {
        var channels = [loop.left, loop.right]
        var power = 0.0, peak: Float = 0
        for index in 0..<2 {
            let mean = channels[index].reduce(0, +) / Float(channels[index].count)
            for at in channels[index].indices {
                channels[index][at] -= mean
                power += Double(channels[index][at]) * Double(channels[index][at])
                peak = max(peak, abs(channels[index][at]))
            }
        }
        let rms = (power / Double(channels[0].count * 2)).squareRoot()
        let gain = Float(min(loudness.map { $0 / max(rms, 1e-9) } ?? 1, 0.7 / Double(max(peak, 1e-9))))
        return Loop(left: channels[0].map { $0 * gain }, right: channels[1].map { $0 * gain })
    }

    // MARK: - The four sounds

    private static func brown(_ random: inout Seeded) throws -> Loop {
        let length = Int(sampleRate * 24), extra = Int(sampleRate * 2)
        func channel(_ random: inout Seeded) -> [Float] {
            // Warm-up lets the slow filter settle before the first sample is kept.
            var value: Float = 0, slow = LowPass(18)
            var result: [Float] = []; result.reserveCapacity(length + extra)
            for index in -44_100..<(length + extra) {
                value = value * 0.997 + random.noise() * 0.05
                let sample = value - slow(value)
                if index >= 0 { result.append(sample) }
            }
            return seamless(result, length: length)
        }
        let left = channel(&random)
        try Task.checkCancellation()
        return Loop(left: left, right: channel(&random))
    }

    private static func ticking(_ random: inout Seeded) -> Loop {
        // An old mantel clock: two slightly different strokes a second apart.
        let length = Int(sampleRate * 2)
        var left = [Float](repeating: 0, count: length), right = left
        for (stroke, tones) in [[2_350.0, 3_870, 6_120], [2_080.0, 3_510, 5_640]].enumerated() {
            var sound = [Float](repeating: 0, count: 4_000)
            for index in sound.indices {
                let t = Double(index) / sampleRate, attack = min(1, t / 0.0004)
                var value = 0.0
                for (number, tone) in tones.enumerated() { value += sin(2 * .pi * tone * t) * exp(-t * (170 + Double(number) * 120)) / Double(number + 1) }
                value += Double(random.noise()) * exp(-t * 900) * 0.5
                value += sin(2 * .pi * 190 * t) * exp(-t * 90) * 0.35
                sound[index] = Float(value * attack)
            }
            add(sound, to: &left, at: stroke * length / 2 + 400, gain: 0.2)
            add(sound, to: &right, at: stroke * length / 2 + 409, gain: 0.18)
        }
        // `finished` only lowers what is too loud, so a tick stays a tick.
        return Loop(left: left, right: right)
    }

    private static func rain(_ random: inout Seeded) throws -> Loop {
        let length = Int(sampleRate * 24), extra = Int(sampleRate * 2)
        func bed(_ random: inout Seeded) -> [Float] {
            var low = LowPass(420), high = LowPass(2_600), soft = LowPass(5_200), rumble = LowPass(300), swell = LowPass(0.25)
            var result: [Float] = []; result.reserveCapacity(length + extra)
            for index in -44_100..<(length + extra) {
                let noise = random.noise(), body = soft(high(noise))
                let level = 1 + swell(random.noise()) * 60
                let sample = (body - low(body)) * 0.9 * level + rumble(random.noise()) * 0.35
                if index >= 0 { result.append(sample) }
            }
            return seamless(result, length: length)
        }
        var left = bed(&random), right = bed(&random)
        try Task.checkCancellation()
        // Single drops on a window sill, near and far.
        for _ in 0..<1_500 {
            let tone = random.between(900, 4_800), decay = random.between(140, 520), near = random.between(0, 1)
            let count = Int(sampleRate * 5 / decay)
            var drop = [Float](repeating: 0, count: count)
            for index in drop.indices {
                let t = Double(index) / sampleRate
                drop[index] = Float(sin(2 * .pi * tone * (1 + 2.2 * t) * t) * exp(-t * decay) * min(1, t / 0.0005))
            }
            let gain = Float(0.02 + 0.13 * near * near * near), pan = Float(random.between(0.15, 0.85)), at = Int(random.between(0, Double(length)))
            add(drop, to: &left, at: at, gain: gain * (1 - pan).squareRoot())
            add(drop, to: &right, at: at, gain: gain * pan.squareRoot())
        }
        return Loop(left: left, right: right)
    }

    /// Voices from the next room, cups, a spoon and now and then the steam wand.
    private static func cafe(_ random: inout Seeded) throws -> Loop {
        let length = Int(sampleRate * 40)
        var left = [Float](repeating: 0, count: length), right = left
        for _ in 0..<13 {
            try Task.checkCancellation()
            let pitch = random.between(0, 1) < 0.5 ? random.between(95, 140) : random.between(165, 230)
            let pan = Float(random.between(0.1, 0.9)), gain = Float(random.between(0.5, 1))
            // People talk for a while, then listen.
            var at = Int(random.between(0, sampleRate * 3))
            while at < length {
                let phrase = speech(pitch: pitch, seconds: random.between(1.2, 4.5), &random)
                add(phrase, to: &left, at: at, gain: gain * (1 - pan).squareRoot())
                add(phrase, to: &right, at: at, gain: gain * pan.squareRoot())
                at += phrase.count + Int(random.between(0.4, 5) * sampleRate)
            }
        }
        for channel in 0..<2 {
            try Task.checkCancellation()
            let dry = channel == 0 ? left : right
            let wet = room(dry, delays: channel == 0 ? [1_557, 1_997, 2_671, 3_511] : [1_617, 2_053, 2_593, 3_697])
            var muffle = LowPass(1_700)
            // Running over the loop's end first settles the filter for a clean seam.
            for index in (length - 4_000)..<length { _ = muffle(dry[index] * 0.45 + wet[index]) }
            let mixed = (0..<length).map { muffle(dry[$0] * 0.45 + wet[$0]) }
            if channel == 0 { left = mixed } else { right = mixed }
        }
        var peak: Float = 0
        for index in 0..<length { peak = max(peak, abs(left[index])) }
        let level = 0.5 / max(peak, 1e-6)
        for index in 0..<length { left[index] *= level; right[index] *= level }

        // The air of the room itself.
        var hums = (LowPass(240), LowPass(240))
        for index in 0..<length { left[index] += hums.0(random.noise()) * 0.05; right[index] += hums.1(random.noise()) * 0.05 }
        func place(_ sound: [Float], gain: Float, _ random: inout Seeded) {
            let pan = Float(random.between(0.1, 0.9)), at = Int(random.between(0, Double(length)))
            add(sound, to: &left, at: at, gain: gain * (1 - pan).squareRoot())
            add(sound, to: &right, at: at, gain: gain * pan.squareRoot())
        }
        for _ in 0..<15 { place(china(&random), gain: Float(random.between(0.02, 0.075)), &random) }
        for _ in 0..<2 {
            // A spoon going round in a glass.
            var spoon = [Float](repeating: 0, count: Int(sampleRate * 2.4)), at = 0
            let tone = random.between(2_300, 3_100)
            while at < spoon.count - 9_000 {
                let ring = chime([tone, tone * 1.51, tone * 2.32], decay: 34, count: 9_000)
                for index in ring.indices { spoon[at + index] += ring[index] * Float(random.between(0.55, 0.6)) }
                at += Int(random.between(0.2, 0.31) * sampleRate)
            }
            place(spoon, gain: 0.03, &random)
        }
        var steam = [Float](repeating: 0, count: Int(sampleRate * 3.5)), hiss = Band(3_400, width: 1.6)
        for index in steam.indices {
            let t = Double(index) / Double(steam.count)
            steam[index] = hiss(random.noise()) * Float(pow(sin(.pi * t), 1.5))
        }
        place(steam, gain: 0.05, &random)
        return Loop(left: left, right: right)
    }

    /// Syllables without words: a voice buzz shaped by the mouth's resonances.
    private static func speech(pitch: Double, seconds: Double, _ random: inout Seeded) -> [Float] {
        let vowels: [(Double, Double, Double)] = [(730, 1_090, 2_440), (530, 1_840, 2_480), (390, 1_990, 2_550), (570, 840, 2_410), (440, 1_020, 2_240), (640, 1_190, 2_390)]
        let count = Int(seconds * sampleRate)
        var result = [Float](repeating: 0, count: count)
        var at = 0, phase = 0.0
        while at < count {
            let size = min(count - at, Int(random.between(0.11, 0.27) * sampleRate))
            let vowel = vowels[Int(random.next() % UInt64(vowels.count))], scale = pitch > 150 ? 1.15 : 1.0
            var mouth = (Band(vowel.0 * scale, width: 0.35), Band(vowel.1 * scale, width: 0.25), Band(vowel.2 * scale, width: 0.2))
            let strength = random.between(0.35, 1), bend = random.between(-0.12, 0.1), isBreath = random.between(0, 1) < 0.22
            // Sentences sink towards their end.
            let base = pitch * (1.12 - 0.24 * Double(at) / Double(count)) * random.between(0.94, 1.07)
            for index in 0..<size {
                let t = Double(index) / Double(size)
                phase += base * (1 + bend * t) / sampleRate
                if phase >= 1 { phase -= 1 }
                // A soft pulse for the voice, a little noise for the consonants.
                let buzz = Float(phase < 0.6 ? sin(.pi * phase / 0.6) * sin(.pi * phase / 0.6) - 0.3 : -0.3)
                let source = isBreath ? random.noise() * 0.25 : buzz + random.noise() * 0.03
                let shape = Float(strength * pow(sin(.pi * min(1, t * 1.02)), 0.7))
                result[at + index] = (mouth.0(source) + mouth.1(source) * 0.6 + mouth.2(source) * 0.25) * shape
            }
            at += size + (random.between(0, 1) < 0.12 ? Int(random.between(0.05, 0.2) * sampleRate) : 0)
        }
        return result
    }

    private static func chime(_ tones: [Double], decay: Double, count: Int) -> [Float] {
        (0..<count).map { index in
            let t = Double(index) / sampleRate
            var value = 0.0
            for (number, tone) in tones.enumerated() { value += sin(2 * .pi * tone * t) * exp(-t * decay * (1 + Double(number) * 0.7)) / Double(number + 1) }
            return Float(value * min(1, t / 0.0006))
        }
    }

    private static func china(_ random: inout Seeded) -> [Float] {
        let tone = random.between(1_900, 3_600)
        var result = chime([tone, tone * 1.47, tone * 2.09, tone * 2.56], decay: random.between(26, 60), count: 12_000)
        // A cup often meets its saucer twice.
        let second = Int(random.between(0.05, 0.12) * sampleRate)
        let echo = chime([tone * 1.02, tone * 1.5], decay: 60, count: result.count - second)
        for index in echo.indices { result[second + index] += echo[index] * 0.5 }
        return result
    }

    /// A plain reverberation that wraps around with the loop.
    private static func room(_ dry: [Float], delays: [Int]) -> [Float] {
        var wet = [Float](repeating: 0, count: dry.count)
        for delay in delays {
            var line = [Float](repeating: 0, count: delay), at = 0, damp = LowPass(2_600)
            for pass in 0..<2 {
                // The first pass only fills the room, so the end can echo into the beginning.
                let from = pass == 0 ? max(0, dry.count - 88_200) : 0
                for index in from..<dry.count {
                    let echo = line[at]
                    line[at] = dry[index] + damp(echo) * 0.74
                    at += 1; if at == delay { at = 0 }
                    if pass == 1 { wet[index] += echo * 0.25 }
                }
            }
        }
        return wet
    }
}
