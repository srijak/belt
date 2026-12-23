import SwiftUI
import BeltCore

/// One singer, one song: set up, sing, reveal, breakdown, coach, repeat.
struct SoloFlow: View {
    let song: PlayableSong

    private enum Step { case setUp, sing(RunPlan), reveal(Take, Double?), breakdown(Take), coach(Take) }

    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.setUp

    var body: some View {
        switch step {
        case .setUp:
            SetUpView(song: song, onStart: { step = .sing($0) }, onClose: { dismiss() })
        case .sing(let plan):
            SingView(plan: plan, singer: store.current, onDone: { take in
                let best = store.best(song, singer: take.singer, short: plan.isShort)?.score
                store.record(take)
                step = .reveal(take, best)
            }, onQuit: { step = .setUp })
        case .reveal(let take, let best):
            RevealView(take: take, previousBest: (best ?? 0) > 0 ? best : nil,
                       buttonTitle: "See the breakdown") { step = .breakdown(take) }
        case .breakdown(let take):
            BreakdownView(take: take, onFix: { step = .coach(take) },
                          onAgain: { step = .sing(take.plan) }, onClose: { dismiss() })
        case .coach(let take):
            CoachView(take: take, onWholeSong: { step = .sing(take.plan) },
                      onBack: { step = .breakdown(take) })
        }
    }
}

struct SetUpView: View {
    let song: PlayableSong
    let onStart: (RunPlan) -> Void
    let onClose: () -> Void

    @Environment(Store.self) private var store
    @State private var key = 0
    @State private var short = true
    @AppStorage("guideMelody") private var guideMelody = false
    @State private var output = Stage.currentOutput
    @State private var stage = Stage()
    @State private var preview: Task<Void, Never>?

    private var cut: Range<Int> { song.track.shortCut() }
    private var canCut: Bool { cut.count < song.track.notes.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                Button { stopPreview(); onClose() } label: { Image(systemName: "xmark").font(.title3.bold()).padding(10) }
                    .accessibilityLabel("Close")
            }
            Text(song.title).font(.score(38))
            Text(song.credit).foregroundStyle(Color.dim)
            if let b = store.best(song, singer: store.current, short: canCut && short), b.score > 0 {
                Text("\(store.current)'s best: \(Int(b.score.rounded()))").fontWeight(.semibold)
            }

            if song.shaky {
                Text("Belt wasn't sure of this melody, so some notes may be graded wrong. Use Hear it to check.")
                    .font(.footnote).foregroundStyle(Color.close)
            }

            VStack(alignment: .leading, spacing: 16) {
                if canCut {
                    Picker("Length", selection: $short) {
                        Text("Short").tag(true)
                        Text("Whole song").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                if song.canTranspose {
                    Stepper(value: $key, in: -7...7) {
                        VStack(alignment: .leading) {
                            Text(key == 0 ? "Original key" : "Key \(key > 0 ? "up" : "down") \(abs(key))")
                            Text(range).font(.footnote).foregroundStyle(Color.dim)
                        }
                    }
                } else {
                    Text("Range \(song.rangeLabel). Any octave counts.").font(.footnote).foregroundStyle(Color.dim)
                }
                Toggle("Play the melody while I sing", isOn: $guideMelody)
                if guideMelody, output == .speaker {
                    Text("On speaker the melody plays as short plucks, so the mic doesn't grade it as you. Headphones play it in full.")
                        .font(.footnote).foregroundStyle(Color.dim)
                }
            }
            .card()

            Text(advice).font(.footnote).foregroundStyle(output == .wired ? Color.dim : Color.close)
            Spacer()
            HStack(spacing: 12) {
                Button(preview == nil ? "Hear it" : "Stop") { togglePreview() }
                    .buttonStyle(BigButton(fill: .panel, text: .chalk))
                Button("Sing") {
                    stopPreview()
                    store.setTranspose(key, song)
                    onStart(plan)
                }
                .buttonStyle(BigButton())
            }
        }
        .padding(20)
        .stageBackground()
        .onAppear { key = store.transpose(song) }
        .onDisappear { stopPreview() }
        .task {
            // Headphones come and go while this screen is up.
            while !Task.isCancelled {
                output = Stage.currentOutput
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var plan: RunPlan {
        RunPlan(song: song, transpose: key, notes: canCut && short ? cut : 0..<song.track.notes.count,
                guideMelody: guideMelody)
    }

    private var range: String {
        let m = song.track.notes.map { $0.midi + key }
        return "\(Music.name(m.min() ?? 60))–\(Music.name(m.max() ?? 60)). Any octave counts."
    }

    private var advice: String {
        switch output {
        case .speaker: return "Headphones give the fairest score. On speaker, keep the volume low and the phone close."
        case .bluetooth: return "Bluetooth adds delay, so steady lateness won't be charged. Wired headphones judge timing fully."
        case .wired: return "Wired headphones. Hold the phone a hand's width from your mouth."
        }
    }

    private func togglePreview() {
        if preview != nil { stopPreview(); return }
        let p = plan
        preview = Task {
            try? await stage.demonstrate(p)
            if !Task.isCancelled { preview = nil }
        }
    }

    private func stopPreview() {
        preview?.cancel()
        preview = nil
        stage.stop()
    }
}
