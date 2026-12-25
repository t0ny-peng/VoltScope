import Foundation

/// Plot coordinates only. Cursor values, statistics and CSV use the original samples.
struct VerticalScale {
    let ticks: [Double]
    let digits: Int

    init?(low: Double, high: Double) {
        guard low.isFinite, high.isFinite, low <= high else { return nil }
        // Keep the original minimum span for flat signals. Extend toward zero
        // only as far as zero when the entire trace has the same sign.
        let width = high - low
        guard width.isFinite else { return nil }
        let span = max(width, 0.0001)
        let extra = (span - width) / 2
        var bottom = low - extra
        var top = high + extra
        if low >= 0 && bottom < 0 {
            bottom = 0
            top = span
        } else if high <= 0 && top > 0 {
            bottom = -span
            top = 0
        }

        // Aim for five divisions using 1, 2 or 5 times a power of ten.
        let target = span / 5
        let unit = pow(10.0, floor(log10(target)))
        guard let step = [unit, 2 * unit, 5 * unit, 10 * unit].first(where: { $0 >= target }),
              step.isFinite else { return nil }
        // Round outwards, allowing an extra division at each edge.
        let first = floor(bottom / step)
        let last = ceil(top / step)
        guard let count = Int(exactly: last - first), (1...7).contains(count) else { return nil }
        let values = (0...count).map { (first + Double($0)) * step }
        guard values[0].isFinite, values[count].isFinite, values[count] > values[0] else { return nil }
        ticks = values
        digits = max(0, -Int(floor(log10(step))))
    }

    func fraction(_ value: Double) -> Double {
        (value - ticks[0]) / (ticks[ticks.count - 1] - ticks[0])
    }
}
