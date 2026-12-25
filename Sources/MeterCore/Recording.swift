import Foundation

public struct Point: Sendable {
    public let x, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public enum JournalError: LocalizedError {
    case invalid, empty
    public var errorDescription: String? {
        switch self {
        case .invalid: "记录格式不正确，或选定的通道不存在。"
        case .empty: "记录中没有完整的读数。"
        }
    }
}

public final class Journal {
    public static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "VoltScope/Recordings", directoryHint: .isDirectory)
    }
    public let url: URL
    public let fields: [Channel]
    private let file: FileHandle
    private var origin: Double?

    public init(directory: URL = Journal.folder, channels: Set<Channel>) throws {
        guard !channels.isEmpty else { throw JournalError.invalid }
        fields = Channel.allCases.filter(channels.contains)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        url = directory.appendingPathComponent(stamp.string(from: Date()) + " " + UUID().uuidString.prefix(6) + ".csv")
        let header = (["elapsed_s"] + fields.map(\.rawValue)).joined(separator: ",") + "\n"
        try Data(header.utf8).write(to: url, options: .withoutOverwriting)
        file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
    }

    public func append(_ sample: Reading) throws {
        let start = origin ?? sample.time
        origin = start
        let row = ([sample.time-start] + fields.map { sample[$0] })
            .map { String(($0 * 1e10).rounded() / 1e10) }.joined(separator: ",") + "\n"
        try file.write(contentsOf: Data(row.utf8))
    }
    public func finish() throws {
        try file.synchronize()
        try file.close()
    }
}

public struct Series: Sendable {
    public var points: [Point] = []
    public var count = 0
    public var minimum = Double.infinity, maximum = -Double.infinity, mean = 0.0
    public var duration: Double { points.last?.x ?? 0 }
    public var channels: [Channel] = []
    public private(set) var channel: Channel?
    public private(set) var milliampHours: Double?
    public private(set) var wattHours: Double?

    // Stream only the selected column. Bound graph memory while retaining
    // excursions; statistics always include every complete row.
    public static func read(_ url: URL, channel: Channel? = nil, fallbackToFirstChannel: Bool = false, includeTotals: Bool = false, tailLimit: Int? = nil) throws -> Series {
        if let tailLimit, !(1...1_000_000).contains(tailLimit) { throw JournalError.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var series = Series()
        var column = 0
        var vIndex: Int?, aIndex: Int?, wIndex: Int?
        var prior: (time: Double, amps: Double?, watts: Double?)?
        var carry = Data()
        while let block = try handle.read(upToCount: 65536), !block.isEmpty {
            try Task.checkCancellation()
            carry.append(block)
            while let end = carry.firstIndex(of: 10) {
                let line = String(decoding: carry[..<end], as: UTF8.self)
                carry.removeSubrange(...end)
                let parts = line.split(separator: ",", omittingEmptySubsequences: false)
                if column == 0 {
                    series.channels = parts.dropFirst().compactMap { Channel(rawValue: String($0)) }
                    guard parts.first == "elapsed_s", series.channels.count == parts.count-1,
                          !series.channels.isEmpty else { throw JournalError.invalid }
                    let index = channel.flatMap { series.channels.firstIndex(of: $0) }
                    if channel != nil && index == nil && !fallbackToFirstChannel { throw JournalError.invalid }
                    let i = index ?? 0
                    series.channel = series.channels[i]
                    column = i+1
                    if includeTotals {
                        vIndex = parts.firstIndex(of: "VBUS_V")
                        aIndex = parts.firstIndex(of: "IBUS_A")
                        wIndex = parts.firstIndex(of: "Power_W")
                        if aIndex != nil { series.milliampHours = 0 }
                        if wIndex != nil || (vIndex != nil && aIndex != nil) { series.wattHours = 0 }
                    }
                    continue
                }
                guard parts.count == series.channels.count+1, let x = Double(parts[0]), x.isFinite,
                      x >= series.duration, let y = Double(parts[column]), y.isFinite else {
                    throw JournalError.invalid
                }
                if includeTotals {
                    func field(_ index: Int?) throws -> Double? {
                        guard let index else { return nil }
                        guard let value = Double(parts[index]), value.isFinite else { throw JournalError.invalid }
                        return value
                    }
                    let amps = try field(aIndex)
                    var watts = try field(wIndex)
                    if watts == nil, let amps, let volts = try field(vIndex) { watts = amps * volts }
                    if let prior {
                        let dt = x - prior.time
                        if let amps, let a = prior.amps { series.milliampHours? += (amps + a) * dt / 7.2 }
                        if let watts, let w = prior.watts { series.wattHours? += (watts + w) * dt / 7200 }
                    }
                    prior = (x, amps, watts)
                }
                series.count += 1
                series.mean += (y-series.mean) / Double(series.count)
                series.minimum = min(y, series.minimum)
                series.maximum = max(y, series.maximum)
                series.points.append(Point(x,y))
                if let tailLimit {
                    if series.points.count >= 2 * tailLimit { series.points.removeFirst(tailLimit) }
                } else if series.points.count >= 1_000_000 {
                    series.points = envelope(series.points, buckets: 125000)
                }
            }
            guard carry.count < 4096 else { throw JournalError.invalid }
        }
        guard series.count > 0 else { throw JournalError.empty }
        if let tailLimit { series.points = Array(series.points.suffix(tailLimit)) }
        return series
    }
}

public func envelope(_ input: [Point], buckets: Int) -> [Point] {
    guard buckets > 0, input.count > 2*buckets, let first = input.first, let last = input.last else { return input }
    var result = [first]
    for i in 0..<buckets {
        let start = i * input.count / buckets
        let end = (i+1) * input.count / buckets
        var lo = input[start], hi = lo
        for p in input[start..<end] {
            if p.y < lo.y { lo = p }
            if p.y > hi.y { hi = p }
        }
        result.append(contentsOf: lo.x <= hi.x ? [lo,hi] : [hi,lo])
    }
    result.append(last)
    return result
}
