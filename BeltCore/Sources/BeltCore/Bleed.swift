import Foundation

/// How loud the backing was in the microphone, measured before the first
/// note: the backing is playing and nobody is singing yet.
public enum Bleed {
    /// dB relative to the singing. nil if there was no intro to measure.
    /// Reads a few dB lower than the true mix level. See BleedTests.
    public static func level(frames: [PitchFrame], track: MelodyTrack, range: Range<Int>? = nil) -> Double? {
        let range = range ?? 0..<track.notes.count
        guard !range.isEmpty else { return nil }
        let first = track.notes[range.lowerBound].start
        let intro = frames.filter { $0.t < first - 0.25 && $0.t > first - 6 }.map(\.level).sorted()
        guard intro.count >= 60 else { return nil }
        let singing = track.notes[range].flatMap { n in
            frames.lazy.filter { $0.t >= n.start && $0.t < n.end && $0.midi != nil }.map(\.level)
        }
        guard singing.count >= 50, let voice = median(singing), voice > 0 else { return nil }
        // Upper quartile: backing comes and goes, and loud moments do the damage.
        let leak = intro[intro.count * 3 / 4]
        return 20 * log10(max(1e-6, leak) / voice)
    }

    public static let unreliableAbove = -13.0
}
