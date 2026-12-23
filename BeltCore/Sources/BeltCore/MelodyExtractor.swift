import Foundation

/// Turns an isolated voice into notes to be graded against.
/// Same idea as Held's extract_melody.py: pitch track, then a Viterbi
/// decode over semitones, so wobble is absorbed and real steps are not.
public enum MelodyExtractor {
    public enum Quality: String, Codable, Sendable {
        case good
        /// Usable, but the melody is probably wrong in places.
        case shaky
        /// Not a tune: instrumental, rap, or the voice didn't separate.
        case none
    }

    public struct Result: Sendable {
        public let notes: [MelodyTrack.Note]
        public let quality: Quality
        /// Cents the recording sits away from A440.
        public let tuning: Double
    }

    /// Is there a singer at all? An instrumental leaves a trace of residue in
    /// the voice stem, 60 dB down on a real one. Sung songs sit near -10.
    public static func hasVoice(_ voice: [Float], mixLeft: [Float], mixRight: [Float]) -> Bool {
        func power(_ x: [Float]) -> Double { x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count)) }
        let mix = (power(mixLeft) + power(mixRight)) / 2
        return mix > 0 && power(voice) > mix * 0.001  // -30 dB
    }

    public static func extract(voice: [Float], sampleRate: Double,
                               progress: (Double) throws -> Void = { _ in }) throws -> Result {
        // Separation leaves residue in the gaps. Judge silence against this
        // singer's own loudness, not a fixed level.
        var levels: [Float] = []
        let block = max(1, Int(sampleRate * 0.05))
        var i = 0
        while i + block <= voice.count {
            var e: Float = 0
            for j in i..<(i + block) { e += voice[j] * voice[j] }
            levels.append((e / Float(block)).squareRoot())
            i += block
        }
        levels.sort()
        guard let loud = levels.isEmpty ? nil : levels[Int(Double(levels.count - 1) * 0.95)], loud > 1e-4
        else { return Result(notes: [], quality: .none, tuning: 0) }

        let tracker = PitchTracker(sampleRate: sampleRate, silence: loud * 0.08)
        var frames: [PitchFrame] = []
        let chunk = Int(sampleRate * 5)
        i = 0
        while i < voice.count {
            try progress(Double(i) / Double(voice.count))
            frames += tracker.process(Array(voice[i..<min(voice.count, i + chunk)]))
            i += chunk
        }
        try progress(1)
        return notes(from: frames, duration: Double(voice.count) / sampleRate)
    }

    static func notes(from frames: [PitchFrame], duration: Double) -> Result {
        let line = Contour(frames, from: 0, to: duration)
        var midi = line.points.map(\.raw)
        bridge(&midi, longest: 6)
        let hop = Scorer.grid

        let tuning = Self.tuning(midi.compactMap { $0 })
        var notes: [MelodyTrack.Note] = []
        var a = 0
        while a < midi.count {
            guard midi[a] != nil else { a += 1; continue }
            var b = a
            while b < midi.count, midi[b] != nil { b += 1 }
            let run = midi[a..<b].map { $0! }
            // Under 60 ms is a blip, not a note.
            if run.count >= 6 {
                for (range, _) in decode(run.map { $0 - tuning }) {
                    let pitch = median(Array(run[range]))!
                    notes.append(.init(start: Double(a + range.lowerBound) * hop,
                                       end: Double(a + range.upperBound) * hop,
                                       midi: Int((pitch - tuning).rounded()), midiFloat: pitch))
                }
            }
            a = b
        }
        notes = tidy(notes)
        return Result(notes: notes, quality: judge(notes, voiced: midi), tuning: tuning * 100)
    }

    /// How far the whole recording sits from concert pitch, -0.5...0.5
    /// semitones. Without this, a track 40 cents flat flickers between
    /// neighbouring notes.
    private static func tuning(_ m: [Double]) -> Double {
        var x = 0.0, y = 0.0
        for v in m { x += cos(2 * .pi * v); y += sin(2 * .pi * v) }
        guard hypot(x, y) > 0.05 * Double(max(1, m.count)) else { return 0 }
        return atan2(y, x) / (2 * .pi)
    }

    private static func bridge(_ m: inout [Double?], longest: Int) {
        var i = 0
        while i < m.count {
            guard m[i] == nil else { i += 1; continue }
            var j = i
            while j < m.count, m[j] == nil { j += 1 }
            if i > 0, j < m.count, j - i <= longest, let a = m[i - 1], let b = m[j], abs(a - b) < 7 {
                for k in i..<j { m[k] = a + (b - a) * Double(k - i + 1) / Double(j - i + 1) }
            }
            i = j
        }
    }

    /// Best path through semitone states. Costs are Held's, scaled from its
    /// 23 ms frames to our 10 ms ones. Distance is capped so one octave
    /// blip can't buy a note change.
    private static func decode(_ run: [Double]) -> [(Range<Int>, Int)] {
        let lo = Int(run.min()!.rounded(.down)) - 1, hi = Int(run.max()!.rounded(.up)) + 1
        let S = hi - lo + 1
        let perFrame = Scorer.grid / 0.0232
        func emit(_ m: Double, _ s: Int) -> Double {
            let d = max(0, abs(m - Double(lo + s)) - 0.25)
            return min(4, d * d) * perFrame
        }
        var cost = (0..<S).map { emit(run[0], $0) }
        var back: [[Int32]] = [[]]
        for t in 1..<max(1, run.count) {
            var next = cost, from = [Int32](repeating: 0, count: S)
            for s in 0..<S {
                var best = cost[s], arg = s
                for q in 0..<S where q != s {
                    let c = cost[q] + 1.6 + 0.05 * Double(abs(q - s))
                    if c < best { best = c; arg = q }
                }
                next[s] = best + emit(run[t], s)
                from[s] = Int32(arg)
            }
            cost = next
            back.append(from)
        }
        var s = cost.indices.min { cost[$0] < cost[$1] }!
        var path = [Int](repeating: 0, count: run.count)
        for t in stride(from: run.count - 1, through: 0, by: -1) {
            path[t] = s
            if t > 0 { s = Int(back[t][s]) }
        }
        var out: [(Range<Int>, Int)] = []
        var k = 0
        while k < path.count {
            var m = k
            while m < path.count, path[m] == path[k] { m += 1 }
            out.append((k..<m, lo + path[k]))
            k = m
        }
        return out
    }

    private static func tidy(_ input: [MelodyTrack.Note]) -> [MelodyTrack.Note] {
        var notes = input
        // Absorb slivers into the longer neighbour they touch. Drop loners.
        let shortest = 0.09
        while let k = notes.indices.filter({ notes[$0].duration < shortest }).min(by: { notes[$0].duration < notes[$1].duration }) {
            let before = k > 0 && notes[k].start - notes[k - 1].end < 0.05 ? k - 1 : nil
            let after = k + 1 < notes.count && notes[k + 1].start - notes[k].end < 0.05 ? k + 1 : nil
            let host = [before, after].compactMap { $0 }.max { notes[$0].duration < notes[$1].duration }
            if let h = host {
                if h < k { notes[h].end = notes[k].end } else { notes[h].start = notes[k].start }
            }
            notes.remove(at: k)
        }
        // Join a note broken by a consonant.
        var out: [MelodyTrack.Note] = []
        for n in notes {
            if let p = out.last, n.midi == p.midi, n.start - p.end <= 0.08 {
                let w = p.duration / (p.duration + n.duration)
                out[out.count - 1].midiFloat = p.midiFloat * w + n.midiFloat * (1 - w)
                out[out.count - 1].end = n.end
            } else {
                out.append(n)
            }
        }
        // Residue of a bass or a cymbal shows up as short notes nowhere near
        // the line being sung.
        return out.enumerated().filter { i, n in
            let near = out[max(0, i - 6)..<min(out.count, i + 7)].map(\.midiFloat)
            return n.duration > 0.3 || abs(n.midiFloat - median(near)!) < 13
        }.map(\.element)
    }

    private static func judge(_ notes: [MelodyTrack.Note], voiced: [Double?]) -> Quality {
        let sung = notes.reduce(0) { $0 + $1.duration }
        guard notes.count >= 8, sung >= 4 else { return .none }
        let typical = median(notes.map(\.duration))!
        let leaps = zip(notes, notes.dropFirst()).filter { abs($0.midiFloat - $1.midiFloat) > 9 && $1.start - $0.end < 0.3 }
        let leapShare = Double(leaps.count) / Double(notes.count)
        // Share of sung time spent close to the note it was assigned to.
        var near = 0, total = 0
        for n in notes {
            for k in Int(n.start / Scorer.grid)..<min(voiced.count, Int(n.end / Scorer.grid)) {
                guard let m = voiced[k] else { continue }
                total += 1
                if abs(m - n.midiFloat) < 0.6 { near += 1 }
            }
        }
        let steady = Double(near) / Double(max(1, total))
        if typical < 0.12 || steady < 0.55 || leapShare > 0.3 { return .none }
        if typical < 0.16 || steady < 0.75 || leapShare > 0.1 { return .shaky }
        return .good
    }
}
