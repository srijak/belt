import Foundation
import Observation
import BeltCore

/// Singers and their bests. One small JSON file.
@MainActor
@Observable
final class Store {
    struct Best: Codable {
        var score: Double
        var date: Date
        var takes: Int
    }

    private struct Saved: Codable {
        var singers: [String]
        var current: String
        var bests: [String: Best]
        var keys: [String: Int]
    }

    private(set) var singers: [String] = ["Me"]
    var current = "Me" { didSet { save() } }
    private var bests: [String: Best] = [:]
    /// Transpose per singer and song.
    private var keys: [String: Int] = [:]

    private static let url = URL.documentsDirectory.appending(path: "belt.json")

    init() {
        guard let data = try? Data(contentsOf: Self.url),
              let s = try? JSONDecoder().decode(Saved.self, from: data), !s.singers.isEmpty
        else { return }
        singers = s.singers
        bests = s.bests
        keys = s.keys
        current = s.singers.contains(s.current) ? s.current : s.singers[0]
    }

    private func save() {
        let s = Saved(singers: singers, current: current, bests: bests, keys: keys)
        try? JSONEncoder().encode(s).write(to: Self.url, options: .atomic)
    }

    func addSinger(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !singers.contains(n) else { return }
        singers.append(n)
        save()
    }

    func removeSinger(_ name: String) {
        guard singers.count > 1 else { return }
        singers.removeAll { $0 == name }
        bests = bests.filter { !$0.key.hasPrefix(name + "\u{1}") }
        keys = keys.filter { !$0.key.hasPrefix(name + "\u{1}") }
        if current == name { current = singers[0] } else { save() }
    }

    /// A short cut and the whole song are different events.
    private func key(_ song: PlayableSong, _ singer: String, short: Bool) -> String {
        singer + "\u{1}" + song.id + (short ? "\u{1}short" : "")
    }

    func best(_ song: PlayableSong, singer: String, short: Bool) -> Best? {
        bests[key(song, singer, short: short)]
    }

    /// Best across both lengths, for the song list.
    func anyBest(_ song: PlayableSong, singer: String) -> Double? {
        [true, false].compactMap { best(song, singer: singer, short: $0)?.score }.max()
    }

    func record(_ take: Take) {
        let k = key(take.plan.song, take.singer, short: take.plan.isShort)
        var b = bests[k] ?? Best(score: 0, date: take.date, takes: 0)
        b.takes += 1
        // A take spoiled by speaker leak doesn't set or block a record.
        if take.reliable, take.card.total > b.score { b.score = take.card.total; b.date = take.date }
        bests[k] = b
        save()
    }

    func transpose(_ song: PlayableSong) -> Int { keys[key(song, current, short: false)] ?? 0 }

    func setTranspose(_ v: Int, _ song: PlayableSong) {
        keys[key(song, current, short: false)] = v
        save()
    }
}
