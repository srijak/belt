import Foundation

/// A bundled song: melody, words and chords, all public domain, with a
/// backing synthesized on device. Nothing here needs a licence.
public struct BundledSong: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let credit: String
    public let difficulty: Int
    public let bpm: Double
    public let beatsPerBar: Int
    public let track: MelodyTrack
    /// Chord changes in seconds; pitches are MIDI.
    public let chords: [(start: Double, end: Double, midi: [Int])]
    /// Beat times of the one-bar count-in.
    public let countIn: [Double]
    public let duration: Double
}

public enum SongBook {
    public static let all: [BundledSong] = [
        twinkle, birthday, jingle, grace, auld, silent,
    ]

    /// `melody`: whitespace-separated `pitch/beats/syllable`. `R/beats` rests.
    /// `pickup`: beats sung before the first full bar.
    /// `chords`: one symbol per bar, starting at the first full bar.
    static func make(id: String, title: String, credit: String, difficulty: Int,
                     bpm: Double, beatsPerBar: Int, pickup: Double,
                     melody: String, chords: String) -> BundledSong {
        let beat = 60 / bpm
        // One bar of count-in; a pickup is sung inside a second bar.
        let bar = Double(beatsPerBar)
        let firstBar = pickup > 0 ? 2 * bar : bar
        var at = firstBar - pickup
        var notes: [MelodyTrack.Note] = []
        for token in melody.split(whereSeparator: \.isWhitespace) {
            let parts = token.split(separator: "/", maxSplits: 2).map(String.init)
            let beats = Double(parts[1])!
            defer { at += beats }
            guard parts[0] != "R" else { continue }
            let m = pitch(parts[0])
            let lyric = parts.count > 2 ? parts[2] : nil
            let start = at * beat
            // Release slightly early: a sung line needs room to articulate.
            let length = max(beats * beat * 0.7, beats * beat - 0.07)
            notes.append(.init(start: start, end: start + length, midi: m, lyric: lyric))
        }
        var changes: [(start: Double, end: Double, midi: [Int])] = []
        for (i, c) in chords.split(whereSeparator: \.isWhitespace).enumerated() {
            let s = (firstBar + Double(i) * bar) * beat
            // "F,C" splits a bar evenly between two chords.
            let parts = c.split(separator: ",")
            let len = bar * beat / Double(parts.count)
            for (k, p) in parts.enumerated() {
                changes.append((s + Double(k) * len, s + Double(k + 1) * len, chord(String(p))))
            }
        }
        let end = max(notes.last!.end, changes.last!.end)
        return BundledSong(
            id: id, title: title, credit: credit, difficulty: difficulty,
            bpm: bpm, beatsPerBar: beatsPerBar,
            track: MelodyTrack(title: title, artist: credit, notes: notes),
            chords: changes,
            countIn: (0..<Int(firstBar - pickup)).map { Double($0) * beat },
            duration: end + 0.8)
    }

    static func pitch(_ s: String) -> Int {
        let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][String(s.first!)]!
        var m = base
        for ch in s.dropFirst() {
            if ch == "#" { m += 1 } else if ch == "b" { m -= 1 }
            else if let o = ch.wholeNumberValue { m += (o + 1) * 12 }
        }
        return m
    }

    static func chord(_ s: String) -> [Int] {
        let minor = s.hasSuffix("m")
        let root = pitch(String(minor ? s.dropLast() : s[...]) + "3")
        let low = root > 55 ? root - 12 : root
        return [low - 12, low, low + (minor ? 3 : 4), low + 7]
    }

    static let twinkle = make(
        id: "twinkle", title: "Twinkle, Twinkle, Little Star", credit: "Traditional",
        difficulty: 1, bpm: 100, beatsPerBar: 4, pickup: 0,
        melody: """
        C4/1/Twin- C4/1/kle, G4/1/twin- G4/1/kle, A4/1/lit- A4/1/tle G4/2/star,
        F4/1/how F4/1/I E4/1/won- E4/1/der D4/1/what D4/1/you C4/2/are!
        G4/1/Up G4/1/a- F4/1/bove F4/1/the E4/1/world E4/1/so D4/2/high,
        G4/1/like G4/1/a F4/1/dia- F4/1/mond E4/1/in E4/1/the D4/2/sky.
        C4/1/Twin- C4/1/kle, G4/1/twin- G4/1/kle, A4/1/lit- A4/1/tle G4/2/star,
        F4/1/how F4/1/I E4/1/won- E4/1/der D4/1/what D4/1/you C4/2/are!
        """,
        chords: "C F,C F,C G,C C,F C,G C,F C,G C F,C F,C G,C")

    static let birthday = make(
        id: "birthday", title: "Happy Birthday", credit: "Patty & Mildred Hill",
        difficulty: 2, bpm: 96, beatsPerBar: 3, pickup: 1,
        melody: """
        C4/0.75/Hap- C4/0.25/py D4/1/birth- C4/1/day F4/1/to E4/2/you,
        C4/0.75/Hap- C4/0.25/py D4/1/birth- C4/1/day G4/1/to F4/2/you,
        C4/0.75/Hap- C4/0.25/py C5/1/birth- A4/1/day F4/1/dear E4/1/some- D4/1/one,
        Bb4/0.75/Hap- Bb4/0.25/py A4/1/birth- F4/1/day G4/1/to F4/3/you!
        """,
        chords: "F C C F F Bb F,F,C F")

    static let jingle = make(
        id: "jingle", title: "Jingle Bells", credit: "James Lord Pierpont",
        difficulty: 2, bpm: 132, beatsPerBar: 4, pickup: 0,
        melody: """
        A4/1/Jin- A4/1/gle A4/2/bells, A4/1/jin- A4/1/gle A4/2/bells,
        A4/1/jin- C5/1/gle F4/1.5/all G4/0.5/the A4/4/way!
        Bb4/1/Oh Bb4/1/what Bb4/1.5/fun Bb4/0.5/it Bb4/1/is A4/1/to A4/1/ride A4/0.5/in A4/0.5/a
        A4/1/one-- G4/1/horse G4/1/o- A4/1/pen G4/2/sleigh, C5/2/hey!
        A4/1/Jin- A4/1/gle A4/2/bells, A4/1/jin- A4/1/gle A4/2/bells,
        A4/1/jin- C5/1/gle F4/1.5/all G4/0.5/the A4/4/way!
        Bb4/1/Oh Bb4/1/what Bb4/1.5/fun Bb4/0.5/it Bb4/1/is A4/1/to A4/1/ride A4/0.5/in A4/0.5/a
        C5/1/one-- C5/1/horse Bb4/1/o- G4/1/pen F4/4/sleigh!
        """,
        chords: "F F F F Bb F G C F F F F Bb F C F")

    static let grace = make(
        id: "grace", title: "Amazing Grace", credit: "John Newton / New Britain",
        difficulty: 3, bpm: 84, beatsPerBar: 3, pickup: 1,
        melody: """
        D4/1/A- G4/2/ma- B4/0.5/zing G4/0.5/~ B4/2/grace, A4/1/how G4/2/sweet E4/1/the D4/2/sound,
        D4/1/that G4/2/saved B4/0.5/a G4/0.5/~ B4/2/wretch A4/1/like D5/5/me!
        B4/1/I D5/2/once B4/0.5/was G4/0.5/~ B4/2/lost, A4/1/but G4/2/now E4/1/am D4/2/found,
        D4/1/was G4/2/blind, B4/0.5/but G4/0.5/~ B4/2/now A4/1/I G4/5/see.
        """,
        chords: "G G C G G Em D D G G C G G D G G")

    static let auld = make(
        id: "auld", title: "Auld Lang Syne", credit: "Robert Burns / Traditional",
        difficulty: 3, bpm: 92, beatsPerBar: 4, pickup: 1,
        melody: """
        C4/1/Should F4/1.5/auld F4/0.5/ac- F4/1/quaint- A4/1/ance G4/1.5/be F4/0.5/for- G4/1/got, A4/1/and
        F4/1.5/ne- F4/0.5/ver A4/1/brought C5/1/to D5/3/mind?
        D5/1/Should C5/1.5/auld A4/0.5/ac- A4/1/quaint- F4/1/ance G4/1.5/be F4/0.5/for- G4/1/got, A4/1/and
        F4/1.5/days D4/0.5/of D4/1/auld C4/1/lang F4/3/syne?
        D5/1/For C5/1.5/auld A4/0.5/lang A4/1/syne, F4/1/my G4/1.5/dear, F4/0.5/~ G4/1/~ D5/1/for
        C5/1.5/auld A4/0.5/~ A4/1/lang C5/1/~ D5/3/syne,
        D5/1/we'll C5/1.5/take A4/0.5/a A4/1/cup F4/1/of G4/1.5/kind- F4/0.5/ness G4/1/yet, A4/1/for
        F4/1.5/auld D4/0.5/~ D4/1/lang C4/1/~ F4/3/syne.
        """,
        chords: "F C F Bb F C Bb F F C F Bb F C Bb F")

    static let silent = make(
        id: "silent", title: "Silent Night", credit: "Franz Xaver Gruber",
        difficulty: 4, bpm: 100, beatsPerBar: 3, pickup: 0,
        melody: """
        F4/1.5/Si- G4/0.5/~ F4/1/lent D4/3/night, F4/1.5/ho- G4/0.5/~ F4/1/ly D4/3/night,
        C5/2/all C5/1/is A4/3/calm, Bb4/2/all Bb4/1/is F4/3/bright.
        G4/2/Round G4/1/yon Bb4/1.5/vir- A4/0.5/~ G4/1/gin F4/1.5/mo- G4/0.5/ther F4/1/and D4/3/child,
        G4/2/ho- G4/1/ly Bb4/1.5/in- A4/0.5/fant G4/1/so F4/1.5/ten- G4/0.5/der F4/1/and D4/3/mild,
        C5/2/sleep C5/1/in Eb5/1.5/hea- C5/0.5/ven- A4/1/ly Bb4/3/peace, D5/3/~
        Bb4/1/sleep F4/1/~ D4/1/in F4/1.5/hea- Eb4/0.5/ven- C4/1/ly Bb3/3/peace.
        """,
        chords: "Bb Bb Bb Bb F F Bb Bb Eb Eb Bb Bb Eb Eb Bb Bb F F Bb Bb Bb F Bb")
}
