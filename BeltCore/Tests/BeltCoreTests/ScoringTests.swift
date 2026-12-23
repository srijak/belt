import XCTest
@testable import BeltCore

final class ScoringTests: XCTestCase {
    let song = SongBook.auld

    func score(_ s: FakeSinger, _ song: BundledSong? = nil, policy: Scorer.KeyPolicy = .octaveOnly,
               trustClock: Bool = true) -> ScoreCard {
        let song = song ?? self.song
        return gradeAudio(s.sing(song.track, duration: song.duration), song.track,
                          policy: policy, trustClock: trustClock)
    }

    // Ability

    func testLadderOfAbility() {
        let pro = score(.init(pitchError: 8, timingError: 0.025, vibrato: 45, wander: 6, scoop: 40)).total
        let good = score(.init(pitchError: 25, timingError: 0.045, vibrato: 20, wander: 14, scoop: 60, holdFraction: 0.93)).total
        let average = score(.init(pitchError: 60, timingError: 0.08, wander: 28, scoop: 90, holdFraction: 0.8, dropRate: 0.03)).total
        let poor = score(.init(pitchError: 260, timingError: 0.18, wander: 60, scoop: 150, holdFraction: 0.6, dropRate: 0.1)).total
        XCTAssertGreaterThan(pro, 95)
        XCTAssertTrue((82...96).contains(good), "\(good)")
        XCTAssertTrue((45...75).contains(average), "\(average)")
        XCTAssertLessThan(poor, 30)
    }

    // Cheats and non-singing

    func testNothingButSingingTheTuneScores() {
        XCTAssertEqual(score(.init(dropRate: 1)).total, 0, accuracy: 0.5)
        for s in SongBook.all {
            for m in [55.0, 57, 60, 65] {
                XCTAssertLessThan(score(.init(monotone: m), s).total, 35, "\(s.id) drone \(m)")
            }
        }
        XCTAssertLessThan(score(.init(random: true)).total, 25)
        XCTAssertLessThan(gradeAudio(FakeSinger.talking(duration: song.duration), song.track).total, 20)
        let wrong = FakeSinger().sing(SongBook.twinkle.track, duration: song.duration)
        XCTAssertLessThan(gradeAudio(wrong, song.track).total, 30)
    }

    // Things that must not cost anything

    func testOctaveIsFree() {
        let c = score(.init(transpose: -12))
        XCTAssertGreaterThan(c.total, 98)
        XCTAssertEqual(c.octaves, -1)
    }

    func testVibratoIsNotWobble() {
        let c = score(.init(vibrato: 60))
        XCTAssertGreaterThan(c.percent(.steadiness), 96)
        XCTAssertGreaterThan(c.percent(.pitch), 96)
        XCTAssertGreaterThan(c.notes.filter(\.vibrato).count, 5)
    }

    func testBluetoothLagIsFree() {
        XCTAssertGreaterThan(score(.init(lag: 0.25), trustClock: false).total, 97)
        let wired = score(.init(lag: 0.25))
        XCTAssertLessThan(wired.percent(.timing), 85, "a real drag is charged when the clock is good")
        XCTAssertEqual(wired.lag, 0.25, accuracy: 0.05)
    }

    func testAnyKeyWithoutBacking() {
        let c = score(.init(transpose: 3.4), policy: .anyKey)
        XCTAssertGreaterThan(c.total, 97)
        XCTAssertEqual(c.keyShift, 3.4, accuracy: 0.15)
    }

    func testBufferSizeAndSampleRateDoNotMatter() {
        let singer = FakeSinger(pitchError: 40, timingError: 0.05, wander: 20)
        let a48 = singer.sing(song.track, duration: song.duration)
        let base = gradeAudio(a48, song.track, bufferSize: 4800).total
        XCTAssertEqual(gradeAudio(a48, song.track, bufferSize: 333).total, base, accuracy: 0.001)
        for sr in [44_100.0, 24_000, 16_000] {
            // No random flaws here: they would differ with the sample count.
            let flat = FakeSinger(bias: -40, vibrato: 30)
            let want = score(flat).total
            let a = flat.sing(song.track, duration: song.duration, sampleRate: sr)
            XCTAssertEqual(gradeAudio(a, song.track, sampleRate: sr).total, want, accuracy: 1.5, "\(sr)")
        }
    }

    // The books balance

    func testPointsAddUp() {
        let c = score(.init(pitchError: 90, timingError: 0.1, wander: 40, holdFraction: 0.7, dropRate: 0.1))
        XCTAssertEqual(Skill.allCases.reduce(0) { $0 + c.worth($1) }, 100, accuracy: 1e-6)
        XCTAssertEqual(100 - Skill.allCases.reduce(0) { $0 + c.lost($1) }, c.total, accuracy: 1e-6)
        XCTAssertEqual(c.score(0..<song.track.notes.count), c.total, accuracy: 1e-6)
        let explained = Coach(track: song.track, card: c).findings().reduce(0) { $0 + $1.cost }
        XCTAssertLessThanOrEqual(explained, 100 - c.total + 1e-6)
    }

    // Coach

    func top(_ s: FakeSinger) -> Finding.Kind? {
        Coach(track: song.track, card: score(s)).findings().first?.kind
    }

    func testCoachNamesTheRightProblem() {
        XCTAssertEqual(top(.init(bias: -45)), .flat)
        XCTAssertEqual(top(.init(bias: 45)), .sharp)
        XCTAssertEqual(top(.init(transpose: 1)), .wrongKey)
        XCTAssertEqual(top(.init(monotone: 57)), .oneNote)
        XCTAssertEqual(top(.init(monotone: 65)), .oneNote)
        XCTAssertEqual(top(.init(dropRate: 0.4)), .missed)
        XCTAssertEqual(top(.init(dropRate: 1)), .quiet)
        XCTAssertEqual(top(.init(holdFraction: 0.6)), .shortNotes)
        XCTAssertEqual(top(.init(lag: 0.28)), .late)
        XCTAssertEqual(top(.init()), .clean)
    }

    func testCoachSpotsFlatHighNotes() {
        var t = song.track
        for i in t.notes.indices where t.notes[i].midi >= 72 { t.notes[i].midiFloat -= 0.6 }
        let audio = FakeSinger().sing(t, duration: song.duration)
        let f = Coach(track: song.track, card: gradeAudio(audio, song.track)).findings().first
        XCTAssertEqual(f?.kind, .highFlat)
        XCTAssertNotNil(f?.phrase)
    }

    func testDrillGradesOnePhrase() {
        let p = song.track.phrases()[2]
        let c = gradeAudio(FakeSinger().sing(song.track, duration: song.duration), song.track, range: p.notes)
        XCTAssertEqual(c.notes.map(\.index), Array(p.notes))
        XCTAssertGreaterThan(c.total, 98)
    }
}

final class DataTests: XCTestCase {
    func testBundledSongsAreWellFormed() {
        for s in SongBook.all {
            for (a, b) in zip(s.track.notes, s.track.notes.dropFirst()) {
                XCTAssertLessThanOrEqual(a.end, b.start + 1e-9, s.id)
            }
            // Chords cover the tune: catches a miscounted beat anywhere.
            XCTAssertGreaterThanOrEqual(s.chords.last!.end, s.track.notes.last!.end - 0.01, s.id)
            XCTAssertLessThan(s.chords.last!.start, s.track.notes.last!.end, s.id)
            for p in s.track.phrases() {
                XCTAssertFalse(s.track.notes[p.notes.upperBound - 1].lyric?.hasSuffix("-") ?? false, "\(s.id) splits a word")
                XCTAssertLessThan(p.end - p.start, 13)
            }
            XCTAssertEqual(s.track.phrases().flatMap { Array($0.notes) }, Array(s.track.notes.indices))
        }
    }

    func testShortCutEndsOnAPhrase() {
        for s in SongBook.all {
            let cut = s.track.shortCut(seconds: 12)
            XCTAssertEqual(cut.lowerBound, 0)
            XCTAssertTrue(s.track.phrases().contains { $0.notes.upperBound == cut.upperBound }, s.id)
            XCTAssertEqual(s.track.shortCut(seconds: 500).count, s.track.notes.count)
        }
    }

    func testDecodesHeldTracks() throws {
        let json = """
        {"source":"x.mp3","title":"X","hop_s":0.02322,"notes":[
          {"start":1.0,"end":1.5,"midi":60,"midi_float":60.12,"vstart":0.93,"vend":1.6},
          {"start":2.0,"end":2.5,"midi":62,"midi_float":61.9}],
         "frames":{"t":[0.0,0.023],"midi":[null,60.1],"rms":[0.0,0.4]}}
        """
        let t = try JSONDecoder().decode(MelodyTrack.self, from: Data(json.utf8))
        XCTAssertEqual(t.notes.count, 2)
        XCTAssertEqual(t.notes[0].vstart, 0.93)
        XCTAssertEqual(t.phrases().count, 2)
    }

    func testPitchTrackerAccuracy() {
        for sr in [48_000.0, 44_100] {
            for m in stride(from: 40.0, through: 82, by: 3.5) {
                let f = Music.freq(midi: m)
                let x = (0..<Int(sr)).map { i -> Float in
                    let ph = 2 * Double.pi * f * Double(i) / sr
                    let tone: Double = sin(ph) + 0.6 * sin(2 * ph) + 0.4 * sin(3 * ph)
                    return Float(0.1 * tone)
                }
                let got = pitchFrames(x, sampleRate: sr).compactMap(\.midi)
                XCTAssertGreaterThan(got.count, 85)
                for g in got.dropFirst(3) { XCTAssertEqual(g, m, accuracy: 0.05, "midi \(m) @\(sr)") }
            }
        }
    }

    func testPitchTrackerTimestamps() {
        // Silence, then a tone at exactly 0.5 s.
        let x = (0..<48_000).map { i -> Float in
            let ph: Double = 2 * Double.pi * 220 * Double(i) / 48_000
            return i < 24_000 ? 0 : Float(0.2 * sin(ph))
        }
        let first = pitchFrames(x).first { $0.midi != nil }!
        XCTAssertEqual(first.t, 0.5, accuracy: 0.03)
    }

    func testParty() {
        var p = Party(players: ["A", "B", "C"])
        XCTAssertEqual(p.upNext, 0)
        p.record(80.4); p.record(90); p.record(79.6)
        XCTAssertNil(p.upNext)
        XCTAssertEqual(p.standings.map(\.place), [1, 2, 2])
        XCTAssertEqual(p.standings.map(\.player), [1, 0, 2])
        p.nextRound()
        XCTAssertEqual(p.order, [0, 2, 1])
        p.record(100); p.record(10); p.record(10)
        XCTAssertEqual(p.standings.first?.name, "A")
    }
}

/// How much backing can leak from a speaker into the mic?
final class BleedTests: XCTestCase {
    func testLeakIsMeasuredAndMostlyHarmlessBelowTheLimit() {
        let s = SongBook.auld
        let backing = Synth.backing(s, sampleRate: 48_000)
        let voice = FakeSinger(pitchError: 25, timingError: 0.045, vibrato: 20, wander: 14, scoop: 60, holdFraction: 0.93)
            .sing(s.track, duration: s.duration)
        func rms(_ x: [Float]) -> Double { (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count)).squareRoot() }
        let clean = gradeAudio(voice, s.track).total
        for db in [-60.0, -24, -18, -12, -6, 0] {
            let g = Float(rms(voice) / rms(backing) * pow(10, db / 20))
            let frames = pitchFrames(zip(voice, backing).map { $0 + $1 * g })
            let total = Scorer().grade(track: s.track, frames: frames).total
            let alone = gradeAudio(backing.map { $0 * g }, s.track).total
            let leak = Bleed.level(frames: frames, track: s.track)!
            print(String(format: "bleed %.0f dB: measured %.0f, score %.0f, nobody singing %.0f", db, leak, total, alone))
            XCTAssertLessThan(alone, 20)
            if leak < Bleed.unreliableAbove { XCTAssertEqual(total, clean, accuracy: 12) }
            if db >= -6 { XCTAssertGreaterThan(leak, Bleed.unreliableAbove) }
        }
    }

    /// Speaker mode with the melody on and echo cancellation doing nothing.
    func testPluckedMelodyCannotScore() {
        for s in SongBook.all {
            let plucks = Synth.pluckedGuide(s.track, from: 0, to: s.duration, sampleRate: 48_000)
            let voice = FakeSinger(pitchError: 25, timingError: 0.045, vibrato: 20, wander: 14, scoop: 60, holdFraction: 0.93)
                .sing(s.track, duration: s.duration)
            let peak = voice.map(abs).max()! / plucks.map(abs).max()!
            let alone = gradeAudio(plucks.map { $0 * peak }, s.track).total
            let clean = gradeAudio(voice, s.track).total
            let mixed = gradeAudio(zip(voice, plucks).map { $0 + $1 * peak * 0.25 }, s.track).total
            let flat = FakeSinger(bias: -80).sing(s.track, duration: s.duration)
            let flatClean = gradeAudio(flat, s.track).total
            let flatMixed = gradeAudio(zip(flat, plucks).map { $0 + $1 * peak * 0.25 }, s.track).total
            print(String(format: "bleed plucks %@: silent %.0f, singer %.0f -> %.0f, flat singer %.0f -> %.0f", s.id, alone, clean, mixed, flatClean, flatMixed))
            XCTAssertLessThan(alone, 20, s.id)
            XCTAssertEqual(mixed, clean, accuracy: 6, s.id)
            XCTAssertEqual(flatMixed, flatClean, accuracy: 6, s.id)
        }
    }

    func testFastEnoughForAPhone() {
        let s = SongBook.auld
        let voice = FakeSinger().sing(s.track, duration: s.duration)
        let start = Date()
        _ = pitchFrames(voice)
        XCTAssertGreaterThan(s.duration / Date().timeIntervalSince(start), 20)
    }
}
