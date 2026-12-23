import Foundation

/// Pass-the-phone scoring. Everyone sings the same song each round.
public struct Party: Codable, Equatable, Sendable {
    public struct Turn: Codable, Equatable, Sendable {
        public let player: Int
        public let round: Int
        public let score: Double
    }

    public struct Standing: Equatable, Identifiable, Sendable {
        public let player: Int
        public let name: String
        public let total: Double
        public let place: Int
        public var id: Int { player }
    }

    public let players: [String]
    public private(set) var turns: [Turn] = []
    public private(set) var round = 0

    public init(players: [String]) { self.players = players }

    /// Whose go it is, or nil when the round is over. The leader sings
    /// last from round two, which keeps the ending open.
    public var upNext: Int? {
        let done = Set(turns.filter { $0.round == round }.map(\.player))
        return order.first { !done.contains($0) }
    }

    public var order: [Int] {
        guard round > 0 else { return Array(players.indices) }
        let before = totals(upTo: round)
        return players.indices.sorted { (before[$0], $0) < (before[$1], $1) }
    }

    public mutating func record(_ score: Double) {
        guard let p = upNext else { return }
        // Scores are shown whole, so they are added up whole.
        turns.append(Turn(player: p, round: round, score: score.rounded()))
    }

    public mutating func nextRound() {
        guard upNext == nil else { return }
        round += 1
    }

    public var standings: [Standing] {
        let t = totals(upTo: round + 1)
        return players.indices
            .sorted { t[$0] != t[$1] ? t[$0] > t[$1] : $0 < $1 }
            .map { p in
                Standing(player: p, name: players[p], total: t[p],
                         place: 1 + t.filter { $0 > t[p] }.count)
            }
    }

    private func totals(upTo end: Int) -> [Double] {
        var t = [Double](repeating: 0, count: players.count)
        for x in turns where x.round < end { t[x.player] += x.score }
        return t
    }
}
