import XCTest
@testable import BeltCore

final class ScoreTable: XCTestCase {
    static let singers: [(String, FakeSinger)] = [
        ("perfect", .init()),
        ("pro", .init(pitchError: 8, timingError: 0.025, vibrato: 45, wander: 6, scoop: 40)),
        ("good amateur", .init(pitchError: 25, timingError: 0.045, vibrato: 20, wander: 14, scoop: 60, holdFraction: 0.93)),
        ("average karaoke", .init(pitchError: 60, timingError: 0.08, wander: 28, scoop: 90, holdFraction: 0.8, dropRate: 0.03)),
        ("shaky", .init(pitchError: 110, timingError: 0.12, wander: 45, scoop: 120, holdFraction: 0.7, dropRate: 0.08)),
        ("can't sing", .init(pitchError: 260, timingError: 0.18, wander: 60, scoop: 150, holdFraction: 0.6, dropRate: 0.1)),
        ("random notes", .init(random: true)),
        ("one note", .init(monotone: 57)),
        ("octave down", .init(transpose: -12)),
        ("semitone off key", .init(transpose: 1)),
        ("40c flat", .init(bias: -40)),
        ("lag 100ms", .init(lag: 0.1)),
        ("lag 250ms", .init(lag: 0.25)),
        ("half the notes", .init(dropRate: 0.5)),
        ("silent", .init(dropRate: 1)),
    ]

    func testPrintTable() throws {
        guard ProcessInfo.processInfo.environment["BELT_TABLE"] != nil else { throw XCTSkip("set BELT_TABLE=1 to print") }
        printTable()
    }

    func printTable() {
        func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }
        print(pad("", 18) + SongBook.all.map { pad($0.id, 9) }.joined() + "free key")
        for (name, singer) in Self.singers {
            var row = pad(name, 18)
            for s in SongBook.all {
                let c = gradeAudio(singer.sing(s.track, duration: s.duration), s.track)
                row += pad(String(format: "%.0f", c.total), 9)
            }
            let g = SongBook.grace
            let c = gradeAudio(singer.sing(g.track, duration: g.duration), g.track, policy: .anyKey)
            row += String(format: "%.0f", c.total)
            row += "   " + Skill.allCases.map { String(format: "%.0f", c.percent($0)) }.joined(separator: "/")
            print(row)
        }
        var talk = pad("talking", 18), wrong = pad("wrong song", 18)
        for (i, s) in SongBook.all.enumerated() {
            talk += pad(String(format: "%.0f", gradeAudio(FakeSinger.talking(duration: s.duration), s.track).total), 9)
            let other = SongBook.all[(i + 3) % SongBook.all.count]
            wrong += pad(String(format: "%.0f", gradeAudio(FakeSinger().sing(other.track, duration: s.duration), s.track).total), 9)
        }
        print(talk); print(wrong)
        for (name, singer) in Self.singers {
            let s = SongBook.auld
            let c = gradeAudio(singer.sing(s.track, duration: s.duration), s.track)
            let coach = Coach(track: s.track, card: c)
            let f = coach.findings()
            print("\(name): \(Int(c.total)) lost \(Int(100 - c.total)) explained \(Int(f.reduce(0) { $0 + $1.cost }))")
            for x in f.prefix(3) { print("   \(Int(x.cost.rounded())) \(x.headline) [\(x.phrase.flatMap { s.track.words($0.notes) } ?? "-")]") }
        }
        for s in SongBook.all { print(s.id, s.track.phrases().map { s.track.words($0.notes) ?? "" }) }
    }
}
