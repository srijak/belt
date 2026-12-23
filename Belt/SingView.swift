import SwiftUI
import BeltCore

/// The performance. No score on screen: numbers mid-song make people
/// sing worse. Colour on the notes is feedback enough.
struct SingView: View {
    let plan: RunPlan
    let singer: String
    let onDone: (Take) -> Void
    let onQuit: () -> Void

    @State private var stage = Stage()
    @State private var error: String?
    @State private var attempt = 0
    @State private var finished = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { onQuit() } label: { Image(systemName: "xmark").font(.title3.bold()).padding(12) }
                    .accessibilityLabel("Stop singing")
                Spacer()
                VStack(spacing: 2) {
                    Text(plan.song.title).font(.headline).lineLimit(1)
                    Text(singer).font(.caption).foregroundStyle(Color.dim)
                }
                Spacer()
                LevelDot(stage: stage).padding(12)
            }
            .padding(.horizontal, 8)

            if let error {
                Spacer()
                Text(error).font(.title3.weight(.semibold)).multilineTextAlignment(.center).padding(32)
                Button("Start again") { self.error = nil; attempt += 1 }
                    .buttonStyle(BigButton())
                    .padding(.horizontal, 32)
                Spacer()
            } else {
                TimelineView(.animation) { _ in
                    let now = stage.now ?? plan.from
                    VStack(spacing: 24) {
                        PitchRoll(plan: plan, now: now, frames: stage.recentFrames(since: now - 2.5))
                            .frame(maxHeight: .infinity)
                        LyricView(plan: plan, now: now)
                            .frame(height: 170)
                    }
                    .overlay {
                        if finished {
                            Text("Grading…").font(.score(34)).padding(24)
                                .background(Color.panel, in: RoundedRectangle(cornerRadius: 20))
                        } else if let first = countdown(now) {
                            Text("\(first)").font(.score(120)).foregroundStyle(Color.chalk.opacity(0.85))
                        }
                    }
                }
            }
        }
        .stageBackground()
        .task(id: attempt) {
            do {
                let take = try await stage.perform(plan, singer: singer)
                finished = true
                onDone(take)
            } catch is CancellationError {
            } catch {
                self.error = Failure.text(error)
            }
        }
    }

    /// 3, 2, 1 into the first note.
    private func countdown(_ now: Double) -> Int? {
        guard stage.isRunning else { return nil }
        let left = plan.track.notes[plan.notes.lowerBound].start - now
        return left > 0.15 && left <= 3 ? Int(left.rounded(.up)) : nil
    }
}

private struct LevelDot: View {
    let stage: Stage

    var body: some View {
        TimelineView(.animation) { _ in
            let l = min(1, max(0, (20 * log10(max(stage.level, 1e-5)) + 55) / 45))
            Circle()
                .fill(Color.voice.opacity(0.25 + 0.75 * l))
                .frame(width: 10 + 14 * l, height: 10 + 14 * l)
                .frame(width: 26, height: 26)
        }
        .accessibilityHidden(true)
    }
}

/// Notes flow right to left past a fixed line. Sung pitch is folded to the
/// nearest octave of the tune, because octaves are free.
struct PitchRoll: View {
    let plan: RunPlan
    let now: Double
    let frames: [PitchFrame]

    private let window = 5.0
    private let nowAt = 0.32

    var body: some View {
        Canvas { ctx, size in
            let notes = plan.track.notes
            let range = plan.notes
            let graded = notes[range]
            let lo = Double(graded.map(\.midi).min() ?? 60) - 3
            let hi = Double(graded.map(\.midi).max() ?? 72) + 3
            let row = size.height / (hi - lo)
            let barHeight = min(18, max(8, row * 0.9))
            func x(_ t: Double) -> Double { size.width * nowAt + (t - now) / window * size.width }
            func y(_ m: Double) -> Double { (hi - m) * row }

            var line = Path()
            line.move(to: CGPoint(x: x(now), y: 0))
            line.addLine(to: CGPoint(x: x(now), y: size.height))
            ctx.stroke(line, with: .color(.dim.opacity(0.4)), lineWidth: 1)

            for i in range {
                let n = notes[i]
                let x0 = x(n.start), x1 = x(n.end)
                guard x1 > -20, x0 < size.width + 20 else { continue }
                let r = CGRect(x: x0, y: y(n.midiFloat) - barHeight / 2,
                               width: max(4, x1 - x0), height: barHeight)
                ctx.fill(Path(roundedRect: r, cornerRadius: barHeight / 2),
                         with: .color(color(n)))
            }

            var trace = Path()
            var last: (t: Double, m: Double)?
            for f in frames {
                guard let raw = f.midi, f.t <= now else { last = nil; continue }
                let m = fold(raw, to: target(at: f.t))
                let p = CGPoint(x: x(f.t), y: min(size.height, max(0, y(m))))
                if let l = last, f.t - l.t < 0.05, abs(m - l.m) < 3 { trace.addLine(to: p) } else { trace.move(to: p) }
                last = (f.t, m)
            }
            ctx.stroke(trace, with: .color(.voice),
                       style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityLabel("Pitch display")
    }

    private func fold(_ m: Double, to goal: Double) -> Double {
        m - 12 * ((m - goal) / 12).rounded()
    }

    private func target(at t: Double) -> Double {
        let notes = plan.track.notes[plan.notes]
        let near = notes.last { $0.start <= t + 0.1 } ?? notes.first
        return near?.midiFloat ?? 60
    }

    /// Colour as the note passes. The real grade comes later and is stricter
    /// about timing and hold.
    private func color(_ n: MelodyTrack.Note) -> Color {
        guard now > n.start + 0.15 else { return .ahead }
        let on = frames.filter { $0.t >= n.start + 0.05 && $0.t <= min(n.end, now) }
        guard on.count >= 4 else { return n.end > now ? .ahead : .ahead.opacity(0.6) }
        let good = on.filter { f in f.midi.map { abs(fold($0, to: n.midiFloat) - n.midiFloat) < 0.55 } ?? false }
        let share = Double(good.count) / Double(on.count)
        return share > 0.6 ? .hit : share > 0.3 ? .close : .ahead
    }
}

struct LyricView: View {
    let plan: RunPlan
    let now: Double

    var body: some View {
        let phrases = plan.track.phrases().filter { plan.notes.overlaps($0.notes) }
        let current = phrases.firstIndex { now < $0.end + 0.15 } ?? max(0, phrases.count - 1)
        VStack(spacing: 14) {
            if phrases.indices.contains(current) {
                line(phrases[current]).font(.system(size: 28, weight: .bold, design: .rounded))
            }
            if phrases.indices.contains(current + 1), let next = plan.track.words(phrases[current + 1].notes) {
                Text(next).font(.system(size: 18, weight: .medium, design: .rounded)).foregroundStyle(Color.dim)
            }
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 20)
    }

    private func line(_ p: MelodyTrack.Phrase) -> Text {
        var out = Text("")
        for n in plan.track.notes[p.notes] {
            guard let l = n.lyric, l != "~" else { continue }
            let s = l.hasSuffix("-") ? String(l.dropLast()) : l + " "
            out = out + Text(s).foregroundColor(now >= n.start - 0.05 ? .chalk : .dim)
        }
        return out
    }
}
