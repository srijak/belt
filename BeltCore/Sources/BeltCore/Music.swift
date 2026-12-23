import Foundation

public enum Music {
    private static let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    public static func freq(midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }
    public static func midi(freq: Double) -> Double { 69 + 12 * log2(freq / 440) }

    public static func name(_ midi: Int) -> String {
        "\(names[((midi % 12) + 12) % 12])\(Int((Double(midi) / 12).rounded(.down)) - 1)"
    }
}

func median(_ xs: [Double]) -> Double? {
    guard !xs.isEmpty else { return nil }
    let s = xs.sorted()
    let m = s.count / 2
    return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
}

/// 1 at or below `good`, 0 at or above `bad`, linear between.
func ramp(_ x: Double, good: Double, bad: Double) -> Double {
    min(1, max(0, (bad - x) / (bad - good)))
}
