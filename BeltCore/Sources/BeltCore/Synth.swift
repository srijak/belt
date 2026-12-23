import Foundation

/// Renders bundled-song audio and guide tones to plain sample buffers.
public enum Synth {

    /// Count-in clicks plus a plucked chord accompaniment. No melody:
    /// the grade is for the singer, so the backing does not give it away.
    public static func backing(_ song: BundledSong, transpose: Int = 0,
                               sampleRate sr: Double) -> [Float] {
        var out = [Float](repeating: 0, count: Int(song.duration * sr))
        for (i, t) in song.countIn.enumerated() {
            click(&out, at: t, sr: sr, accent: i % song.beatsPerBar == 0)
        }
        let beat = 60 / song.bpm
        // Vamp on the first chord through the count-in. It sets the key, and
        // it lets Bleed measure real backing before anyone sings.
        var chords = song.chords
        if let c = chords.first { chords.insert((0, c.start, c.midi), at: 0) }
        for c in chords {
            var t = c.start
            var k = 0
            while t < c.end - 0.01 {
                let p = c.midi.map { $0 + transpose }
                if k == 0 {
                    pluck(&out, at: t, midi: p[0], gain: 0.20, decay: 1.1, sr: sr)
                } else {
                    for m in p.dropFirst() {
                        pluck(&out, at: t, midi: m, gain: 0.07, decay: 0.5, sr: sr)
                    }
                }
                t += beat
                k += 1
            }
        }
        // Give the first note away: singers need a starting pitch.
        if let first = song.track.notes.first, let c = song.countIn.first {
            pluck(&out, at: c, midi: first.midi + transpose, gain: 0.16, decay: 1.4, sr: sr)
        }
        limit(&out)
        return out
    }

    /// The melody as a soft sustained tone, `[from, to)` in song time.
    public static func guide(_ track: MelodyTrack, from: Double, to: Double,
                             sampleRate sr: Double) -> [Float] {
        var out = [Float](repeating: 0, count: max(0, Int((to - from) * sr)))
        for n in track.notes where n.end > from && n.start < to {
            let f = Music.freq(midi: n.midiFloat)
            let count = Int(n.duration * sr)
            let offset = Int((n.start - from) * sr)
            for i in 0..<count {
                let j = offset + i
                guard j >= 0, j < out.count else { continue }
                let t = Double(i) / sr
                let env = min(1, t / 0.025) * min(1, (n.duration - t) / 0.05)
                let ph = 2 * Double.pi * f * t
                out[j] += Float(env * (0.22 * sin(ph) + 0.09 * sin(2 * ph) + 0.05 * sin(3 * ph)))
            }
        }
        limit(&out)
        return out
    }

    /// The melody as short plucks, for when it plays from the phone's own
    /// speaker. The mic will hear some of it, so each one dies away in well
    /// under a quarter of a note: enough to follow, too brief to be graded
    /// as singing.
    public static func pluckedGuide(_ track: MelodyTrack, from: Double, to: Double,
                                    sampleRate sr: Double) -> [Float] {
        var out = [Float](repeating: 0, count: max(0, Int((to - from) * sr)))
        for n in track.notes where n.start >= from && n.start < to {
            let f = Music.freq(midi: n.midiFloat)
            let offset = Int((n.start - from) * sr)
            let length = min(0.055, n.duration * 0.16)
            for i in 0..<Int(length * sr) where offset + i < out.count {
                let t = Double(i) / sr
                let env = min(1, t / 0.003) * exp(-t / 0.022) * min(1, (length - t) / 0.008)
                let ph = 2 * Double.pi * f * t
                out[offset + i] += Float(env * (0.5 * sin(ph) + 0.3 * sin(2 * ph) + 0.15 * sin(4 * ph)))
            }
        }
        limit(&out)
        return out
    }

    private static func pluck(_ out: inout [Float], at t0: Double, midi: Int,
                              gain: Double, decay: Double, sr: Double) {
        let f = Music.freq(midi: Double(midi))
        let offset = Int(t0 * sr)
        for i in 0..<Int(decay * 2.5 * sr) {
            let j = offset + i
            guard j < out.count else { break }
            let t = Double(i) / sr
            let env = min(1, t / 0.004) * exp(-t / (decay * 0.5))
            let ph = 2 * Double.pi * f * t
            out[j] += Float(gain * env * (sin(ph) + 0.45 * exp(-t * 4) * sin(2 * ph)
                                          + 0.2 * exp(-t * 8) * sin(3 * ph)))
        }
    }

    private static func click(_ out: inout [Float], at t0: Double, sr: Double, accent: Bool) {
        let f = accent ? 1800.0 : 1300.0
        let offset = Int(t0 * sr)
        for i in 0..<Int(0.04 * sr) {
            guard offset + i < out.count else { break }
            let t = Double(i) / sr
            out[offset + i] += Float(0.35 * exp(-t * 110) * sin(2 * .pi * f * t))
        }
    }

    private static func limit(_ x: inout [Float]) {
        let peak = x.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0.85 else { return }
        let g = 0.85 / peak
        for i in x.indices { x[i] *= g }
    }
}
