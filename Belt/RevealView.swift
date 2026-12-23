import SwiftUI
import BeltCore

/// Stage one of the verdict: the show.
struct RevealView: View {
    let take: Take
    /// The number to beat, from before this take.
    let previousBest: Double?
    let buttonTitle: String
    let onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0
    @State private var number = 0.0
    @State private var landed = false

    /// Pitch last: it is worth the most.
    private let order: [Skill] = [.hold, .steadiness, .timing, .pitch]
    private var total: Double { take.card.total }

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Text(landed ? take.card.grade.rawValue : " ")
                .font(.score(110))
                .foregroundStyle(take.card.grade.color)
                .scaleEffect(landed ? 1 : 2.4)
                .opacity(landed ? 1 : 0)
                .frame(height: 110)
            Text("\(Int(number.rounded()))")
                .font(.score(84))
                .monospacedDigit()
                .opacity(shown > order.count ? 1 : 0.15)
            Text(landed ? caption : " ")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .frame(minHeight: 48)

            VStack(spacing: 14) {
                ForEach(Array(order.enumerated()), id: \.element) { i, s in
                    SkillBar(title: s.title, percent: shown > i ? take.card.percent(s) : 0, visible: shown > i)
                }
            }
            if landed, !take.reliable { LeakNote() }
            Spacer()
            Button(buttonTitle, action: onDone)
                .buttonStyle(BigButton())
                .opacity(landed ? 1 : 0)
                .disabled(!landed)
        }
        .padding(24)
        .stageBackground()
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .task { await play() }
    }

    private var caption: String {
        if let b = previousBest, take.reliable {
            if total.rounded() > b.rounded() { return "New best. It was \(Int(b.rounded()))." }
            return "\(take.card.grade.line)\nYour best is \(Int(b.rounded()))."
        }
        return take.card.grade.line
    }

    private func finish() {
        guard !landed else { return }
        shown = order.count + 1
        number = total
        landed = true
    }

    private func play() async {
        if reduceMotion { finish(); return }
        func wait(_ s: Double) async -> Bool {
            try? await Task.sleep(for: .seconds(s))
            return !Task.isCancelled && !landed
        }
        guard await wait(0.5) else { return }
        for i in order.indices {
            Haptic.tap()
            withAnimation(.easeOut(duration: 0.6)) { shown = i + 1 }
            guard await wait(0.8) else { return }
        }
        guard await wait(0.7) else { return }
        shown = order.count + 1
        // Counts fast, then crawls.
        for k in 1...45 {
            let x = Double(k) / 45
            number = total * (1 - pow(1 - x, 3))
            if k % 5 == 0 { Haptic.tap() }
            guard await wait(0.02 + 0.05 * x * x) else { return }
        }
        guard await wait(0.35) else { return }
        number = total
        Haptic.slam()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { landed = true }
    }
}

struct SkillBar: View {
    let title: String
    let percent: Double
    var visible = true

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline.weight(.semibold)).frame(width: 118, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.panel)
                    Capsule().fill(color).frame(width: max(0, g.size.width * percent / 100))
                }
            }
            .frame(height: 12)
            Text(visible ? "\(Int(percent.rounded()))" : "").font(.subheadline.weight(.bold))
                .monospacedDigit().frame(width: 34, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color { percent >= 80 ? .hit : percent >= 50 ? .close : .voice }
}

struct LeakNote: View {
    var body: some View {
        Text("The backing leaked into the microphone, so this score may be too low. It won't count as a best. Use headphones or turn the volume down.")
            .font(.footnote)
            .foregroundStyle(Color.close)
            .card()
    }
}
