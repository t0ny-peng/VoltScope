import Foundation

// Meter profile codes, not PDO positions. No programmable or EPR requests.
public enum FixedPD: Int, CaseIterable, Sendable {
    case v5 = 5, v9 = 9, v12 = 12, v15 = 15, v20 = 20
    var code: UInt8 {
        switch self {
        case .v5: 7
        case .v9: 11
        case .v12: 14
        case .v15: 15
        case .v20: 18
        }
    }
}

public struct PDResponse {
    let accepted: Bool
    let mask: UInt64
    let selected: UInt8?
    init?(_ p: [UInt8]) {
        guard (21...22).contains(p.count), p[0] == 0, p[1] <= 1 else { return nil }
        accepted = p[1] == 1
        mask = p[2...9].reversed().reduce(0) { $0 << 8 | UInt64($1) }
        selected = p.count == 22 ? p[21] : nil
    }
}

/// A PD session belongs to one open USB connection. Only the transport
/// can promote a requested output to a verified one.
public enum PDStatus: Equatable, Sendable {
    case idle, connecting
    case stabilizing([FixedPD], FixedPD)
    case ready([FixedPD], FixedPD)
    case selecting(FixedPD)
    case ended(String)

    public var active: Bool {
        switch self {
        case .idle, .ended: false
        default: true
        }
    }
    public var profiles: [FixedPD] {
        switch self {
        case .ready(let list,_), .stabilizing(let list,_): list
        default: []
        }
    }
}

public protocol PDTransport: MeterTransport {
    func connectPD()
    func requestConfirmedPD(_ target: FixedPD)
    func endPD()
}

public extension FixedPD {
    func matches(_ volts: Double) -> Bool {
        abs(volts - Double(rawValue)) <= Double(rawValue) * 0.05
    }
}

extension PDResponse {
    var fixed: [FixedPD] {
        FixedPD.allCases.filter { mask & (UInt64(1) << $0.code) != 0 }
    }
}

struct ManualPD {
    private(set) var status = PDStatus.connecting
    private var profiles = [FixedPD]()
    private var previous = FixedPD.v5
    private var since: Double
    private var stableSince: Double?
    private var last: Double?
    private var recheckingRate = false

    init(at time: Double) { since = time }

    mutating func end(_ message: String) {
        status = .ended(message)
        profiles = []
    }

    func canPauseSampling(at now: Double) -> Bool {
        guard case .ready = status, let last else { return false }
        return (0...1.25).contains(now - last)
    }

    // Stopping the measurement stream creates a deliberate gap. Discard the
    // old stability window and require fresh samples at the same voltage.
    mutating func resumeSampling(at now: Double) {
        guard case .ready(let list, let target) = status else { return }
        previous = target
        since = now
        last = nil
        stableSince = nil
        recheckingRate = true
        status = .stabilizing(list,target)
    }

    // Called by the USB worker after processing the entire transfer containing
    // the first fresh sample after the user's confirmation. Never auto-select.
    mutating func select(_ target: FixedPD, confirmedAt: Double, now: Double) -> Bool {
        guard case .ready(let list, let current) = status,
              list.contains(target), target != current,
              let last, last >= confirmedAt, (0...1.25).contains(now - last),
              (0...2).contains(now - confirmedAt) else { return false }
        previous = current
        status = .selecting(target)
        since = now
        stableSince = nil
        return true
    }

    mutating func process(_ events: [MeterEvent], now: Double) {
        guard status.active else { return }
        guard now >= since else { return end("时钟异常，已停止控制。") }
        switch status {
        case .connecting, .selecting:
            if now - since > 8 { return end("仪表未及时确认请求，输出状态未知。") }
        case .stabilizing:
            if now - since > 10 { return end("电压或空载电流未稳定，已停止控制。") }
        case .ready:
            guard let last, now - last <= 1.25 else { return end("实时读数中断，档位已失效。") }
        default: return
        }
        for event in events {
            switch event {
            case .pdResponse(let response):
                guard response.accepted else { return end("仪表拒绝了 PD 请求。") }
                let expected: FixedPD
                switch status {
                case .connecting:
                    profiles = response.fixed
                    guard profiles.contains(.v5),
                          response.selected == nil || response.selected == 255 || response.selected == FixedPD.v5.code
                    else { return end("未确认默认 5 V 档位，请检查充电器和表端状态。") }
                    expected = .v5
                case .selecting(let target):
                    guard response.selected == target.code, response.fixed.contains(target) else {
                        return end("仪表回报的档位与请求不符，已停止控制。")
                    }
                    profiles = response.fixed
                    expected = target
                default: return end("收到额外的 PD 应答，请检查表端。")
                }
                status = .stabilizing(profiles,expected)
                since = now
                stableSince = nil
            case .sample(let sample):
                guard (0...1.25).contains(now - sample.time),
                      last.map({ sample.time > $0 && sample.time - $0 <= 1.25 }) ?? true else {
                    return end("采样不连续，已停止控制。")
                }
                last = sample.time
                let unloaded = abs(sample.amps) < 0.005
                let limit: Int
                switch status {
                case .connecting: limit = 5
                case .selecting(let t): limit = max(previous.rawValue,t.rawValue)
                case .stabilizing(_,let t):
                    limit = max(previous.rawValue,t.rawValue)
                    if recheckingRate && (!unloaded || !t.matches(sample.volts)) {
                        return end("切换采样率后读数异常，已停止 PD 控制。")
                    }
                    // Connection can briefly cycle through zero. No command
                    // is allowed until three uninterrupted seconds qualify.
                    if sample.time >= since && t.matches(sample.volts) && unloaded {
                        let first = stableSince ?? sample.time
                        stableSince = first
                        if sample.time - first >= 3 {
                            recheckingRate = false
                            status = .ready(profiles,t)
                        }
                    } else { stableSince = nil }
                case .ready(_,let t):
                    guard unloaded, t.matches(sample.volts) else {
                        return end("电流达到 5 mA 或电压偏离当前档位，已停止控制。")
                    }
                    limit = t.rawValue
                default: return
                }
                if !(0...Double(limit)*1.05).contains(sample.volts) {
                    return end("电压超出预期范围，请立即断开充电器。")
                }
            case .passive: break
            default: return end("仪表状态变化，已停止控制。")
            }
        }
    }
}
