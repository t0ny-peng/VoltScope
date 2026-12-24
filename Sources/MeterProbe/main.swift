import Foundation
import MeterCore

let link = C2USB()
let verify = CommandLine.arguments.contains("--rates")
var sequence = SampleRate.allCases
var original: SampleRate?
var expected: SampleRate?
var count = 0
var start = 0.0
var last = 0.0
var success = false
var changing = false
var valid = true
for await event in link.open() {
    switch event {
    case let .identity(name, fw): print(name, fw)
    case let .rate(rate):
        print("Device reports", rate.rawValue, "SPS")
        if original == nil {
            original = rate
            sequence.removeAll { $0 == rate }
            sequence.append(rate)
        }
        if let expected, rate != expected { valid = false }
        expected = rate
        count = 0
        changing = false
    case let .rateFailed(text): print(text); valid = false
    case let .sample(s):
        guard !changing else { continue }
        if count == 0 { start = s.time }
        if s.time <= last { valid = false }
        last = s.time
        count += 1
        if verify, let active = expected {
            if s.time-start >= 1.5 {
                let hz = Double(count-1)/(s.time-start)
                print(count, "samples, measured", hz, "SPS")
                if abs(hz/Double(active.rawValue)-1) > 0.1 { valid = false }
                changing = true
                if sequence.isEmpty {
                    success = valid && active == original
                    link.disconnect()
                } else {
                    let target = sequence.removeFirst()
                    expected = target; link.setRate(target)
                }
            }
        } else {
            print(s.time,s.volts,s.amps,s.watts)
            if count >= 8 { success = true; changing = true; link.disconnect() }
        }
    case let .closed(reason): print(reason)
    default: break
    }
}
exit(success ? 0 : 1)
