import XCTest
@testable import BeltCore

final class SeparationTests: XCTestCase {
    func noise(_ n: Int, _ seed: UInt64) -> [Float] {
        var r = SeededRandom(seed)
        return (0..<n).map { _ in Float(r.gauss(0.1)) }
    }

    /// Puts chosen input planes in the vocal slot and junk in the others.
    func network(gain: Float = 1) -> Separator.Network {
        { x in
            var y = [Float](repeating: 7, count: x.count * 3)
            y += x.map { $0 * gain }
            return y
        }
    }

    func testTransformIsExact() {
        // Bin 5 of a pure tone, and the size of it.
        let N = 64
        var re = (0..<N).map { Float(cos(2 * Double.pi * 5 * Double($0) / Double(N))) }
        var im = [Float](repeating: 0, count: N)
        let original = re
        let f = FFT(size: N)
        f.run(&re, &im, inverse: false)
        XCTAssertEqual(re[5], 32, accuracy: 1e-4)
        XCTAssertEqual(re[6], 0, accuracy: 1e-4)
        f.run(&re, &im, inverse: true)
        for i in 0..<N { XCTAssertEqual(re[i], original[i], accuracy: 1e-5) }
    }

    func testSpectrumLayout() {
        // Left: cosine at bin 40. Right: sine at bin 80.
        let n = Separator.segment
        let l = (0..<n).map { Float(cos(2 * Double.pi * 40 * Double($0) / 4096)) }
        let r = (0..<n).map { Float(sin(2 * Double.pi * 80 * Double($0) / 4096)) }
        let z = Separator().forward(l, r)
        let plane = Separator.bins * Separator.frames, T = Separator.frames
        // Frame 100 starts at 100*1024 - 2048: phase zero at both bins.
        XCTAssertEqual(z[40 * T + 100], 32, accuracy: 0.05)              // N/2 / sqrt(N)
        XCTAssertEqual(z[plane + 40 * T + 100], 0, accuracy: 0.05)
        XCTAssertEqual(z[2 * plane + 80 * T + 100], 0, accuracy: 0.05)
        XCTAssertEqual(z[3 * plane + 80 * T + 100], -32, accuracy: 0.05)
    }

    func testPassThroughRebuildsTheInput() throws {
        for n in [30_000, Separator.segment, Separator.segment + 5000, 1_300_000] {
            let l = noise(n, 1), r = noise(n, 2)
            let out = try Separator().vocals(left: l, right: r, network: network())
            var worst: Float = 0
            for i in 0..<n { worst = max(worst, abs(out.left[i] - l[i]), abs(out.right[i] - r[i])) }
            XCTAssertLessThan(worst, 0.002, "\(n) samples")
        }
    }

    func testCancelAndBadModel() {
        struct Stop: Error {}
        let x = noise(50_000, 1)
        XCTAssertThrowsError(try Separator().vocals(left: x, right: x, network: network(), progress: { _ in throw Stop() }))
        XCTAssertThrowsError(try Separator().vocals(left: x, right: x, network: { _ in [1, 2, 3] }))
    }
}

final class ExtractorTests: XCTestCase {
    let original = FakeSinger(pitchError: 10, timingError: 0.02, vibrato: 45, wander: 8, scoop: 60, noise: 0.0002, seed: 9)

    func extract(_ s: BundledSong, _ singer: FakeSinger? = nil, bleed: Double? = nil) -> MelodyExtractor.Result {
        var v = (singer ?? original).sing(s.track, duration: s.duration, sampleRate: 44_100)
        if let db = bleed {
            let b = Synth.backing(s, sampleRate: 44_100)
            func rms(_ x: [Float]) -> Double { (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count)).squareRoot() }
            let g = Float(rms(v) / rms(b) * pow(10, db / 20))
            for i in v.indices where i < b.count { v[i] += b[i] * g }
        }
        return try! MelodyExtractor.extract(voice: v, sampleRate: 44_100)
    }

    /// Share of true sung time where the extracted melody has the right note.
    func overlap(_ got: [MelodyTrack.Note], _ truth: MelodyTrack) -> Double {
        var hit = 0, all = 0
        for n in truth.notes {
            var t = n.start + 0.04
            while t < n.end - 0.02 {
                all += 1
                if let g = got.first(where: { $0.start <= t && t < $0.end }), abs(g.midiFloat - n.midiFloat) < 0.6 { hit += 1 }
                t += 0.01
            }
        }
        return Double(hit) / Double(all)
    }

    func testFindsTheTune() {
        for s in SongBook.all {
            for bleed in [nil, -25.0, -18] {
                let r = extract(s, bleed: bleed)
                let o = overlap(r.notes, s.track)
                print("extract \(s.id) bleed \(bleed.map { "\($0)" } ?? "none"): \(Int(o * 100))% right, \(r.notes.count) notes of \(s.track.notes.count), \(r.quality)")
                XCTAssertGreaterThan(o, 0.88, "\(s.id) \(String(describing: bleed))")
                XCTAssertEqual(r.quality, .good, "\(s.id) \(String(describing: bleed))")
            }
        }
    }

    /// The test that counts: does an imported song grade people the same as
    /// the sheet music would?
    func testImportedSongGradesLikeTheRealOne() {
        let singers: [(String, FakeSinger)] = [
            ("pro", .init(pitchError: 8, timingError: 0.025, vibrato: 45, wander: 6, scoop: 40)),
            ("good", .init(pitchError: 25, timingError: 0.045, vibrato: 20, wander: 14, scoop: 60, holdFraction: 0.93)),
            ("average", .init(pitchError: 60, timingError: 0.08, wander: 28, scoop: 90, holdFraction: 0.8, dropRate: 0.03)),
            ("can't sing", .init(pitchError: 260, timingError: 0.18, wander: 60, scoop: 150, holdFraction: 0.6, dropRate: 0.1)),
            ("one note", .init(monotone: 57)),
        ]
        for s in [SongBook.grace, SongBook.auld, SongBook.jingle] {
            let track = MelodyTrack(title: nil, artist: nil, notes: extract(s, bleed: -22).notes)
            for (name, singer) in singers {
                let audio = singer.sing(s.track, duration: s.duration)
                let real = gradeAudio(audio, s.track).total, ours = gradeAudio(audio, track).total
                print("import \(s.id) \(name): sheet \(Int(real)) imported \(Int(ours))")
                if real < 30 { XCTAssertLessThan(ours, 30, "\(s.id) \(name)") }
                else { XCTAssertEqual(ours, real, accuracy: 9, "\(s.id) \(name)") }
            }
        }
    }

    func testNoticesWhenNobodySings() {
        let s = SongBook.auld
        let band = Synth.backing(s, sampleRate: 44_100)
        XCTAssertFalse(MelodyExtractor.hasVoice(band.map { $0 * 0.003 }, mixLeft: band, mixRight: band))
        XCTAssertTrue(MelodyExtractor.hasVoice(band.map { $0 * 0.15 }, mixLeft: band, mixRight: band))
        XCTAssertFalse(MelodyExtractor.hasVoice([], mixLeft: [], mixRight: []))
    }

    func testRecordingOffConcertPitch() {
        var flat = original
        flat.bias = -30
        let r = extract(SongBook.auld, flat)
        XCTAssertEqual(r.tuning, -30, accuracy: 15)
        XCTAssertLessThan(Double(r.notes.count), Double(SongBook.auld.track.notes.count) * 1.25)
    }

    func testRefusesThingsThatAreNotTunes() {
        XCTAssertEqual(try! MelodyExtractor.extract(voice: [], sampleRate: 44_100).quality, .none)
        XCTAssertEqual(try! MelodyExtractor.extract(voice: [Float](repeating: 0, count: 400_000), sampleRate: 44_100).quality, .none)
        var r = SeededRandom(4)
        let hiss = (0..<900_000).map { _ in Float(r.gauss(0.05)) }
        XCTAssertEqual(try! MelodyExtractor.extract(voice: hiss, sampleRate: 44_100).quality, .none)
        let talk = try! MelodyExtractor.extract(voice: FakeSinger.talking(duration: 40, sampleRate: 44_100), sampleRate: 44_100)
        print("talking: \(talk.notes.count) notes, \(talk.quality)")
        XCTAssertNotEqual(talk.quality, .good)
    }
}
