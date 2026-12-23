import SwiftUI
import BeltCore

/// Stage two: where the points went. Blunt, and it can play you the proof.
struct BreakdownView: View {
    let take: Take
    let onFix: () -> Void
    let onAgain: () -> Void
    let onClose: () -> Void

    @State private var replay = Replay()
    @State private var compare = true

    private var card: ScoreCard { take.card }
    private var track: MelodyTrack { take.plan.track }

    var body: some View {
        let coach = take.coach
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(card.total.rounded()))").font(.score(64))
                    Text(card.grade.rawValue).font(.score(40)).foregroundStyle(card.grade.color)
                    Spacer()
                    Button { onClose() } label: { Image(systemName: "xmark").font(.title3.bold()).padding(10) }
                        .accessibilityLabel("Close")
                }
                Text("\(take.plan.song.title). \(card.hits) of \(card.notes.count) notes hit.")
                    .foregroundStyle(Color.dim)
                if !take.reliable { LeakNote() }

                section("What to work on")
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(coach.findings()) { f in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(cost(f.cost)).font(.score(20)).foregroundStyle(Color.voice)
                                .frame(width: 44, alignment: .trailing)
                            Text(f.headline)
                        }
                    }
                }
                .card()

                section("Points by skill")
                VStack(spacing: 12) {
                    ForEach(Skill.allCases, id: \.self) { s in
                        HStack {
                            Text(s.title)
                            Spacer()
                            Text("\(one(card.worth(s) - card.lost(s))) of \(one(card.worth(s)))")
                                .monospacedDigit().foregroundStyle(Color.dim)
                        }
                    }
                }
                .card()

                section("Line by line")
                Picker("Playback", selection: $compare) {
                    Text("Original, then you").tag(true)
                    Text("Just you").tag(false)
                }
                .pickerStyle(.segmented)
                VStack(spacing: 0) {
                    ForEach(coach.phrases) { p in phraseRow(p) }
                }
                .card()

                let worst = coach.worstNotes(5)
                if !worst.isEmpty {
                    section("Notes to work on")
                    VStack(spacing: 0) {
                        ForEach(worst, id: \.index) { g in noteRow(g, coach.describe(g)) }
                    }
                    .card()
                }
                notes
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                Button("Sing again", action: onAgain).buttonStyle(BigButton(fill: .panel, text: .chalk))
                Button("Fix it", action: onFix).buttonStyle(BigButton())
            }
            .padding(16)
            .background(Color.night)
        }
        .stageBackground()
        .onDisappear { replay.stop() }
    }

    @ViewBuilder private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            if card.octaves != 0 {
                Text("You sang it \(abs(card.octaves)) octave\(abs(card.octaves) == 1 ? "" : "s") \(card.octaves < 0 ? "down" : "up"). That's free.")
            }
            if abs(card.keyShift) >= 0.5 {
                Text("No backing, so any key counts. Yours was \(one(abs(card.keyShift))) semitones \(card.keyShift < 0 ? "lower" : "higher").")
            }
            let v = card.notes.filter(\.vibrato).count
            if v > 0 { Text("Vibrato on \(v) note\(v == 1 ? "" : "s"). Never penalized.") }
        }
        .font(.footnote)
        .foregroundStyle(Color.dim)
    }

    private func section(_ t: String) -> some View {
        Text(t).font(.system(size: 20, weight: .bold, design: .rounded)).padding(.top, 8)
    }

    private func phraseRow(_ p: MelodyTrack.Phrase) -> some View {
        let s = card.score(p.notes)
        return HStack(spacing: 12) {
            Text("\(Int(s.rounded()))").font(.score(18)).monospacedDigit()
                .foregroundStyle(Grade(s).color).frame(width: 40, alignment: .trailing)
            Text(track.words(p.notes) ?? "Line \(p.index + 1), at \(clock(p.start))")
                .frame(maxWidth: .infinity, alignment: .leading)
            playButton(p.start - 0.2, p.end + 0.3, tag: p.index)
        }
        .padding(.vertical, 8)
    }

    private func noteRow(_ g: NoteGrade, _ what: String) -> some View {
        let n = track.notes[g.index]
        let word = track.words(g.index..<(g.index + 1)).map { "“\($0)”" } ?? Music.name(n.midi)
        return HStack(spacing: 12) {
            Text(cost(g.totalLost)).font(.score(18)).foregroundStyle(Color.voice)
                .frame(width: 44, alignment: .trailing)
            VStack(alignment: .leading) {
                Text(word).fontWeight(.semibold)
                Text("\(what), at \(clock(n.start))").font(.footnote).foregroundStyle(Color.dim)
            }
            Spacer()
            playButton(n.start - 0.8, n.end + 0.4, tag: 10_000 + g.index)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder private func playButton(_ a: Double, _ b: Double, tag: Int) -> some View {
        if take.audio != nil {
            Button { replay.toggle(take, from: a, to: b, tag: tag, compare: compare) } label: {
                VStack(spacing: 2) {
                    Image(systemName: replay.playing == tag ? "stop.fill" : "play.fill")
                    if replay.playing == tag, compare {
                        Text(replay.side == .original ? "Original" : "You").font(.caption)
                    }
                }
                .frame(width: 58, height: 44)
            }
            .accessibilityLabel(replay.playing == tag ? "Stop" : compare ? "Hear the original, then you" : "Hear yourself")
        }
    }

    private func one(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(0...1))) }
    private func cost(_ x: Double) -> String { x < 0.5 ? "0" : "−\(x < 10 ? one(x) : String(Int(x.rounded())))" }
    private func clock(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}
