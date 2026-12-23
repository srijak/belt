import Foundation

/// The reference a performance is graded against.
/// Decodes Held's extract_melody.py / publish_track.py JSON unchanged;
/// `lyric` is an addition used by the bundled songs.
public struct MelodyTrack: Codable, Equatable, Sendable {
    public struct Note: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var midi: Int
        public var midiFloat: Double
        /// Voice-activity span (consonants, breathy tails). Display only.
        public var vstart: Double?
        public var vend: Double?
        /// Syllable. Trailing "-" joins to the next one; "~" is a slur.
        public var lyric: String?

        public var duration: Double { end - start }

        enum CodingKeys: String, CodingKey {
            case start, end, midi, vstart, vend, lyric
            case midiFloat = "midi_float"
        }

        public init(start: Double, end: Double, midi: Int, midiFloat: Double? = nil,
                    vstart: Double? = nil, vend: Double? = nil, lyric: String? = nil) {
            self.start = start
            self.end = end
            self.midi = midi
            self.midiFloat = midiFloat ?? Double(midi)
            self.vstart = vstart
            self.vend = vend
            self.lyric = lyric
        }
    }

    public var title: String?
    public var artist: String?
    public var notes: [Note]

    public init(title: String?, artist: String?, notes: [Note]) {
        self.title = title
        self.artist = artist
        self.notes = notes
    }

    public func transposed(_ semitones: Int) -> MelodyTrack {
        var t = self
        for i in t.notes.indices {
            t.notes[i].midi += semitones
            t.notes[i].midiFloat += Double(semitones)
        }
        return t
    }

    // MARK: Phrases

    /// Contiguous run of notes between breaths. The unit for octave
    /// choice, coaching and drills.
    public struct Phrase: Equatable, Identifiable, Sendable {
        public let index: Int
        public let notes: Range<Int>
        public let start: Double
        public let end: Double
        public var id: Int { index }
    }

    /// Splits at breath gaps (>= 0.35s, same threshold as Held). A run
    /// longer than `maxLength` is split again at its widest central gap,
    /// or after a long note when the line has no gaps at all.
    public func phrases(maxLength: Double = 9) -> [Phrase] {
        guard !notes.isEmpty else { return [] }
        var runs: [Range<Int>] = []
        var lo = 0
        for i in 1..<max(1, notes.count) where notes[i].start - notes[i - 1].end >= 0.35 {
            runs.append(lo..<i)
            lo = i
        }
        runs.append(lo..<notes.count)

        func split(_ r: Range<Int>) -> [Range<Int>] {
            guard r.count > 3, notes[r.upperBound - 1].end - notes[r.lowerBound].start > maxLength
            else { return [r] }
            var best = r.lowerBound + r.count / 2
            var bestScore = -1.0
            for i in (r.lowerBound + 1)..<r.upperBound {
                let gap = max(0, notes[i].start - notes[i - 1].end)
                let pos = Double(i - r.lowerBound) / Double(r.count)
                var score = (gap * 3 + notes[i - 1].duration) * (1 - abs(pos - 0.5))
                if let before = notes[i - 1].lyric {
                    if before.hasSuffix("-") || notes[i].lyric == "~" { score = 0 }
                    else if let c = lastWritten(before: i), ",.!?".contains(c) { score *= 6 }
                }
                if score > bestScore { bestScore = score; best = i }
            }
            return split(r.lowerBound..<best) + split(best..<r.upperBound)
        }

        /// Final character of the last real syllable, looking past slurs.
        func lastWritten(before i: Int) -> Character? {
            notes[..<i].last { $0.lyric != nil && $0.lyric != "~" }?.lyric?.last
        }

        return runs.flatMap(split).enumerated().map { i, r in
            Phrase(index: i, notes: r, start: notes[r.lowerBound].start,
                   end: notes[r.upperBound - 1].end)
        }
    }

    /// Words sung across a range of notes, syllables joined.
    public func words(_ range: Range<Int>) -> String? {
        var out = ""
        for n in notes[range] {
            guard let l = n.lyric, l != "~" else { continue }
            if l.hasSuffix("-") { out += l.dropLast() } else { out += l + " " }
        }
        let s = out.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }
}

/// One row of index.json in the held-tracks repo.
public struct TrackIndexEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let file: String
    public let title: String
    public let artist: String?
    public let durationS: Double
    public let noteCount: Int
    public let midiLo: Int
    public let midiHi: Int
    public let difficulty: Int?
    public let audio: String?
    public let backing: String?

    enum CodingKeys: String, CodingKey {
        case id, file, title, artist, difficulty, audio, backing
        case durationS = "duration_s"
        case noteCount = "note_count"
        case midiLo = "midi_lo"
        case midiHi = "midi_hi"
    }
}

public struct TrackIndex: Codable, Sendable {
    public let version: Int
    public let tracks: [TrackIndexEntry]
}

extension MelodyTrack {
    /// Whole phrases from the top until at least `seconds` have been sung.
    /// Leaves the song alone if little would be cut.
    public func shortCut(seconds: Double = 35) -> Range<Int> {
        let ps = phrases()
        guard let first = ps.first, let last = ps.last else { return 0..<0 }
        guard last.end - first.start > seconds * 1.4 else { return 0..<notes.count }
        let stop = ps.first { $0.end - first.start >= seconds } ?? last
        return 0..<stop.notes.upperBound
    }
}
