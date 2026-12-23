import Foundation

/// Splits a stereo mix into voice and everything else, given a neural
/// network that works on spectrograms. The network is passed in, so this
/// file has no dependencies and the maths around it can be tested exactly.
///
/// Follows SCNet's reference pipeline (Music-Source-Separation-Training's
/// demix, via @audio/neural-separate, both MIT): 11 s segments, linear
/// cross-fades, unwindowed 4096-point frames every 1024 samples.
public struct Separator {
    public static let sampleRate = 44_100.0
    public static let fft = 4096
    public static let hop = 1024
    public static let bins = fft / 2 + 1
    public static let frames = 476
    public static let segment = 485_100
    /// Planes in: L re, L im, R re, R im. Each is [bins, frames].
    public static let inputShape = [1, 4, bins, frames]
    /// Planes out: the same four for drums, bass, other, vocals.
    public static let outputShape = [1, 16, bins, frames]

    /// New audio per segment. The reference overlaps 75% for the last
    /// tenth of a dB; one quarter is plenty for finding a melody and
    /// three times faster.
    static let step = segment * 3 / 4
    static let fade = segment / 10

    public typealias Network = (_ spectrum: [Float]) throws -> [Float]

    private let transform = FFT(size: Separator.fft)

    public init() {}

    public static func segmentCount(samples n: Int) -> Int {
        n <= segment ? 1 : 1 + Int((Double(n - segment) / Double(step)).rounded(.up))
    }

    /// Returns the voice. The backing is the mix minus this.
    /// `progress` gets 0...1 and may throw to cancel.
    public func vocals(left: [Float], right: [Float], network: Network,
                       progress: (Double) throws -> Void = { _ in }) throws -> (left: [Float], right: [Float]) {
        precondition(left.count == right.count)
        let n = left.count
        guard n > 0 else { return ([], []) }

        // The network was trained on mixes scaled to unit deviation.
        var mean = 0.0, power = 0.0
        for i in 0..<n { mean += Double(left[i] + right[i]) / 2 }
        mean /= Double(n)
        for i in 0..<n { let d = Double(left[i] + right[i]) / 2 - mean; power += d * d }
        let sd = Float(max(1e-6, (power / Double(n)).squareRoot()))
        let m = Float(mean)

        var outL = [Float](repeating: 0, count: n), outR = outL, weights = outL
        let count = Self.segmentCount(samples: n)
        for k in 0..<count {
            try progress(Double(k) / Double(count))
            let start = k * Self.step
            let len = min(Self.segment, n - start)
            func cut(_ x: [Float]) -> [Float] {
                (0..<Self.segment).map { i in
                    // Past the end: mirror if there's enough to mirror.
                    if i < len { return (x[start + i] - m) / sd }
                    guard len > Self.segment / 2 else { return 0 }
                    return (x[start + max(0, 2 * (len - 1) - i)] - m) / sd
                }
            }
            let spectrum = forward(cut(left), cut(right))
            let stems = try network(spectrum)
            guard stems.count == Self.outputShape.reduce(1, *) else { throw Mismatch() }
            let (l, r) = inverse(stems, firstPlane: 12, length: len)
            for i in 0..<len {
                var w: Float = 1
                if k > 0, i < Self.fade { w = Float(i + 1) / Float(Self.fade) }
                if k < count - 1, i >= Self.segment - Self.fade {
                    w = min(w, Float(Self.segment - i) / Float(Self.fade))
                }
                outL[start + i] += l[i] * w * sd
                outR[start + i] += r[i] * w * sd
                weights[start + i] += w
            }
        }
        for i in 0..<n { outL[i] /= weights[i]; outR[i] /= weights[i] }
        try progress(1)
        return (outL, outR)
    }

    public struct Mismatch: LocalizedError {
        public init() {}
        public var errorDescription: String? { "The voice model gave an answer of the wrong size." }
    }

    /// Both channels in one complex transform: left as real, right as imaginary.
    func forward(_ l: [Float], _ r: [Float]) -> [Float] {
        let N = Self.fft, F = Self.bins, T = Self.frames, plane = F * T
        let padded = (T - 1) * Self.hop
        let scale = 1 / Float(N).squareRoot()
        var out = [Float](repeating: 0, count: 4 * plane)
        var re = [Float](repeating: 0, count: N), im = re
        for t in 0..<T {
            let pos = t * Self.hop - N / 2
            for i in 0..<N {
                var j = pos + i
                if j < 0 { j = -j }
                if j >= padded { j = 2 * (padded - 1) - j }
                re[i] = j < l.count ? l[j] : 0
                im[i] = j < r.count ? r[j] : 0
            }
            transform.run(&re, &im, inverse: false)
            for f in 0..<F {
                let g = (N - f) & (N - 1)
                let at = f * T + t
                out[at] = (re[f] + re[g]) / 2 * scale
                out[plane + at] = (im[f] - im[g]) / 2 * scale
                out[2 * plane + at] = (im[f] + im[g]) / 2 * scale
                out[3 * plane + at] = (re[g] - re[f]) / 2 * scale
            }
        }
        return out
    }

    func inverse(_ z: [Float], firstPlane: Int, length: Int) -> ([Float], [Float]) {
        let N = Self.fft, F = Self.bins, T = Self.frames, plane = F * T
        let scale = Float(N).squareRoot(), base = firstPlane * plane
        let total = (T - 1) * Self.hop + N
        var l = [Float](repeating: 0, count: total), r = l, seen = l
        var re = [Float](repeating: 0, count: N), im = re
        for t in 0..<T {
            for f in 0..<F {
                let at = base + f * T + t
                let edge = f == 0 || f == N / 2
                let lr = z[at] * scale, li = edge ? 0 : z[at + plane] * scale
                let rr = z[at + 2 * plane] * scale, ri = edge ? 0 : z[at + 3 * plane] * scale
                re[f] = lr - ri
                im[f] = li + rr
                if !edge {
                    re[N - f] = lr + ri
                    im[N - f] = rr - li
                }
            }
            transform.run(&re, &im, inverse: true)
            let pos = t * Self.hop
            for i in 0..<N { l[pos + i] += re[i]; r[pos + i] += im[i]; seen[pos + i] += 1 }
        }
        let a = N / 2
        return ((0..<length).map { l[a + $0] / seen[a + $0] }, (0..<length).map { r[a + $0] / seen[a + $0] })
    }
}

/// Plain radix-2 complex FFT. Inverse is scaled by 1/size.
final class FFT {
    private let n: Int
    private let cosines: [Float], sines: [Float]
    private let reversed: [Int]

    init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0)
        n = size
        cosines = (0..<size / 2).map { Float(cos(2 * Double.pi * Double($0) / Double(size))) }
        sines = (0..<size / 2).map { Float(-sin(2 * Double.pi * Double($0) / Double(size))) }
        let bits = size.trailingZeroBitCount
        reversed = (0..<size).map { i in
            (0..<bits).reduce(0) { $0 | (((i >> $1) & 1) << (bits - 1 - $1)) }
        }
    }

    func run(_ re: inout [Float], _ im: inout [Float], inverse: Bool) {
        re.withUnsafeMutableBufferPointer { a in
            im.withUnsafeMutableBufferPointer { b in
                for i in 0..<n where i < reversed[i] {
                    a.swapAt(i, reversed[i])
                    b.swapAt(i, reversed[i])
                }
                var half = 1
                while half < n {
                    let stride = n / (2 * half)
                    var s = 0
                    while s < n {
                        for k in 0..<half {
                            let c = cosines[k * stride], d = inverse ? -sines[k * stride] : sines[k * stride]
                            let p = s + k, q = p + half
                            let x = a[q] * c - b[q] * d, y = a[q] * d + b[q] * c
                            a[q] = a[p] - x; b[q] = b[p] - y
                            a[p] += x; b[p] += y
                        }
                        s += 2 * half
                    }
                    half *= 2
                }
                if inverse {
                    let g = 1 / Float(n)
                    for i in 0..<n { a[i] *= g; b[i] *= g }
                }
            }
        }
    }
}
