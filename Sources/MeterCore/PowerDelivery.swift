import Foundation

public struct PDPacket: Sendable {
    public let sample: Int
    public let sop: String
    public let header: UInt16
    public let words: [UInt32]
    public let valid: Bool
    public var id: Int { Int(header >> 9 & 7) }
    public var type: Int { Int(header & 31) }
    public var extended: Bool { header & 0x8000 != 0 }
    public var source: Bool { header & 0x100 != 0 }
    public var title: String {
        if extended { return "Extended \(type)" }
        if words.isEmpty {
            let control = [1:"GoodCRC",2:"GotoMin",3:"Accept",4:"Reject",5:"Ping",6:"PS_RDY",
                           7:"Get_Source_Cap",8:"Get_Sink_Cap",9:"DR_Swap",10:"PR_Swap",
                           11:"VCONN_Swap",12:"Wait",13:"Soft_Reset",16:"Not_Supported"]
            return control[type] ?? "Control \(type)"
        }
        return [1:"Source_Capabilities",2:"Request",3:"BIST",4:"Sink_Capabilities",
                6:"Alert",9:"EPR_Request",15:"Vendor_Defined"][type] ?? "Data \(type)"
    }
    public var hex: String {
        ([String(format:"%04X",header)] + words.map { String(format:"%08X",$0) }).joined(separator:"  ")
    }
    public var requestedIndex: Int? {
        guard valid, !extended, sop == "SOP", type == 2, let word = words.first else { return nil }
        return Int(word >> 28 & 15)
    }
    public static func profile(_ word: UInt32) -> String {
        profile(word, localize: { $0 })
    }

    public static func profile(_ word: UInt32, localize: (String) -> String) -> String {
        func scaled(_ offset: Int, _ mask: UInt32, _ factor: Double) -> Double {
            Double((word >> offset) & mask) * factor
        }
        let current = scaled(0,1023,0.01)
        switch word >> 30 {
        case 0: return localize("固定") + String(format:"  %.2f V  %.2f A",scaled(10,1023,0.05),current)
        case 1: return localize("电池") + String(format:"  %.2f–%.2f V  %.2f W",scaled(10,1023,0.05),scaled(20,1023,0.05),scaled(0,1023,0.25))
        case 2: return localize("可变") + String(format:"  %.2f–%.2f V  %.2f A",scaled(10,1023,0.05),scaled(20,1023,0.05),current)
        default:
            switch word >> 28 & 3 {
            case 0: return String(format:"PPS  %.1f–%.1f V  %.2f A",scaled(8,255,0.1),scaled(17,255,0.1),scaled(0,127,0.05))
            case 1: return String(format:"AVS  %.1f–%.1f V  %.0f W",scaled(8,255,0.1),scaled(17,511,0.1),scaled(0,255,1))
            default: return String(format:"APDO  %08X",word)
            }
        }
    }
}

// Decode CC transitions continuously across USB frames. A long idle gap
// separates bursts. Validity requires the PD packet CRC and end symbol.
struct PDDecoder {
    var hz: Int
    private var level: Bool?
    private var cursor = 0
    private var edge: Int?
    private var start = 0
    private var half = false
    private var bits = [UInt8]()
    private static let symbols: [UInt8] = [30,9,20,21,10,11,14,15,18,19,22,23,26,27,28,29]
    init(hz: Int) { self.hz = hz }

    mutating func push(_ payload: [UInt8]) -> [PDPacket] {
        var packets = [PDPacket]()
        let gap = hz / 200000
        let pivot = hz / 400000
        for byte in payload {
            for b in 0..<8 {
                let next = byte & (1 << b) != 0
                if let last = edge, cursor - last > gap {
                    if let packet = decode() { packets.append(packet) }
                    bits.removeAll(keepingCapacity: true)
                    edge = nil
                    half = false
                }
                if let level, next != level {
                    if let last = edge {
                        if cursor - last >= pivot {
                            bits.append(0)
                            half = false
                        } else {
                            if half { bits.append(1) }
                            half.toggle()
                        }
                    } else { start = cursor }
                    edge = cursor
                    if bits.count > 700 { bits.removeAll(keepingCapacity: true); edge = nil; half = false }
                }
                level = next
                cursor += 1
            }
        }
        return packets
    }

    static func crc(_ bytes: [UInt8]) -> UInt32 {
        var c = UInt32.max
        for byte in bytes {
            c ^= UInt32(byte)
            for _ in 0..<8 { c = (c >> 1) ^ ((c & 1 == 0) ? 0 : 0xedb88320) }
        }
        return ~c
    }
    private func decode() -> PDPacket? {
        guard bits.count >= 80 else { return nil }
        func symbol(_ offset: Int) -> UInt8 {
            bits[offset..<offset+5].reversed().reduce(0) { $0 << 1 | $1 }
        }
        for i in 0...min(100, bits.count-80) where symbol(i) == 24 {
            let sop: String
            switch (symbol(i+5),symbol(i+10),symbol(i+15)) {
            case (24,24,17): sop = "SOP"
            case (24,6,6): sop = "SOP′"
            case (6,24,6): sop = "SOP″"
            default: continue
            }
            var offset = i + 20
            var bytes = [UInt8]()
            while bytes.count < 2 || bytes.count < 6 + Int((bytes[1] >> 4) & 7) * 4 {
                guard offset+10 <= bits.count,
                      let lo = Self.symbols.firstIndex(of: symbol(offset)),
                      let hi = Self.symbols.firstIndex(of: symbol(offset+5)) else { return nil }
                bytes.append(UInt8(lo + hi * 16))
                offset += 10
            }
            func word(_ index: Int) -> UInt32 {
                bytes[index..<index+4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
            }
            let end = bytes.count-4
            let valid = offset+5 <= bits.count && symbol(offset) == 13 && word(end) == Self.crc(Array(bytes[..<end]))
            return PDPacket(sample: start, sop: sop, header: UInt16(bytes[0]) | UInt16(bytes[1]) << 8,
                            words: stride(from: 2, to: end, by: 4).map(word), valid: valid)
        }
        return nil
    }
}
