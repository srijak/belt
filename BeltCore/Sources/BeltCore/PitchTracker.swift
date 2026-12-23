import Foundation

public struct PitchFrame: Equatable, Sendable {
    /// Centre of the analysis window, seconds.
    public var t: Double
    /// nil when unvoiced or not confidently pitched.
    public var midi: Double?
    /// 0...1 RMS amplitude.
    public var level: Double

    public init(t: Double, midi: Double?, level: Double) {
        self.t = t
        self.midi = midi
        self.level = level
    }
}

/// Streaming YIN. Feed it buffers of any size; it emits one frame every
/// 10 ms on a fixed sample clock, so scores do not depend on how often
/// the audio system happens to deliver buffers.
public final class PitchTracker {
    public static let hopSeconds = 0.01

    private let fMin = 65.0, fMax = 1100.0
    private let threshold: Float = 0.15
    private let looseThreshold: Float = 0.28
    private let silence: Float

    private let factor: Int
    private let rate: Double          // decimated rate
    private let hop: Double           // in decimated samples, fractional
    private let window: Int
    private let tauMin: Int, tauMax: Int

    private let fir: [Float]
    private var firTail: [Float]
    private var firPhase = 0

    private var buf: [Float] = []
    private var bufStart = 0          // decimated index of buf[0]
    private var nextFrame = 0
    private var diff: [Float]
    private let groupDelay: Double

    public init(sampleRate: Double, silence: Float = 0.0015) {
        self.silence = silence
        factor = max(1, Int((sampleRate / 22_050).rounded(.down)))
        rate = sampleRate / Double(factor)
        hop = Self.hopSeconds * rate
        window = Int(0.025 * rate)
        tauMin = max(2, Int(rate / fMax))
        tauMax = Int(rate / fMin) + 1
        diff = [Float](repeating: 1, count: tauMax + 2)

        // Windowed-sinc lowpass ahead of decimation.
        if factor > 1 {
            let taps = 16 * factor + 1
            let mid = Double(taps - 1) / 2
            let fc = 0.42 / Double(factor)
            var h = (0..<taps).map { i -> Double in
                let x = Double(i) - mid
                let sinc = x == 0 ? 2 * fc : sin(2 * .pi * fc * x) / (.pi * x)
                return sinc * (0.54 - 0.46 * cos(2 * .pi * Double(i) / Double(taps - 1)))
            }
            let sum = h.reduce(0, +)
            h = h.map { $0 / sum }
            fir = h.map(Float.init)
            groupDelay = mid / sampleRate
        } else {
            fir = [1]
            groupDelay = 0
        }
        firTail = [Float](repeating: 0, count: fir.count - 1)
    }

    /// Frame times are relative to the first sample ever passed in.
    public func process(_ samples: [Float]) -> [PitchFrame] {
        decimate(samples)
        var out: [PitchFrame] = []
        let need = window + tauMax + 1
        while true {
            let start = Int((Double(nextFrame) * hop).rounded())
            let local = start - bufStart
            guard local + need <= buf.count else { break }
            let (midi, level, tau) = analyse(at: local)
            // YIN compares [x, x+W] with [x+tau, x+tau+W]; its estimate
            // describes the middle of that whole span.
            let centre = Double(window + (tau ?? tauMax / 2)) / 2
            let t = (Double(start) + centre) / rate - groupDelay
            out.append(PitchFrame(t: t, midi: midi, level: Double(level)))
            nextFrame += 1
        }
        let keepFrom = Int((Double(nextFrame) * hop).rounded()) - bufStart
        if keepFrom > 8192, keepFrom <= buf.count {
            buf.removeFirst(keepFrom)
            bufStart += keepFrom
        }
        return out
    }

    private func decimate(_ x: [Float]) {
        guard factor > 1 else { buf.append(contentsOf: x); return }
        let ext = firTail + x
        let n = fir.count
        var i = firPhase
        ext.withUnsafeBufferPointer { e in
            fir.withUnsafeBufferPointer { h in
                while i + n <= e.count {
                    var s: Float = 0
                    for k in 0..<n { s += e[i + k] * h[k] }
                    buf.append(s)
                    i += factor
                }
            }
        }
        let keep = min(ext.count, n - 1)
        firPhase = i - (ext.count - keep)
        firTail = Array(ext.suffix(keep))
    }

    private func analyse(at start: Int) -> (Double?, Float, Int?) {
        let w = window
        return buf.withUnsafeBufferPointer { b -> (Double?, Float, Int?) in
            let p = b.baseAddress! + start
            var energy: Float = 0
            for i in 0..<w { energy += p[i] * p[i] }
            let rms = (energy / Float(w)).squareRoot()
            guard rms > silence else { return (nil, rms, nil) }

            var running: Float = 0
            for tau in 1...(tauMax + 1) {
                var s: Float = 0
                let q = p + tau
                for i in 0..<w { let d = p[i] - q[i]; s += d * d }
                running += s
                diff[tau] = running > 0 ? s * Float(tau) / running : 1
            }

            var est: Int?
            var tau = tauMin
            while tau <= tauMax {
                if diff[tau] < threshold {
                    while tau < tauMax && diff[tau + 1] < diff[tau] { tau += 1 }
                    est = tau
                    break
                }
                tau += 1
            }
            if est == nil {
                var best = tauMin
                for t in tauMin...tauMax where diff[t] < diff[best] { best = t }
                if diff[best] < looseThreshold { est = best }
            }
            guard let e = est else { return (nil, rms, nil) }

            let a = diff[e - 1], c = diff[e], d = diff[e + 1]
            let denom = a + d - 2 * c
            let shift = denom > 0 ? Double((a - d) / (2 * denom)) : 0
            let f = rate / (Double(e) + max(-1, min(1, shift)))
            guard f >= fMin, f <= fMax else { return (nil, rms, nil) }
            return (Music.midi(freq: f), rms, e)
        }
    }
}
