import XCTest
@testable import MeterCore

final class DecoderRegressionTests: XCTestCase {
    private func reply(_ command: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let frame = [0xee, command, UInt8(payload.count)] + payload
        return frame + [UInt8(truncatingIfNeeded: -frame.reduce(0) { $0 + Int($1) }), 0xff]
    }

    func testEverySplitOfBothIdentityFormats() {
        for length in [29, 30] {
            var payload = [UInt8](repeating: 0, count: length)
            payload[1] = 2
            payload[2] = 44
            let offset = length - 15
            payload.replaceSubrange(offset..<(offset+10), with: "ATK-C2 Pro".utf8)
            let packet = reply(1, payload)
            for split in 0...packet.count {
                var decoder = Decoder()
                let first = decoder.receive(Array(packet[..<split]), at: 1)
                let second = decoder.receive(Array(packet[split...]), at: 2)
                let events = first + second
                guard events.count == 1, case .identity("ATK-C2 Pro", "2.4.4") = events[0] else {
                    return XCTFail("Identity length \(length), split at \(split)")
                }
            }
        }
    }

    func testNoiseInvalidLengthsAndBadChecksumsResynchronizeByteByByte() {
        let noise: [UInt8] = [0, 0xff, 0xee, 0xfe, 0, 0xee, 4, 255]
        var broken = reply(3, [0, 1, 4, 0])
        broken[7] ^= 1
        let valid = reply(3, [1, 5, 244, 1])
        var decoder = Decoder()
        var events: [MeterEvent] = []
        for byte in noise + broken + reply(4, [1, 2]) + valid {
            events += decoder.receive([byte], at: 100)
        }
        XCTAssertEqual(events.count, 1)
        guard case .rate(.s500) = events.first else { return XCTFail("Missing valid rate reply") }
    }

    func testAllRateRepliesAndWireIndexesAreStable() {
        let rates = [2, 4, 20, 50, 200, 500, 1000]
        XCTAssertEqual(SampleRate.allCases.map(\.rawValue), rates)
        for (index, hz) in rates.enumerated() {
            var decoder = Decoder()
            // Firmware 2.4.4 reports 10 in byte 2 for the 20 SPS index.
            let value = hz == 20 ? 10 : hz
            let payload: [UInt8] = [hz >= 500 ? 1 : 0, UInt8(index),
                                    UInt8(truncatingIfNeeded: value), UInt8(value >> 8)]
            guard case .rate(let rate) = decoder.receive(reply(3, payload), at: 0).first else {
                return XCTFail("Rejected rate index \(index)")
            }
            XCTAssertEqual(rate.rawValue, hz)
            XCTAssertEqual(Command.setRate(rate).bytes[4], UInt8(index))
        }
    }

    func testPackedChannelsUseIndependentOffsetsAndSignedLimits() {
        var decoder = Decoder()
        decoder.rate = .s1000
        var payload = [UInt8](repeating: 0, count: 57)
        let currents = [0x7fffff, 0x800000, 0xffffff, 0]
        for i in 0..<4 {
            payload[3*i] = UInt8(i+1)
            for j in 0..<3 {
                payload[12+3*i+j] = UInt8(truncatingIfNeeded: currents[i] >> (8*j))
            }
            for j in 0..<4 {
                payload[24+8*j+2*i] = UInt8(i)
                payload[25+8*j+2*i] = UInt8(j+1)
            }
        }
        let samples = decoder.receive(reply(4, payload), at: 2).compactMap { event -> Reading? in
            if case .sample(let s) = event { return s }
            return nil
        }
        XCTAssertEqual(samples.map(\.amps), [83.88607, -83.88608, -0.00001, 0])
        for (i, sample) in samples.enumerated() {
            XCTAssertEqual(sample.volts, Double(i+1)/100000)
            XCTAssertEqual([sample.dp, sample.dm, sample.cc1, sample.cc2],
                           [256, 512, 768, 1024].map { Double($0+i)/1000 })
            XCTAssertEqual(sample.time, 1.997 + Double(i)/1000, accuracy: 1e-10)
        }
    }

    func testEmptyOrInvalidScanResultsAreIgnored() {
        var decoder = Decoder()
        var payload = [UInt8](repeating: 0, count: 58)
        XCTAssertTrue(decoder.receive(reply(6, payload), at: 0).isEmpty)
        payload[1] = 2
        payload[2] = 65
        XCTAssertTrue(decoder.receive(reply(6, payload), at: 1).isEmpty)
        payload[1] = 0
        payload[4] = 66 // after NUL termination
        guard case .result(0, false, "A") = decoder.receive(reply(6, payload), at: 2).first else {
            return XCTFail("Unsupported protocol must stay unsupported")
        }
    }

    func testReadAndStreamCommandsMatchKnownPacketsIncludingPadding() {
        let commands: [(Command, [UInt8])] = [
            (.identity, [238, 1, 2, 0, 0, 15, 255]),
            (.queryRate, [238, 3, 4, 0, 0, 0, 0, 11, 255]),
            (.start, [238, 4, 2, 1, 0, 11, 255]),
            (.stop, [238, 4, 2, 0, 0, 12, 255])
        ]
        for (command, prefix) in commands {
            XCTAssertEqual(command.bytes, prefix + Array(repeating: 0, count: 63-prefix.count))
        }
    }
}
