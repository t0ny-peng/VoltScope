import Foundation

// C2 BLE replies are fragmented notifications, independent of USB framing.
public struct BluetoothFrames {
    private var bytes: [UInt8] = []
    public init() {}
    public enum Query: UInt8 {
        case register = 0, version = 1, reading = 4
        public var packet: Data {
            let id: [UInt8] = self == .register ? [255,255] : [10,3]
            let body = [0xaf] + id + [rawValue, 0]
            return Data(body + [0 &- body.reduce(0, &+)])
        }
    }

    public mutating func receive(_ chunk: Data) -> [(Query, [UInt8])] {
        bytes.append(contentsOf: chunk)
        var result = [(Query,[UInt8])]()
        while let offset = bytes.firstIndex(of: 0xdf) {
            bytes.removeFirst(offset)
            guard bytes.count >= 5 else { return result }
            let length = 6 + Int(bytes[4])
            guard bytes.count >= length else { return result }
            guard bytes.prefix(length).reduce(0, &+) == 0 else { bytes.removeFirst(); continue }
            if let command = Query(rawValue: bytes[3]),
               command == .register || (bytes[1] == 10 && bytes[2] == 3) {
                result.append((command, Array(bytes[5..<(length-1)])))
            }
            bytes.removeFirst(length)
        }
        bytes.removeAll(keepingCapacity: true)
        return result
    }

    public static func latest(_ p: [UInt8], at time: Double) -> Reading? {
        guard p.count == 199 else { return nil }
        func word(_ i: Int) -> Int { Int(p[i]) | Int(p[i+1]) << 8 }
        func three(_ i: Int) -> Int { word(i) | Int(p[i+2]) << 16 }
        func line(_ i: Int) -> Double { Double(word(i))/1000 }
        let signed = (three(114) ^ 0x800000) - 0x800000
        return Reading(time: time, volts: Double(three(84))/1e5, amps: Double(signed)/1e5,
                       dp: line(135), dm: line(155), cc1: line(175), cc2: line(195))
    }
}
