import Foundation

public struct Accessory: Equatable {
    public let vendor, product: Int
    public let cable: Bool
    public let active: Bool
    private let cableWord: UInt32?
    private let modern: Bool
    public var specification: String { specification(localize: { $0 }) }
    public let revision: Int

    public init?(identity p: PDPacket) {
        guard p.valid, p.type == 15, !p.extended, p.words.count >= 4,
              p.words[0] & 0xffff80df == 0xff008041 else { return nil }
        let identity = p.words[1], kind = (identity >> 27) & 7
        vendor = Int(identity & 65535)
        product = Int(p.words[3] >> 16)
        revision = Int(p.words[3] & 65535)
        cable = p.sop != "SOP"
        active = kind == 4
        if cable {
            guard kind == 3 || kind == 4, p.words.count >= 5 else { return nil }
            cableWord = p.words[4]
        } else {
            guard p.source else { return nil }
            cableWord = nil
        }
        modern = p.header >> 6 & 3 >= 2
    }

    public func specification(localize: (String) -> String) -> String {
        guard let word = cableWord else {
            return localize(vendor == 0x05ac ? "Apple 厂商标识" : "供电端设备")
        }
        let amps = ["默认电流","3 A","5 A","电流未定义"][Int(word >> 5 & 3)]
        let volts = modern ? Int(word >> 9 & 3) * 10 + 20 : 20
        let speed = ["USB 2.0","5 Gbps","10 Gbps","USB4 Gen 3","USB4 Gen 4"]
        let index = Int(word & 7)
        let label = index < speed.count ? speed[index] : localize("速度代码") + " \(index)"
        let type = localize(active ? "主动线缆" : "被动线缆")
        return "\(type) · \(localize(amps)) · \(volts) V · \(label)"
    }
}

public struct LoadPoint: Equatable {
    public let volts, amps: Double
    public init(volts: Double, amps: Double) { self.volts = volts; self.amps = amps }
    public func resistance(to other: LoadPoint) -> Double? {
        let difference = other.amps - amps
        guard volts.isFinite, other.volts.isFinite, amps.isFinite, other.amps.isFinite,
              volts > 0, other.volts > 0, amps >= 0, other.amps >= 0, abs(difference) >= 0.1,
              abs(volts-other.volts) < max(volts,other.volts) * 0.2 else { return nil }
        let result = (volts - other.volts) / difference
        return result.isFinite && result >= 0 ? result : nil
    }
}
