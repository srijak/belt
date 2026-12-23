import XCTest
@testable import BeltCore

/// Developer tools for real recordings. Skipped unless pointed at a file.
/// Files are raw 32-bit float at 44.1 kHz: mono voice, or left then right.
final class RealAudio: XCTestCase {
    func load(_ variable: String) throws -> (String, [Float]) {
        guard let p = ProcessInfo.processInfo.environment[variable] else { throw XCTSkip("set \(variable)") }
        let d = try Data(contentsOf: URL(fileURLWithPath: p))
        return (p, d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
    }

    /// BELT_VOICE=voice.f32 writes voice.f32.json with the notes, and
    /// grades the recording against its own melody.
    func testExtract() throws {
        let (path, voice) = try load("BELT_VOICE")
        let r = try MelodyExtractor.extract(voice: voice, sampleRate: 44_100)
        let track = MelodyTrack(title: nil, artist: nil, notes: r.notes)
        try JSONEncoder().encode(track).write(to: URL(fileURLWithPath: path + ".json"))
        let c = gradeAudio(voice, track, sampleRate: 44_100)
        print("extract \(path): \(r.notes.count) notes, \(r.quality), tuning \(Int(r.tuning)), self-grade \(Int(c.total))",
              Skill.allCases.map { "\($0) \(Int(c.percent($0)))" })
    }

    /// BELT_MIX=mix.f32 writes the first segment's spectrum.
    func testSpectrum() throws {
        let (path, x) = try load("BELT_MIX")
        let n = min(x.count / 2, Separator.segment)
        let z = Separator().forward(Array(x[0..<n]), Array(x[(x.count / 2)..<(x.count / 2 + n)]))
        try z.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: path + ".spec")) }
    }
}
