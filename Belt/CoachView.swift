import SwiftUI
import BeltCore

/// Stage three: one problem, one line, until it's better.
struct CoachView: View {
    let take: Take
    let onWholeSong: () -> Void
    let onBack: () -> Void

    @State private var singing: RunPlan?
    @State private var attempts: [Take] = []
    @State private var guide = Stage()
    @State private var demo: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        if let plan = singing {
            SingView(plan: plan, singer: take.singer,
                     onDone: { attempts.append($0); singing = nil },
                     onQuit: { singing = nil })
        } else {
            lesson
        }
    }

    private var lesson: some View {
        let coach = take.coach
        let finding = coach.findings().first
        let phrase = coach.drill()
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button { stopDemo(); onBack() } label: { Image(systemName: "chevron.left").font(.title3.bold()).padding(10) }
                    .accessibilityLabel("Back to the breakdown")
                Spacer()
            }
            if let finding {
                Text(finding.headline).font(.system(size: 28, weight: .bold, design: .rounded))
                Text(finding.advice).font(.title3).foregroundStyle(Color.dim)
            }
            if let phrase {
                let before = take.card.score(phrase.notes)
                VStack(alignment: .leading, spacing: 14) {
                    Text(take.plan.track.words(phrase.notes) ?? "Line \(phrase.index + 1)")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    HStack(alignment: .bottom, spacing: 10) {
                        bar(before, label: "Then")
                        ForEach(Array(attempts.suffix(5).enumerated()), id: \.element.id) { i, a in
                            bar(a.card.total, label: "\(max(0, attempts.count - 5) + i + 1)")
                        }
                    }
                    .frame(height: 130, alignment: .bottom)
                    if let verdict = verdict(before) { Text(verdict).fontWeight(.semibold) }
                }
                .card()
                if let last = attempts.last, !last.reliable { LeakNote() }
                if let error { Text(error).font(.footnote).foregroundStyle(Color.close) }
                Spacer()
                HStack(spacing: 12) {
                    Button(demo == nil ? "Hear it" : "Stop") { toggleDemo(phrase) }
                        .buttonStyle(BigButton(fill: .panel, text: .chalk))
                    Button("Sing it") { stopDemo(); singing = plan(phrase) }
                        .buttonStyle(BigButton())
                }
            } else {
                Spacer()
            }
            Button("Sing the whole thing again") { stopDemo(); onWholeSong() }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        .padding(20)
        .stageBackground()
        .onDisappear { stopDemo() }
    }

    private func plan(_ p: MelodyTrack.Phrase) -> RunPlan {
        RunPlan(song: take.plan.song, transpose: take.plan.transpose, notes: p.notes,
                guideMelody: take.plan.guideMelody, runIn: 3)
    }

    private func bar(_ score: Double, label: String) -> some View {
        VStack(spacing: 4) {
            Text("\(Int(score.rounded()))").font(.score(16)).monospacedDigit()
            RoundedRectangle(cornerRadius: 6).fill(Grade(score).color)
                .frame(width: 38, height: max(4, 80 * score / 100))
            Text(label).font(.caption).foregroundStyle(Color.dim)
        }
    }

    private func verdict(_ before: Double) -> String? {
        guard let last = attempts.last else { return nil }
        let gain = Int((last.card.total - before).rounded())
        if last.card.total >= 90 { return "That's the line. Go sing the whole thing." }
        if gain >= 5 { return "Up \(gain). Do it again before it fades." }
        if gain > -5 { return "About the same. Listen once more, then sing it." }
        return "Down \(-gain). Slow your breath and listen again."
    }

    private func toggleDemo(_ p: MelodyTrack.Phrase) {
        if demo != nil { stopDemo(); return }
        error = nil
        demo = Task {
            do { try await guide.demonstrate(plan(p)) }
            catch is CancellationError {}
            catch { self.error = Failure.text(error) }
            if !Task.isCancelled { demo = nil }
        }
    }

    private func stopDemo() {
        demo?.cancel()
        demo = nil
        guide.stop()
    }
}
