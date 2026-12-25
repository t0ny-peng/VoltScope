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

struct ManualPD {
    enum Phase { case query, checking, sent, finished }
    enum Action: Equatable { case select(FixedPD), finish(String) }
    let target: FixedPD
    private(set) var phase = Phase.query
    private var timer: Double
    private var guardState = ScanGuard()
    private var last: Double?
    init(_ target: FixedPD, at time: Double) { self.target = target; timer = time }

    private mutating func finish(_ text: String) -> Action {
        phase = .finished
        return .finish(text)
    }

    // A USB read can contain several measurements. Never commit a voltage
    // change until every sample in that transfer has passed the checks.
    mutating func process(_ events: [MeterEvent], now: Double) -> Action? {
        guard phase != .finished else { return nil }
        if events.isEmpty { return advance(nil, now: now) }
        for event in events {
            if let action = advance(event, now: now) { return action }
        }
        if phase == .checking, guardState.ready(at: now) {
            phase = .sent
            timer = now
            return .select(target)
        }
        return nil
    }

    private mutating func advance(_ event: MeterEvent?, now: Double) -> Action? {
        guard phase != .finished else { return nil }
        guard now >= timer, now - timer <= 6 else {
            return finish("PD 操作超时，输出状态未知。请勿接入负载。")
        }
        if case let .pdResponse(response) = event {
            guard response.accepted else { return finish("仪表拒绝了 PD 请求。") }
            if phase == .sent {
                guard response.selected == target.code else { return finish("未确认目标档位，请核对仪表。") }
                return finish("仪表报告已选 \(target.rawValue) V。请核对实际电压，严禁接入负载。")
            }
            guard phase == .query, response.mask & (UInt64(1) << target.code) != 0 else {
                return finish("仪表未明确支持所选固定档，已取消调压。")
            }
            timer = now
            phase = .checking
        } else if case let .sample(s) = event, phase != .sent {
            guard (4...5.5).contains(s.volts), abs(s.amps) < 0.005, now >= s.time,
                  now-s.time < 1.25, last.map({ s.time > $0 && s.time - $0 < 1.25 }) ?? true else {
                return finish("电压、电流或采样连续性不符合条件，已取消调压。")
            }
            last = s.time
            if phase == .checking, s.time >= timer {
                guardState.observe(s)
            }
        } else if let event {
            switch event {
            case .result, .capture, .rate, .closed, .identity:
                return finish("仪表状态变更，已中止手动操作。请核对实际电压。")
            default: break
            }
        }
        return nil
    }
}
