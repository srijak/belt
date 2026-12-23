import Foundation
@testable import BeltCore

/// Deterministic random numbers, so scores in tests never flicker.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func gauss(_ sd: Double) -> Double {
        let u = Double.random(in: 1e-9..<1, using: &self), v = Double.random(in: 0..<1, using: &self)
        return sd * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}

/// Renders a take as audio, flaws included.
struct FakeSinger {
    var pitchError = 0.0        // cents, sd per note
    var bias = 0.0              // cents, constant
    var timingError = 0.0       // seconds, sd per note
    var lag = 0.0               // seconds, constant
    var vibrato = 0.0           // cents, half extent
    var wander = 0.0            // cents, slow random walk inside notes
    var scoop = 0.0             // cents below at onset
    var holdFraction = 1.0
    var dropRate = 0.0          // share of notes not sung
    var transpose = 0.0         // semitones
    var monotone: Double?       // sing this MIDI pitch throughout
    var random = false          // random scale-ish notes
    var drift = 0.0             // semitones over the song
    var noise = 0.002
    var seed: UInt64 = 1

    func sing(_ track: MelodyTrack, duration: Double, sampleRate sr: Double = 48_000) -> [Float] {
        var rng = SeededRandom(seed)
        var out = [Float](repeating: 0, count: Int(duration * sr))
        for i in out.indices { out[i] = Float(rng.gauss(noise)) }
        for (idx, n) in track.notes.enumerated() {
            if Double.random(in: 0..<1, using: &rng) < dropRate { continue }
            var goal = n.midiFloat + transpose + bias / 100 + rng.gauss(pitchError) / 100
            goal += drift * n.start / duration
            if let m = monotone { goal = m }
            if random { goal = Double(Int.random(in: 55...74, using: &rng)) }
            let start = n.start + lag + rng.gauss(timingError)
            let gapNext = idx + 1 < track.notes.count ? track.notes[idx + 1].start - n.start : n.duration
            let len = min(n.duration, gapNext) * holdFraction
            let count = Int(len * sr)
            var phase = Double.random(in: 0..<6, using: &rng)
            var walk = 0.0
            for i in 0..<count {
                let t = Double(i) / sr
                if i % 480 == 0 { walk = walk * 0.97 + rng.gauss(wander * 0.25) }
                let vib = vibrato * min(1, max(0, (t - 0.2) / 0.3)) * sin(2 * .pi * 5.5 * t)
                let sc = -scoop * exp(-t / 0.07)
                let m = goal + (vib + walk + sc) / 100
                let f = Music.freq(midi: m)
                phase += 2 * .pi * f / sr
                var s = 0.0
                for k in 1...10 {
                    let fk = f * Double(k)
                    if fk > 6000 { break }
                    let formant = 1 + 3 * exp(-pow((fk - 700) / 180, 2)) + 2 * exp(-pow((fk - 1150) / 200, 2))
                    s += formant / pow(Double(k), 1.3) * sin(Double(k) * phase)
                }
                let env = min(1, t / 0.03) * min(1, (len - t) / 0.04)
                let j = Int(start * sr) + i
                if j >= 0, j < out.count { out[j] += Float(0.05 * env * (s + rng.gauss(0.08))) }
            }
        }
        return out
    }

    /// Speech-like: syllables with pitch gliding around 100-190 Hz.
    static func talking(duration: Double, seed: UInt64 = 3, sampleRate sr: Double = 48_000) -> [Float] {
        var rng = SeededRandom(seed)
        var out = [Float](repeating: 0, count: Int(duration * sr))
        var t = 0.5
        while t < duration - 0.5 {
            let len = Double.random(in: 0.1...0.28, using: &rng)
            let a = Double.random(in: 44...52, using: &rng), b = a + rng.gauss(2.5)
            var ph = 0.0
            for i in 0..<Int(len * sr) {
                let x = Double(i) / (len * sr)
                let f = Music.freq(midi: a + (b - a) * x)
                ph += 2 * .pi * f / sr
                var s = 0.0
                for k in 1...12 { s += sin(Double(k) * ph) / Double(k) }
                let j = Int(t * sr) + i
                if j < out.count { out[j] += Float(0.08 * sin(.pi * x) * s) }
            }
            t += len + Double.random(in: 0.02...0.2, using: &rng)
        }
        return out
    }
}

/// Audio in, score out, in awkward buffer sizes like a real tap.
func gradeAudio(_ audio: [Float], _ track: MelodyTrack, policy: Scorer.KeyPolicy = .octaveOnly,
                trustClock: Bool = true, sampleRate: Double = 48_000,
                range: Range<Int>? = nil, bufferSize: Int = 4800) -> ScoreCard {
    Scorer(keyPolicy: policy, trustClock: trustClock)
        .grade(track: track, frames: pitchFrames(audio, sampleRate: sampleRate, bufferSize: bufferSize), range: range)
}

func pitchFrames(_ audio: [Float], sampleRate: Double = 48_000, bufferSize: Int = 4800) -> [PitchFrame] {
    let tracker = PitchTracker(sampleRate: sampleRate)
    var frames: [PitchFrame] = []
    var i = 0
    while i < audio.count {
        let n = min(bufferSize, audio.count - i)
        frames += tracker.process(Array(audio[i..<(i + n)]))
        i += n
    }
    return frames
}
