import SwiftUI
import BeltCore

/// Pass the phone. The show only: no breakdown, no coaching.
struct PartyFlow: View {
    private enum Step { case setUp, song, pass, sing(RunPlan), reveal(Take), standings, podium }

    @Environment(Store.self) private var store
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.setUp
    @State private var picked: [String] = []
    @State private var newName = ""
    @State private var party = Party(players: [])
    @State private var song: PlayableSong?

    var body: some View {
        switch step {
        case .setUp: setUp
        case .song: songPicker
        case .pass: pass
        case .sing(let plan):
            SingView(plan: plan, singer: singerName, onDone: { take in
                store.record(take)
                step = .reveal(take)
            }, onQuit: { step = .pass })
        case .reveal(let take):
            RevealView(take: take, previousBest: nil, buttonTitle: "Next") {
                party.record(take.card.total)
                step = party.upNext == nil ? .standings : .pass
            }
        case .standings: standings(final: false)
        case .podium: standings(final: true)
        }
    }

    private var singerName: String { party.upNext.map { party.players[$0] } ?? "" }

    private var closeRow: some View {
        HStack {
            Spacer()
            Button { dismiss() } label: { Image(systemName: "xmark").font(.title3.bold()).padding(10) }
                .accessibilityLabel("Leave the party")
        }
    }

    private var setUp: some View {
        VStack(alignment: .leading, spacing: 18) {
            closeRow
            Text("Who's singing?").font(.score(38))
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(store.singers, id: \.self) { name in
                        Button { toggle(name) } label: {
                            HStack {
                                Text(name).fontWeight(.semibold)
                                Spacer()
                                Image(systemName: picked.contains(name) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(picked.contains(name) ? Color.hit : Color.dim)
                            }
                            .card()
                        }
                        .buttonStyle(.plain)
                    }
                    HStack {
                        TextField("Add a name", text: $newName).onSubmit(add)
                        Button("Add", action: add).disabled(newName.isEmpty)
                    }
                    .card()
                }
            }
            Button(picked.count < 2 ? "Pick at least two" : "Pick a song") {
                party = Party(players: picked)
                step = .song
            }
            .buttonStyle(BigButton())
            .disabled(picked.count < 2)
            .opacity(picked.count < 2 ? 0.4 : 1)
        }
        .padding(20)
        .stageBackground()
    }

    private func toggle(_ n: String) {
        if picked.contains(n) { picked.removeAll { $0 == n } }
        else if picked.count < 8 { picked.append(n) }
    }

    private func add() {
        let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        store.addSinger(n)
        if !picked.contains(n), picked.count < 8 { picked.append(n) }
        newName = ""
    }

    private var songPicker: some View {
        VStack(alignment: .leading, spacing: 18) {
            closeRow
            Text("Round \(party.round + 1)").font(.score(38))
            Text("Everyone sings the same song.").foregroundStyle(Color.dim)
            ScrollView {
                VStack(spacing: 10) {
                    // Unaccompanied songs let each singer pick a key: unfair here.
                    ForEach((library.mine + library.held + library.bundled).filter(\.hasBacking)) { s in
                        Button { song = s; step = .pass } label: {
                            VStack(alignment: .leading) {
                                Text(s.title).fontWeight(.semibold)
                                Text(s.credit).font(.footnote).foregroundStyle(Color.dim)
                            }
                            .card()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(20)
        .stageBackground()
    }

    private var pass: some View {
        VStack(spacing: 24) {
            closeRow
            Spacer()
            Text("Pass the phone to").font(.title2).foregroundStyle(Color.dim)
            Text(singerName).font(.score(64)).minimumScaleFactor(0.4).lineLimit(1)
            if let song { Text(song.title).font(.title3.weight(.semibold)) }
            if let lead = party.standings.first, lead.total > 0 {
                Text("\(lead.name) leads with \(Int(lead.total))").foregroundStyle(Color.dim)
            }
            Spacer()
            Button("I'm ready") {
                guard let song else { step = .song; return }
                // Everyone gets the same key; octaves are free.
                step = .sing(RunPlan(song: song, notes: song.track.shortCut()))
            }
            .buttonStyle(BigButton())
        }
        .padding(20)
        .stageBackground()
    }

    private func standings(final: Bool) -> some View {
        let table = party.standings
        let winners = table.filter { $0.place == 1 }.map(\.name)
        return VStack(alignment: .leading, spacing: 18) {
            closeRow
            Text(final ? "\(winners.joined(separator: " and ")) \(winners.count == 1 ? "wins" : "tie")"
                       : "After round \(party.round + 1)")
                .font(.score(38))
                .minimumScaleFactor(0.5)
            VStack(spacing: 10) {
                ForEach(table) { s in
                    HStack {
                        Text("\(s.place)").font(.score(24)).frame(width: 36)
                            .foregroundStyle(s.place == 1 ? Color.hit : Color.dim)
                        Text(s.name).font(.title3.weight(.semibold))
                        Spacer()
                        Text("\(Int(s.total))").font(.score(24)).monospacedDigit()
                    }
                    .card()
                }
            }
            Spacer()
            if final {
                Button("Done") { dismiss() }.buttonStyle(BigButton())
            } else {
                HStack(spacing: 12) {
                    Button("Finish") { step = .podium }.buttonStyle(BigButton(fill: .panel, text: .chalk))
                    Button("Next round") { party.nextRound(); step = .song }.buttonStyle(BigButton())
                }
            }
        }
        .padding(20)
        .stageBackground()
    }
}
