import Foundation

public enum Skill: String, CaseIterable, Codable, Sendable {
    case pitch, timing, steadiness, hold

    public var title: String {
        switch self {
        case .pitch: return "Pitch"
        case .timing: return "Timing"
        case .steadiness: return "Steadiness"
        case .hold: return "Holding notes"
        }
    }

    /// Points available out of 100 for a song of long notes. Notes too
    /// short to judge for steadiness or hold give those points to pitch.
    var weight: Double {
        switch self {
        case .pitch: return 55
        case .timing: return 20
        case .steadiness: return 12
        case .hold: return 13
        }
    }
}

public struct NoteGrade: Codable, Equatable, Sendable {
    public enum Verdict: String, Codable, Sendable { case hit, close, off, missed }

    public let index: Int
    /// Median error in cents, + is sharp. nil when nothing was sung.
    public let cents: Double?
    /// Seconds late (+) or early (-). nil when it can't be judged, e.g.
    /// a repeated pitch sung in one breath.
    public let onset: Double?
    /// Wobble left after vibrato is averaged out, in cents.
    public let wobble: Double?
    /// Share of the note with voice in it.
    public let coverage: Double
    /// Started well below and slid up.
    public let scooped: Bool
    public let vibrato: Bool
    /// Points out of 100 this note was worth and lost, by skill.
    public let worth: [Skill: Double]
    public let lost: [Skill: Double]
    public let verdict: Verdict

    public var totalLost: Double { lost.values.reduce(0, +) }
}

public struct ScoreCard: Codable, Equatable, Sendable {
    /// 0...100, one decimal of real precision at best.
    public let total: Double
    public let notes: [NoteGrade]
    /// Lag removed before grading, seconds.
    public let lag: Double
    /// Whole octaves the singer moved the song. Free of charge.
    public let octaves: Int
    /// Key change found when singing without backing, semitones.
    public let keyShift: Double
    /// 0...1: how much of the tune's up-and-down the voice followed.
    /// A hummed drone is near 0 however many notes it happens to hit.
    public let follow: Double
    /// Set when the tune was right but in a different key from the
    /// backing: semitones away, + is high.
    public let offKey: Double?

    public func worth(_ s: Skill) -> Double { notes.reduce(0) { $0 + ($1.worth[s] ?? 0) } }
    public func lost(_ s: Skill) -> Double { notes.reduce(0) { $0 + ($1.lost[s] ?? 0) } }
    /// 0...100 within one skill.
    public func percent(_ s: Skill) -> Double {
        let w = worth(s)
        return w > 0 ? 100 * (1 - lost(s) / w) : 100
    }
    public var hits: Int { notes.filter { $0.verdict == .hit }.count }
    public var grade: Grade { Grade(total) }
    /// Score for a subset of notes, for phrases and drills.
    public func score(_ range: Range<Int>) -> Double {
        let part = notes.filter { range.contains($0.index) }
        let w = part.reduce(0) { $0 + $1.worth.values.reduce(0, +) }
        return w > 0 ? 100 * (1 - part.reduce(0) { $0 + $1.totalLost } / w) : 0
    }
}

public enum Grade: String, Codable, Sendable {
    case s = "S", a = "A", b = "B", c = "C", d = "D", f = "F"

    public init(_ score: Double) {
        switch score {
        case 93...: self = .s
        case 82..<93: self = .a
        case 70..<82: self = .b
        case 55..<70: self = .c
        case 38..<55: self = .d
        default: self = .f
        }
    }
}

public struct Scorer: Sendable {
    public enum KeyPolicy: Sendable {
        /// Backing is playing: any octave, but the key is the key.
        case octaveOnly
        /// Unaccompanied: grade the tune relative to whatever key they chose.
        case anyKey
    }

    public var keyPolicy: KeyPolicy
    /// False on Bluetooth, where reported latency can't be trusted. A
    /// constant lag is then never charged to the singer.
    public var trustClock: Bool

    static let maxLag = 0.40
    static let freeLag = 0.12
    static let longNote = 0.35
    static let grid = PitchTracker.hopSeconds

    public init(keyPolicy: KeyPolicy = .octaveOnly, trustClock: Bool = true) {
        self.keyPolicy = keyPolicy
        self.trustClock = trustClock
    }

    /// `frames` are in song time. `range` limits grading to some notes.
    public func grade(track: MelodyTrack, frames: [PitchFrame],
                      range: Range<Int>? = nil) -> ScoreCard {
        let range = range ?? 0..<track.notes.count
        guard !range.isEmpty else {
            return ScoreCard(total: 0, notes: [], lag: 0, octaves: 0, keyShift: 0,
                             follow: 0, offKey: nil)
        }
        let sung = Contour(frames, from: track.notes[range.lowerBound].start - 1,
                           to: track.notes[range.upperBound - 1].end + 1)
        let phrases = track.phrases()
            .map { ($0.notes.clamped(to: range)) }
            .filter { !$0.isEmpty }

        let fit = align(track: track, range: range, phrases: phrases, sung: sung)
        let chargedLag = trustClock ? max(0, abs(fit.lag) - Self.freeLag) * (fit.lag < 0 ? -1 : 1) : 0

        let follow = follow(track: track, phrases: phrases, sung: sung, fit: fit)

        let totalWeight = range.reduce(0.0) { $0 + Self.weight(track.notes[$1]) }
        var grades: [NoteGrade] = []
        for (p, phrase) in phrases.enumerated() {
            for i in phrase {
                grades.append(gradeNote(
                    i, track: track, sung: sung, lag: fit.lag, shift: fit.shifts[p],
                    chargedLag: chargedLag, range: range, follow: follow,
                    points: 100 * Self.weight(track.notes[i]) / totalWeight))
            }
        }
        let lost = grades.reduce(0) { $0 + $1.totalLost }
        let octave = median(fit.shifts.map { (($0 - fit.key) / 12).rounded() }) ?? 0
        let total = min(100, max(0, 100 - lost))

        var offKey: Double?
        if keyPolicy == .octaveOnly, total < 60 {
            let free = Scorer(keyPolicy: .anyKey, trustClock: trustClock)
                .grade(track: track, frames: frames, range: range)
            if free.total > total + 25, abs(free.keyShift) > 0.4 { offKey = free.keyShift }
        }
        return ScoreCard(total: total, notes: grades, lag: fit.lag,
                         octaves: Int(octave.rounded()), keyShift: fit.key,
                         follow: follow, offKey: offKey)
    }

    /// Slope of sung pitch against written pitch, mapped to 0...1.
    private func follow(track: MelodyTrack, phrases: [Range<Int>], sung: Contour, fit: Fit) -> Double {
        var xs: [Double] = [], ys: [Double] = [], raw: [Double] = []
        for (p, phrase) in phrases.enumerated() {
            for i in phrase {
                let n = track.notes[i]
                let a = n.start + fit.lag + min(0.08, n.duration * 0.25)
                let ms = sung.slice(a, n.end + fit.lag).compactMap { $0.smooth }
                guard ms.count >= 3, let m = median(ms) else { continue }
                xs.append(n.midiFloat)
                raw.append(m)
                // Fold a note only if it is the right one in another octave.
                // Folding everything would make a drone look like a tune.
                let y = m - fit.shifts[p]
                let folded = y - 12 * ((y - n.midiFloat) / 12).rounded()
                ys.append(abs(folded - n.midiFloat) < 1.2 ? folded : y)
            }
        }
        guard xs.count >= 5 else { return 1 }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var sxx = 0.0, sxy = 0.0
        for (x, y) in zip(xs, ys) { sxx += (x - mx) * (x - mx); sxy += (x - mx) * (y - my) }
        // A tune that barely moves can't be used to tell.
        guard sxx / Double(xs.count) > 0.8 else { return 1 }
        let slope = 1 - ramp(sxy / sxx, good: 0.1, bad: 0.6)
        // A drone can still luck into some slope. It can't fake movement.
        let mr = raw.reduce(0, +) / Double(raw.count)
        let srr = raw.reduce(0) { $0 + ($1 - mr) * ($1 - mr) }
        let movement = 1 - ramp((srr / sxx).squareRoot(), good: 0.15, bad: 0.5)
        return min(slope, movement)
    }

    /// Longer notes matter more, but not proportionally: a held note is
    /// not worth eight quick ones.
    static func weight(_ n: MelodyTrack.Note) -> Double {
        max(0.08, min(2, n.duration)).squareRoot()
    }

    // MARK: Alignment

    struct Fit {
        var lag: Double
        /// Semitones added to the target, per phrase: key + octave.
        var shifts: [Double]
        var key: Double
    }

    /// Finds the lag (and key, if free) that best explains the take, then
    /// the best octave for each phrase. People drop an octave for the high
    /// bit; that is a choice, not a mistake.
    func align(track: MelodyTrack, range: Range<Int>, phrases: [Range<Int>],
               sung: Contour) -> Fit {
        var target: [(t: Double, midi: Double, phrase: Int)] = []
        for (p, phrase) in phrases.enumerated() {
            for i in phrase {
                let n = track.notes[i]
                var t = n.start + min(0.06, n.duration * 0.2)
                while t < n.end { target.append((t, n.midiFloat, p)); t += 0.02 }
            }
        }

        func closeness(_ d: Double) -> Double { max(0, 1 - abs(d) / 1.0) }

        func evaluate(_ lag: Double, key: Double) -> (Double, [Double]) {
            var byPhrase = [[Double]](repeating: [], count: phrases.count)
            for x in target {
                if let m = sung.midi(at: x.t + lag) { byPhrase[x.phrase].append(m - x.midi - key) }
            }
            var total = 0.0
            var shifts: [Double] = []
            for ds in byPhrase {
                var best = (score: -1.0, oct: 0.0)
                for o in -3...3 {
                    let s = ds.reduce(0) { $0 + closeness($1 - Double(o) * 12) }
                    // Ties and near-ties go to the octave nearest home.
                    let adjusted = s * (1 - 0.01 * Double(abs(o)))
                    if adjusted > best.score { best = (adjusted, Double(o) * 12) }
                }
                total += max(0, best.score)
                shifts.append(best.oct + key)
            }
            return (total, shifts)
        }

        var keys = [0.0]
        if keyPolicy == .anyKey { keys = candidateKeys(target: target.map { ($0.t, $0.midi) }, sung: sung) }

        var best = Fit(lag: 0, shifts: [Double](repeating: 0, count: phrases.count), key: 0)
        var bestScore = -1.0
        for key in keys {
            var lag = -Self.maxLag
            while lag <= Self.maxLag + 1e-9 {
                let (s, shifts) = evaluate(lag, key: key)
                // Mild pull to zero so a flat optimum doesn't wander.
                let score = s * (1 - 0.15 * abs(lag))
                if score > bestScore {
                    bestScore = score
                    best = Fit(lag: lag, shifts: shifts, key: key)
                }
                lag += 0.02
            }
        }
        return best
    }

    /// Peaks of the sung-minus-target histogram, modulo octave.
    private func candidateKeys(target: [(Double, Double)], sung: Contour) -> [Double] {
        var bins = [Double](repeating: 0, count: 120)  // 10 cents each
        for (t, m) in target {
            guard let s = sung.midi(at: t) else { continue }
            let d = (s - m) / 12
            let b = Int((d - d.rounded(.down)) * 120) % 120
            for k in -4...4 { bins[(b + k + 120) % 120] += 1 - Double(abs(k)) / 5 }
        }
        let order = bins.indices.sorted { bins[$0] > bins[$1] }
        var out: [Double] = []
        for b in order where out.count < 5 {
            var key = (Double(b) + 0.5) / 10
            if key > 6 { key -= 12 }
            if !out.contains(where: { abs($0 - key) < 0.5 }) { out.append(key) }
        }
        return out.isEmpty ? [0] : out
    }

    // MARK: One note

    private func gradeNote(_ i: Int, track: MelodyTrack, sung: Contour, lag: Double,
                           shift: Double, chargedLag: Double, range: Range<Int>,
                           follow: Double, points: Double) -> NoteGrade {
        let n = track.notes[i]
        let goal = n.midiFloat + shift
        let long = n.duration >= Self.longNote
        let a = n.start + lag, b = n.end + lag

        // Body: skip the attack, where every singer is still arriving.
        let bodyStart = a + min(0.08, n.duration * 0.25)
        let body = sung.slice(bodyStart, b)
        let voiced = body.compactMap { $0.smooth }.map { ($0 - goal) * 100 }
        let coverage = body.isEmpty ? 0 : Double(voiced.count) / Double(body.count)
        let cents = voiced.count >= 3 ? median(voiced) : nil

        // Points per skill this note can earn.
        var worth: [Skill: Double] = [:]
        worth[.timing] = points * Skill.timing.weight / 100
        worth[.steadiness] = long ? points * Skill.steadiness.weight / 100 : 0
        worth[.hold] = long ? points * Skill.hold.weight / 100 : 0
        worth[.pitch] = points - worth[.timing]! - worth[.steadiness]! - worth[.hold]!

        // Pitch: averaged over the note, so half a note on pitch is half
        // credit. ±15 cents is free, nothing at 120 or beyond.
        var pitch = 0.0
        // Under a quarter of the note is a blip, reported as missed. It earns nothing.
        if !voiced.isEmpty, coverage >= 0.25 {
            let mean = voiced.reduce(0) { $0 + ramp(abs($1), good: 15, bad: 120) } / Double(voiced.count)
            pitch = mean * min(1, coverage / 0.6) * (0.3 + 0.7 * follow)
        }
        // Being on time, steady or sustained only counts on the right note.
        let gate = min(1, pitch / 0.6)

        // Timing.
        var onset: Double?
        var timing = 1.0
        if pitch > 0.05 {
            let prev = i > range.lowerBound ? track.notes[i - 1] : nil
            let joined = prev.map { n.start - $0.end < 0.15 && abs($0.midiFloat - n.midiFloat) < 1.5 } ?? false
            if let arrival = sung.arrival(at: goal, around: a, until: b) {
                if arrival > a - 0.28 {
                    onset = arrival - a + chargedLag
                    timing = ramp(abs(onset!), good: 0.05, bad: 0.30)
                } else if !joined {
                    onset = -0.28
                    timing = 0
                }
            }
        }

        // Steadiness and hold.
        var wobble: Double?
        var steady = 1.0, hold = 1.0
        if long {
            if voiced.count >= 12, let c = cents {
                let sd = (voiced.reduce(0) { $0 + ($1 - c) * ($1 - c) } / Double(voiced.count)).squareRoot()
                wobble = sd
                steady = ramp(sd, good: 12, bad: 70)
            }
            hold = 1 - ramp(coverage, good: 0.35, bad: 0.92)
        }

        let early = sung.slice(a - 0.05, a + 0.16).compactMap { $0.smooth }.map { ($0 - goal) * 100 }
        let scooped = long && pitch > 0.4 && early.filter { $0 < -70 && $0 > -400 }.count >= 8

        let earned: [Skill: Double] = [
            .pitch: pitch, .timing: timing * gate, .steadiness: steady * gate, .hold: hold * gate,
        ]
        var lost: [Skill: Double] = [:]
        for (s, w) in worth { lost[s] = w * (1 - (earned[s] ?? 0)) }

        let verdict: NoteGrade.Verdict
        if cents == nil || coverage < 0.25 { verdict = .missed }
        else if pitch >= 0.75 { verdict = .hit }
        else if pitch >= 0.35 { verdict = .close }
        else { verdict = .off }

        return NoteGrade(index: i, cents: cents, onset: onset, wobble: wobble,
                         coverage: coverage, scooped: scooped,
                         vibrato: long && Self.hasVibrato(sung.slice(bodyStart, b).compactMap { $0.raw }),
                         worth: worth, lost: lost, verdict: verdict)
    }

    /// 4-8 Hz oscillation of at least ±20 cents.
    static func hasVibrato(_ raw: [Double]) -> Bool {
        guard raw.count >= 45 else { return false }
        let mean = raw.reduce(0, +) / Double(raw.count)
        var power = [Double]()
        for hz in 1...12 {
            var re = 0.0, im = 0.0
            for (k, x) in raw.enumerated() {
                let ph = 2 * Double.pi * Double(hz) * Double(k) * grid
                let w = 0.5 - 0.5 * cos(2 * .pi * Double(k) / Double(raw.count - 1))
                re += (x - mean) * w * cos(ph)
                im += (x - mean) * w * sin(ph)
            }
            power.append((re * re + im * im).squareRoot() * 4 / Double(raw.count))
        }
        guard let peak = power.max(), let at = power.firstIndex(of: peak) else { return false }
        return (4...8).contains(at + 1) && peak * 100 >= 20
    }
}

/// The sung line on a fixed 10 ms grid, cleaned up for grading.
struct Contour {
    struct Point {
        var raw: Double?
        /// Averaged over one vibrato cycle, so vibrato reads as its centre.
        var smooth: Double?
    }

    let t0: Double
    private(set) var points: [Point] = []

    init(_ frames: [PitchFrame], from: Double, to: Double) {
        t0 = from
        let n = max(1, Int((to - from) / Scorer.grid) + 1)
        var raw = [Double?](repeating: nil, count: n)
        for f in frames {
            let k = Int(((f.t - from) / Scorer.grid).rounded())
            if k >= 0, k < n, let m = f.midi { raw[k] = m }
        }
        // Single-frame holes come from grid rounding, not the singer.
        for k in raw.indices.dropFirst().dropLast() where raw[k] == nil {
            if let a = raw[k - 1], let b = raw[k + 1], abs(a - b) < 1 { raw[k] = (a + b) / 2 }
        }
        // Median of 5 kills octave blips.
        var clean = raw
        for k in raw.indices where raw[k] != nil {
            let w = (max(0, k - 2)...min(n - 1, k + 2)).compactMap { raw[$0] }
            clean[k] = w.count >= 3 ? median(w) : nil
        }
        points = clean.map { Point(raw: $0, smooth: nil) }
        // ±90 ms mean, never across a jump of more than a semitone and a half.
        for k in clean.indices {
            guard let c = clean[k] else { continue }
            var sum = c, count = 1.0
            for dir in [-1, 1] {
                var j = k + dir, last = c
                while j >= 0, j < n, abs(j - k) <= 9, let x = clean[j], abs(x - last) < 1.0, abs(x - c) < 1.5 {
                    sum += x; count += 1; last = x; j += dir
                }
            }
            points[k].smooth = sum / count
        }
    }

    private func index(_ t: Double) -> Int { Int(((t - t0) / Scorer.grid).rounded()) }

    func midi(at t: Double) -> Double? {
        let k = index(t)
        return points.indices.contains(k) ? points[k].raw : nil
    }

    func slice(_ a: Double, _ b: Double) -> ArraySlice<Point> {
        let lo = max(0, min(points.count, index(a)))
        let hi = max(lo, min(points.count, index(b)))
        return points[lo..<hi]
    }

    /// When the voice settled within a semitone of `goal`, for the run
    /// that carries this note. Searches outward from the note start.
    func arrival(at goal: Double, around a: Double, until b: Double) -> Double? {
        func on(_ k: Int) -> Bool {
            guard points.indices.contains(k), let m = points[k].raw else { return false }
            return abs(m - goal) < 1.0
        }
        var k = max(0, index(a))
        let end = min(points.count - 1, index(b))
        // First sustained on-pitch moment at or after the start.
        while k <= end, !(on(k) && on(k + 1) && on(k + 2)) { k += 1 }
        guard k <= end else { return nil }
        // If already there, walk back to when it began.
        if k == max(0, index(a)) {
            var gap = 0, j = k
            while j > 0, gap < 3 {
                j -= 1
                if on(j) { k = j; gap = 0 } else { gap += 1 }
            }
        }
        return t0 + Double(k) * Scorer.grid
    }
}
