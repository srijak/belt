import Foundation

/// Turns a score card into plain findings and one thing to work on.
public struct Finding: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case wrongKey, oneNote, quiet, missed, flat, sharp, highFlat, wrongNotes
        case late, early, scoops, shortNotes, wobble, clean
    }

    public let kind: Kind
    /// What happened, with numbers.
    public let headline: String
    /// What to do about it.
    public let advice: String
    /// Points out of 100 behind this finding.
    public let cost: Double
    /// Where it was worst.
    public let phrase: MelodyTrack.Phrase?
    public var id: String { kind.rawValue }
}

public struct Coach: Sendable {
    public let track: MelodyTrack
    public let card: ScoreCard
    public let phrases: [MelodyTrack.Phrase]

    public init(track: MelodyTrack, card: ScoreCard) {
        self.track = track
        self.card = card
        let graded = Set(card.notes.map(\.index))
        phrases = track.phrases().filter { !graded.isDisjoint(with: $0.notes) }
    }

    /// Every finding, most expensive first. Costs are kept separate by
    /// skill, so they never add up to more than the points lost.
    public func findings() -> [Finding] {
        let notes = card.notes
        guard !notes.isEmpty else { return [] }

        if notes.filter({ $0.coverage > 0.25 }).count < max(1, notes.count / 10) {
            return [Finding(kind: .quiet, headline: "Barely any singing came through.",
                            advice: "Hold the phone a hand's width from your mouth and check the level meter moves.",
                            cost: 100 - card.total, phrase: nil)]
        }
        if let k = card.offKey {
            let n = Int(abs(k).rounded())
            let size = n == 0 ? "about a quarter tone" : n == 1 ? "a semitone" : "\(n) semitones"
            return [Finding(kind: .wrongKey,
                            headline: "Right tune, wrong key: \(size) \(k > 0 ? "above" : "below") the backing.",
                            advice: "Listen for the first note in the count-in and hum it before you start. If this key doesn't suit you, change it before the next take.",
                            cost: card.lost(.pitch), phrase: phrases.first)]
        }

        var out: [Finding] = []
        func add(_ kind: Finding.Kind, _ headline: String, _ advice: String,
                 _ cost: Double, _ subset: [NoteGrade], _ skill: Skill) {
            guard cost >= 0.8 else { return }
            out.append(Finding(kind: kind, headline: headline, advice: advice, cost: cost,
                               phrase: worstPhrase(subset, skill)))
        }
        func loss(_ xs: [NoteGrade], _ s: Skill) -> Double { xs.reduce(0) { $0 + ($1.lost[s] ?? 0) } }

        // Pitch. Each note belongs to exactly one of these.
        if card.follow < 0.35 {
            add(.oneNote, "You stayed near one note while the tune moved.",
                "Drill one line. Slide up and down to each note first, then sing it properly.",
                loss(notes, .pitch), notes, .pitch)
        } else {
            let missed = notes.filter { $0.verdict == .missed }
            add(.missed, "\(missed.count) of \(notes.count) notes never came out.",
                "Usually a breath in the wrong place. Breathe before the line, not inside it.",
                missed.reduce(0) { $0 + $1.totalLost }, missed, .pitch)

            let sungNotes = notes.filter { $0.verdict != .missed }
            let wrong = sungNotes.filter { abs($0.cents ?? 0) > 120 }
            add(.wrongNotes, "\(wrong.count) \(wrong.count == 1 ? "note was" : "notes were") a different note altogether.",
                "You don't have the tune here yet. Listen to the line twice before singing it.",
                loss(wrong, .pitch), wrong, .pitch)

            let near = sungNotes.filter { abs($0.cents ?? 0) <= 120 }
            let flat = near.filter { ($0.cents ?? 0) < 0 }, sharp = near.filter { ($0.cents ?? 0) >= 0 }
            let pitches = notes.map { track.notes[$0.index].midi }.sorted()
            let top = pitches[Int(Double(pitches.count - 1) * 0.8)]
            let highFlat = flat.filter { track.notes[$0.index].midi >= top }
            let highIsStory = pitches.first! + 4 < top
                && loss(highFlat, .pitch) > 0.5 * loss(flat, .pitch)
                && (median(highFlat.compactMap(\.cents)) ?? 0) < -25
            if highIsStory {
                let c = Int(-(median(highFlat.compactMap(\.cents)) ?? 0))
                add(.highFlat, "Flat on the high notes, by about \(c) cents.",
                    "More air, not more push. Aim slightly above the note and open your jaw. If it strains, lower the key.",
                    loss(flat, .pitch), highFlat, .pitch)
            } else {
                let c = Int(-(median(flat.compactMap(\.cents)) ?? 0))
                add(.flat, "\(flat.count) notes under pitch, typically \(c) cents flat.",
                    "Keep the breath moving to the end of each note. Flat usually means the air ran down.",
                    loss(flat, .pitch), flat, .pitch)
            }
            let c = Int(median(sharp.compactMap(\.cents)) ?? 0)
            add(.sharp, "\(sharp.count) notes over pitch, typically \(c) cents sharp.",
                "You're pushing. Sing the line at half the volume and let it settle.",
                loss(sharp, .pitch), sharp, .pitch)
        }

        // Timing.
        let sungNotes = notes.filter { $0.verdict != .missed }
        let late = sungNotes.filter { ($0.onset ?? 0) > 0.05 }
        let early = sungNotes.filter { ($0.onset ?? 0) < -0.05 }
        let scooped = late.filter(\.scooped)
        let scoops = scooped.count >= 3 && scooped.count * 2 > late.count
        let lateMs = Int((median(late.compactMap(\.onset)) ?? 0) * 1000)
        if scoops {
            add(.scoops, "You slid up into \(scooped.count) notes from below.",
                "Hear the note in your head before you open your mouth, and start on it.",
                loss(late, .timing), scooped, .timing)
        } else {
            add(.late, "\(late.count) notes landed late, by about \(lateMs) ms.",
                "Breathe earlier. If the breath lands on the beat, the note lands after it.",
                loss(late, .timing), late, .timing)
        }
        let earlyMs = Int(-(median(early.compactMap(\.onset)) ?? 0) * 1000)
        add(.early, "\(early.count) notes came in early, by about \(earlyMs) ms.",
            "Tap the beat with your hand and don't sing ahead of it.",
            loss(early, .timing), early, .timing)

        let short = sungNotes.filter { ($0.lost[.hold] ?? 0) > 0 && $0.coverage < 0.92 }
        let kept = Int((median(short.map(\.coverage)) ?? 0) * 100)
        add(.shortNotes, "\(short.count) long notes let go early. You held about \(kept)% of each.",
            "Take a bigger breath before the line and spend it slowly.",
            loss(short, .hold), short, .hold)

        let shaky = sungNotes.filter { ($0.wobble ?? 0) > 25 }
        add(.wobble, "\(shaky.count) held notes drifted around the pitch.",
            "Hold a single 'ah' for five seconds and keep the trace flat. Then try the line.",
            loss(shaky, .steadiness), shaky, .steadiness)

        out.sort { $0.cost > $1.cost }
        if out.isEmpty {
            out = [Finding(kind: .clean, headline: "Nothing here worth fixing.",
                           advice: "Pick something harder.", cost: 0, phrase: nil)]
        }
        return out
    }

    /// The phrase to drill: where the biggest finding hurt most, or
    /// failing that, the phrase that lost the most points.
    public func drill() -> MelodyTrack.Phrase? {
        findings().first?.phrase ?? phrases.max { lost($0) < lost($1) }
    }

    public func lost(_ p: MelodyTrack.Phrase) -> Double {
        card.notes.filter { p.notes.contains($0.index) }.reduce(0) { $0 + $1.totalLost }
    }

    /// Worst notes for the breakdown, most expensive first.
    public func worstNotes(_ count: Int) -> [NoteGrade] {
        Array(card.notes.filter { $0.totalLost > 0.3 }.sorted { $0.totalLost > $1.totalLost }.prefix(count))
    }

    /// One line describing a single note, for the breakdown.
    public func describe(_ g: NoteGrade) -> String {
        guard g.verdict != .missed, let c = g.cents else { return "not sung" }
        let big = Skill.allCases.max { (g.lost[$0] ?? 0) < (g.lost[$1] ?? 0) } ?? .pitch
        switch big {
        case .pitch:
            let semis = abs(c) / 100
            if semis >= 1.5 { return "\(Int(semis.rounded())) semitones \(c > 0 ? "high" : "low")" }
            if abs(c) < 20 { return "wandered off pitch" }
            return "\(Int(abs(c).rounded())) cents \(c > 0 ? "sharp" : "flat")"
        case .timing:
            guard let o = g.onset else { return "off the beat" }
            return "\(Int(abs(o) * 1000)) ms \(o > 0 ? "late" : "early")"
        case .steadiness: return "unsteady"
        case .hold: return "held \(Int(g.coverage * 100))% of it"
        }
    }

    private func worstPhrase(_ subset: [NoteGrade], _ skill: Skill) -> MelodyTrack.Phrase? {
        func cost(_ p: MelodyTrack.Phrase) -> Double {
            subset.filter { p.notes.contains($0.index) }.reduce(0) { $0 + ($1.lost[skill] ?? 0) }
        }
        return phrases.max { cost($0) < cost($1) }
    }
}
