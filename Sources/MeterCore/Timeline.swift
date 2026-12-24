import Foundation

public typealias Span = ClosedRange<Double>

public extension ClosedRange where Bound == Double {
    var width: Double { upperBound-lowerBound }
    func clipped(_ x: Double) -> Double { Swift.min(Swift.max(lowerBound,x),upperBound) }
    func fitting(start: Double, length: Double) -> Span {
        let size = Swift.min(width, Swift.max(0.001, length))
        let left = Swift.min(Swift.max(lowerBound,start),upperBound-size)
        return left...Swift.max(left,Swift.min(upperBound,left+size))
    }
    func zoom(around x: Double, factor: Double, within full: Span) -> Span {
        let size = Swift.min(full.width,Swift.max(0.001,width*factor))
        let fraction = (clipped(x)-lowerBound)/Swift.max(width,1e-10)
        return full.fitting(start:x-size*fraction,length:size)
    }
}

public extension Array where Element == Point {
    func lowerIndex(_ x: Double) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let i = (lo+hi)/2
            if self[i].x < x { lo = i+1 } else { hi = i }
        }
        return lo
    }
    func nearest(_ x: Double) -> Point? {
        let index = lowerIndex(x)
        if index == count { return last }
        if index > 0 && x-self[index-1].x < self[index].x-x { return self[index-1] }
        return self[index]
    }
    func slice(_ range: Span) -> ArraySlice<Point> {
        self[lowerIndex(range.lowerBound)..<lowerIndex(range.upperBound.nextUp)]
    }
}

public struct TraceStats {
    public let low, high, mean: Double
    public init?(_ data: ArraySlice<Point>) {
        guard let first = data.first else { return nil }
        var a = first.y, b = a, sum = 0.0
        for p in data { a = Swift.min(a,p.y); b = Swift.max(b,p.y); sum += p.y }
        low = a; high = b; mean = sum/Double(data.count)
    }
}
