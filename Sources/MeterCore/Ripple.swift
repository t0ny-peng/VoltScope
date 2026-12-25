import Foundation

/// Hann-windowed, one-sided amplitude spectrum for the most recent whole block.
/// Times are seconds, source values are V, result amplitudes are mV.
public struct Ripple {
    public let rate: Double
    public let millivolts, spectrum: [Double]
    public let mean, peakToPeak, rms, maxBlock, meanBlock: Double
    public let peakHz: Double?
    public let blockSize: Int
    public var resolution: Double { rate / Double(millivolts.count) }

    public init?(_ points: [Point], limit: Int = 1024) {
        var n = 1
        while n * 2 <= min(points.count, min(limit, 8192)) { n *= 2 }
        guard n >= 16 else { return nil }
        let input = points.suffix(n)
        let elapsed = input.last!.x - input.first!.x
        guard elapsed > 0, elapsed.isFinite else { return nil }
        let fs = Double(n-1)/elapsed
        guard fs.isFinite && fs > 0 else { return nil }
        rate = fs
        var prior = input.first!.x
        for p in input.dropFirst() {
            guard p.x > prior, p.x-prior < max(3/fs, min(0.03, 12/fs)) else { return nil }
            prior = p.x
        }
        let dc = input.reduce(0.0) { $0+$1.y }/Double(n)
        let ac = input.map { ($0.y-dc)*1000 }
        guard ac.allSatisfy({ $0.isFinite && abs($0) < 1e9 }) else { return nil }
        mean = dc
        millivolts = ac
        peakToPeak = ac.max()! - ac.min()!
        rms = sqrt(ac.reduce(0) { $0+$1*$1 }/Double(n))
        let block = max(16,n/8)
        blockSize = block
        let levels = stride(from:0,to:n,by:block).map { i -> Double in
            let chunk = ac[i..<i+block]
            return chunk.max()! - chunk.min()!
        }
        maxBlock = levels.max()!
        meanBlock = levels.reduce(0,+)/Double(levels.count)
        let bins = Self.fft(ac)
        spectrum = bins
        let index = (1..<bins.count).max { bins[$0] < bins[$1] }!
        peakHz = bins[index] > 1e-8 ? Double(index)*fs/Double(n) : nil
    }

    private static func fft(_ signal: [Double]) -> [Double] {
        let n = signal.count
        var real = signal.enumerated().map { i,v in v * (0.5-0.5*cos(2*Double.pi*Double(i)/Double(n))) }
        var imag = [Double](repeating:0,count:n)
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { real.swapAt(i,j) }
        }
        var size = 2
        while size <= n {
            for k in 0..<(size/2) {
                let angle = -2 * Double.pi * Double(k)/Double(size)
                let c = cos(angle), s = sin(angle)
                for a in stride(from:k,to:n,by:size) {
                    let b = a + size/2
                    let re = c * real[b] - s * imag[b]
                    let im = s * real[b] + c * imag[b]
                    real[b] = real[a] - re; imag[b] = imag[a] - im
                    real[a] += re; imag[a] += im
                }
            }
            size *= 2
        }
        var amplitudes = [0.0]
        for i in 1...n/2 {
            amplitudes.append(hypot(real[i],imag[i]) * (i == n/2 ? 2 : 4) / Double(n))
        }
        return amplitudes
    }
}
