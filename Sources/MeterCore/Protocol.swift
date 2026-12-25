import Foundation

public enum Channel: String, CaseIterable, Identifiable, Sendable {
    case voltage = "VBUS_V", current = "IBUS_A", power = "Power_W"
    case dp = "DP_V", dm = "DM_V", cc1 = "CC1_V", cc2 = "CC2_V"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .voltage: "电压"
        case .current: "电流"
        case .power: "功率"
        case .dp: "D+"
        case .dm: "D−"
        case .cc1: "CC1"
        case .cc2: "CC2"
        }
    }
    public var unit: String { self == .current ? "A" : self == .power ? "W" : "V" }
    public static let primary: [Channel] = [.voltage, .current, .power]
}

public struct Reading {
    public let time: Double // monotonic seconds on this host
    public let volts, amps, dp, dm, cc1, cc2: Double
    public var watts: Double { volts * amps }
    public subscript(channel: Channel) -> Double {
        switch channel {
        case .voltage: volts
        case .current: amps
        case .power: watts
        case .dp: dp
        case .dm: dm
        case .cc1: cc1
        case .cc2: cc2
        }
    }
}

public enum SampleRate: Int, CaseIterable {
    case s2 = 2, s4 = 4, s20 = 20, s50 = 50, s200 = 200, s500 = 500, s1000 = 1000
    var index: UInt8 { UInt8(Self.allCases.firstIndex(of: self)!) }
    var slots: Int { rawValue >= 500 ? 4 : 1 }
}

public enum MeterEvent {
    case rate(SampleRate)
    case rateFailed(String)
    case identity(String, String)
    case sample(Reading)
    case passive(String)
    case result(Int, Bool, String)
    case scanSent, scanDenied
    case pdResponse(PDResponse), manualFeedback(String)
    case offline(OfflineResult)
    case capture(Bool, Int), packet(PDPacket)
    case closed(String)
}

// The UI and journal operate on decoded events only. A BLE provider can
// implement its own registration and packet format behind this interface.
public protocol MeterTransport: AnyObject {
    var label: String { get }
    var supportsScan: Bool { get }
    var sampleRates: [SampleRate] { get }
    func setRate(_ rate: SampleRate)
    func open() -> AsyncStream<MeterEvent>
    func disconnect()
    func requestConfirmedScan()
}

public extension MeterTransport {
    var sampleRates: [SampleRate] { [] }
    func setRate(_ rate: SampleRate) {}
}

public struct ScanGuard {
    private var since: Double?
    private var last: Double?
    public init() {}
    public mutating func observe(_ r: Reading) {
        guard abs(r.amps) < 0.005, (0...5.5).contains(r.volts) else {
            self = ScanGuard()
            return
        }
        if let previous = last, r.time - previous > 1.25 { since = nil }
        since = since ?? r.time
        last = r.time
    }
    public func ready(at now: Double) -> Bool {
        guard let since, let last else { return false }
        return last - since >= 3 && (0...1.25).contains(now - last)
    }
}

enum Command {
    case pdQuery, selectPD(FixedPD)
    case sniff(Bool)
    case directory, download(OfflineSlot)
    case identity, start, stop, scan, queryRate, setRate(SampleRate)
    var bytes: [UInt8] {
        let body: [UInt8]
        switch self {
        case .pdQuery: body = [5,6,1,0,0,0,0,0]
        case .selectPD(let profile):
            let mv = profile.rawValue * 1000
            body = [5,6,2,0,profile.code,UInt8(truncatingIfNeeded:mv),UInt8(mv >> 8),1]
        case .sniff(let enabled): body = [12,2,enabled ? 1 : 0,0]
        case .directory: body = [8,2,0,5]
        case .download(let slot): body = [9,4,0,UInt8(slot.id),UInt8(truncatingIfNeeded: slot.count),UInt8(slot.count >> 8)]
        case .queryRate: body = [3,4,0,0,0,0]
        case .setRate(let value): body = [3,4,1,value.index,0,0]
        case .identity: body = [1,2,0,0]
        case .start: body = [4,2,1,0]
        case .stop: body = [4,2,0,0]
        case .scan: body = [6,4,1,0,0,0]
        }
        var frame = [0xee] as [UInt8]
        frame += body
        frame += [0 &- frame.reduce(0, &+), 0xff]
        return frame + Array(repeating: 0, count: 63 - frame.count)
    }
}

struct Decoder {
    private var pd: PDDecoder?
    var rate: SampleRate = .s2
    private var lastTime: Double?
    private var buffer: [UInt8] = []
    mutating func receive(_ chunk: [UInt8], at time: Double) -> [MeterEvent] {
        buffer += chunk
        var events: [MeterEvent] = []
        while let start = buffer.firstIndex(of: 0xee) {
            buffer.removeFirst(start)
            guard buffer.count >= 3 else { return events }
            let size = Int(buffer[2]) + 4
            guard size <= 63, [1,3,4,5,6,12,13,0x19].contains(buffer[1]) else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= size else { return events }
            guard buffer.prefix(size).reduce(0, &+) == 0 else {
                buffer.removeFirst()
                continue
            }
            let data = Array(buffer[3..<(size-1)])
            if buffer[1] == 12 && data.count == 6 {
                let hz = data[2...].reversed().reduce(0) { $0 * 256 + Int($1) }
                let on = data[0] == 1 && (1200000...12000000).contains(hz)
                pd = on ? PDDecoder(hz: hz) : nil
                events.append(.capture(on,hz))
            } else if buffer[1] == 13, data.count == 59 {
                if let packets = pd?.push(data) { events += packets.map(MeterEvent.packet) }
            } else if buffer[1] == 4 && data.count == 57 {
                // The last sample is stamped on receipt. Fit earlier samples
                // into the preceding interval if the host delivered frames in bursts.
                let previous = lastTime ?? (time - Double(rate.slots)/Double(rate.rawValue))
                let end = max(time, previous + 0.000001)
                let dt = min(1/Double(rate.rawValue), (end-previous)/Double(rate.slots))
                for slot in 0..<rate.slots {
                    let t = end - dt * Double(rate.slots-1-slot)
                    if let event = decode(4, data, t, slot) { events.append(event) }
                }
                lastTime = end
            } else if let event = decode(buffer[1], data, time, 0) {
                events.append(event)
            }
            buffer.removeFirst(size)
        }
        buffer.removeAll(keepingCapacity: true)
        return events
    }

    private func decode(_ code: UInt8, _ d: [UInt8], _ time: Double, _ slot: Int) -> MeterEvent? {
        func string(_ bytes: ArraySlice<UInt8>) -> String {
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func u16(_ n: Int) -> Int { Int(d[n]) | Int(d[n+1]) << 8 }
        func u24(_ n: Int) -> Int { u16(n) | Int(d[n+2]) << 16 }
        func mv(_ n: Int) -> Double { Double(u16(n)) / 1000 }
        switch (code, d.count) {
        case (1, 29...30):
            let name = d.count - 15
            return .identity(string(d[name..<(name+12)]), "\(d[1]).\(d[2]/10).\(d[2]%10)")
        case (3, 4) where d[0] <= 1 && Int(d[1]) < SampleRate.allCases.count:
            return .rate(SampleRate.allCases[Int(d[1])])
        case (4, 57):
            let offset = slot * 2
            let signed = (u24(12+3*slot) ^ 0x800000) - 0x800000
            return .sample(Reading(time: time, volts: Double(u24(3*slot))/100000,
                                   amps: Double(signed)/100000, dp: mv(24+offset), dm: mv(32+offset),
                                   cc1: mv(40+offset), cc2: mv(48+offset)))
        case (5, 21...22): return PDResponse(d).map(MeterEvent.pdResponse)
        case (6, 58) where d[1] <= 1:
            let text = string(d[2...])
            return text.isEmpty ? nil : .result(Int(d[0]), d[1] == 1, text)
        case (0x19, 55):
            // FW 2.4.4 uses NUL-padded strings and a final status byte.
            let labels = d.dropLast().split(separator: 0).map(string).filter {
                let value = $0.trimmingCharacters(in: CharacterSet(charactersIn: "- "))
                return !value.isEmpty && value != "NA" && value != "Protocols"
            }
            return .passive(labels.isEmpty ? "未识别" : labels.joined(separator: " · "))
        default: return nil
        }
    }
}
