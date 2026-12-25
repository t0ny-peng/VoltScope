import Foundation

public struct OfflineSlot: Identifiable, Equatable, Sendable {
    public let id, count, intervalMS: Int
    public let mAh, Wh: Double
    let width: Int
    private let metadata: [UInt8]

    init(_ bytes: [UInt8]) throws {
        guard bytes.count == 21, (1...2).contains(bytes[0]), bytes[1] < 2, bytes[20] < 2 else { throw OfflineError.invalid }
        func word(_ offset: Int) -> UInt32 {
            bytes[offset..<offset+4].reversed().reduce(0) { ($0 << 8) | UInt32($1) }
        }
        metadata = bytes
        id = Int(bytes[1])
        count = Int(bytes[10]) + 256 * Int(bytes[11])
        intervalMS = Int(word(2))
        mAh = Double(Float(bitPattern: word(12)))
        Wh = Double(Float(bitPattern: word(16))) / 1000
        width = bytes[20] == 0 ? 6 : 4
        guard (1...10000).contains(count), (1...120000).contains(intervalMS),
              mAh.isFinite, Wh.isFinite else { throw OfflineError.invalid }
    }

    func csv(_ bytes: [UInt8]) throws -> Data {
        guard bytes.count == count * width else { throw OfflineError.invalid }
        func value(_ i: Int) -> Int {
            let v = Int(bytes[i]) + Int(bytes[i+1]) * 256
            return width == 4 ? v & 0x7fff : v + Int(bytes[i+2] & 127) * 65536
        }
        var text = "elapsed_s,VBUS_V,IBUS_A,Power_W\n"
        for i in 0..<count {
            let mv = value(i * width), ma = value(i * width + width/2)
            guard mv <= 65000, ma <= 25000 else { throw OfflineError.invalid }
            text += "\(Double(i * intervalMS)/1000),\(Double(mv)/1000),\(Double(ma)/1000),\(Double(mv * ma)/1e6)\n"
        }
        return Data(text.utf8)
    }
}

enum OfflineError: LocalizedError {
    case invalid, changed, timeout
    var errorDescription: String? {
        switch self {
        case .invalid: "离线数据格式或校验不正确，未保存。"
        case .changed: "表内记录有变化，请在仪表上停止记录后重新读取。"
        case .timeout: "读取超时，未保存。请检查 USB 连接。"
        }
    }
}

public enum OfflineResult {
    case list([OfflineSlot]), imported(OfflineSlot, Data), failed(String)
}

struct OfflineTransfer {
    var expected: Int?
    var slots: [OfflineSlot] = []
    var payload = [UInt8]()
    private var buffer = [UInt8]()

    mutating func accept(_ bytes: [UInt8], slot: OfflineSlot?) throws -> Bool {
        buffer += bytes
        while let start = buffer.firstIndex(of: 0xee) {
            buffer.removeFirst(start)
            guard buffer.count >= 3 else { return false }
            let n = Int(buffer[2]) + 4
            guard buffer.count >= n else { return false }
            guard buffer.prefix(n).reduce(0, &+) == 0 else { throw OfflineError.invalid }
            let command = buffer[1], data = Array(buffer[3..<n-1])
            buffer.removeFirst(n)
            if command == 8 && slot == nil {
                guard data.count == 21 || data.count == 42 else { throw OfflineError.invalid }
                for i in stride(from: 0, to: data.count, by: 21) {
                    let total = Int(data[i])
                    guard total <= 2, expected == nil || expected == total else { throw OfflineError.changed }
                    expected = total
                    if total == 0 { continue }
                    let entry = try OfflineSlot(Array(data[i..<i+21]))
                    if let old = slots.first(where: { $0.id == entry.id }) {
                        guard entry == old else { throw OfflineError.changed }
                    } else { slots.append(entry) }
                    guard slots.count <= total else { throw OfflineError.invalid }
                }
            } else if command == 9, let slot {
                guard !data.isEmpty, payload.count + data.count <= slot.count * slot.width else { throw OfflineError.invalid }
                payload += data
            }
        }
        buffer.removeAll(keepingCapacity: true)
        if let slot { return payload.count == slot.count * slot.width }
        return expected == slots.count
    }
}
