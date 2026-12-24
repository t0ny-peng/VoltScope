import XCTest
@testable import MeterCore

final class ProtocolTests: XCTestCase {
    // Captured from a C2 Pro 2.4.4, including stale slots 1...3.
    let frame = """
    ee 04 39 94 f3 07 63 e4 07 63 e4 07 e0 ea 07 53 23 00 78 4a 00 78 4a 00 b5 5c 00 dd 0b d3 0b d3 0b ad 0b 1b 00 08 00 08 00 09 00 00 00 00 00 00 00 00 00 90 06 8c 06 85 06 85 06 01 00 ff 00
    """.split(separator:" ").map { UInt8($0,radix:16)! }

    func testCaptureAndFragmentation() {
        var decoder = Decoder()
        XCTAssertTrue(decoder.receive(Array(frame.prefix(29)),at:0).isEmpty)
        let events = decoder.receive(Array(frame.dropFirst(29))+frame,at:1)
        XCTAssertEqual(events.count,2)
        guard case .sample(let s) = events.first else { return XCTFail() }
        XCTAssertEqual(s.volts,5.21108)
        XCTAssertEqual(s.amps,0.09043)
        XCTAssertEqual(s.dp,3.037)
        XCTAssertEqual(s.dm,0.027)
        XCTAssertEqual(s.cc1,0)
        XCTAssertEqual(s.cc2,1.68)
        XCTAssertEqual(s.watts,5.21108*0.09043,accuracy:1e-10)
    }
    func testPassiveProtocolPlaceholders() {
        func packet(_ label: String) -> [UInt8] {
            var bytes: [UInt8] = [238,25,55]
            for value in ["Protocols","---NA---", label] {
                bytes += Array(value.utf8) + Array(repeating:0,count:18-value.utf8.count)
            }
            bytes.append(25)
            bytes += [0 &- bytes.reduce(0,&+),255]
            return bytes
        }
        var decoder = Decoder()
        guard case .passive("未识别") = decoder.receive(packet("---NA---"),at:0).first,
              case .passive("PD3.0") = decoder.receive(packet("PD3.0"),at:1).first else { return XCTFail() }
    }
    func testCorruptionAndSignExtension() {
        var decoder = Decoder()
        var invalid = frame
        invalid[5] ^= 1
        var reverse = frame
        reverse[15...17] = [255,255,255]
        reverse[60] = 0 &- reverse.prefix(60).reduce(0,&+)
        let events = decoder.receive(invalid+reverse,at:2)
        XCTAssertEqual(events.count,1)
        guard case .sample(let s) = events.first else { return XCTFail() }
        XCTAssertEqual(s.amps,-0.00001)
    }
    func testOnlyExplicitScanSwitchesVoltage() {
        XCTAssertEqual(Command.identity.bytes[1],1)
        XCTAssertEqual(Command.start.bytes[1],4)
        XCTAssertEqual(Command.stop.bytes[1],4)
        XCTAssertEqual(Array(Command.scan.bytes.prefix(9)),[238,6,4,1,0,0,0,7,255])
        XCTAssertEqual(Command.scan.bytes.count,63)
        var decoder = Decoder()
        var reply: [UInt8] = [238,6,58,2,1] + Array("QC2.0: 12V".utf8)
        reply += Array(repeating:0,count:61-reply.count)
        reply += [0 &- reply.reduce(0,&+),255]
        guard case .result(2,true,"QC2.0: 12V") = decoder.receive(reply,at:0).first else { return XCTFail() }
    }
    func sample(_ t:Double, _ current:Double = 0, _ volts:Double = 5) -> Reading {
        Reading(time:t, volts:volts, amps:current, dp:0,dm:0,cc1:0,cc2:0)
    }
    func testScanFailsClosed() {
        var gate = ScanGuard()
        XCTAssertFalse(gate.ready(at:0))
        for i in 0...3 { gate.observe(sample(Double(i))) }
        XCTAssertTrue(gate.ready(at:3))
        XCTAssertFalse(gate.ready(at:5))
        gate.observe(sample(6))
        XCTAssertFalse(gate.ready(at:6))
        for i in 7...10 { gate.observe(sample(Double(i))) }
        gate.observe(sample(10.1,-0.005))
        XCTAssertFalse(gate.ready(at:10.1))
        for i in 11...14 { gate.observe(sample(Double(i))) }
        gate.observe(sample(14.1,0,9))
        XCTAssertFalse(gate.ready(at:14.1))
    }
    func testJournal() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:path) }
        XCTAssertThrowsError(try Journal(directory:path,channels:[]))
        let writer = try Journal(directory:path,channels:[.current,.power])
        try writer.append(sample(5,0.5))
        try writer.append(sample(5.5,-0.25))
        try writer.finish()
        XCTAssertEqual(try String(contentsOf:writer.url,encoding:.utf8).components(separatedBy:"\n").first,"elapsed_s,IBUS_A,Power_W")
        let values = try Series.read(writer.url,channel:.power)
        XCTAssertEqual(values.count,2)
        XCTAssertEqual(values.duration,0.5)
        XCTAssertEqual(values.mean,0.625)
        XCTAssertEqual(values.maximum,2.5)
        XCTAssertEqual(values.minimum,-1.25)
        XCTAssertThrowsError(try Series.read(writer.url,channel:.voltage))
    }
    func testSpikesSurviveOverview() {
        let input = (0..<5000).map { Point(Double($0),$0 == 199 ? 999 : 2) }
        let output = envelope(input,buckets:25)
        XCTAssertTrue(output.contains { $0.y == 999 })
        XCTAssertEqual(output.first?.x,0)
        XCTAssertEqual(output.last?.x,4999)
    }
}

extension ProtocolTests {
    func testRateCommandsAndReplyFlags() {
        let high: [UInt8] = [238,3,4,1,6,232,3,25,255]
        let low: [UInt8] = [238,3,4,0,0,2,0,9,255]
        var decoder = Decoder()
        guard case .rate(.s1000) = decoder.receive(high, at:0).first,
              case .rate(.s2) = decoder.receive(low, at:0).first else { return XCTFail() }
        for (i,r) in SampleRate.allCases.enumerated() {
            let request = Command.setRate(r).bytes
            XCTAssertEqual(Array(request.prefix(7)), [238,3,4,1,UInt8(i),0,0])
            XCTAssertEqual(request.prefix(8).reduce(0,&+),0)
        }
        XCTAssertTrue(decoder.receive([238,3,4,0,7,0,0,4,255],at:1).isEmpty)
    }
    func testPackedFramesAndMonotoneTimes() {
        for r in SampleRate.allCases {
            var decoder = Decoder()
            decoder.rate = r
            let samples = decoder.receive(frame+frame,at:10).compactMap { event -> Reading? in
                if case .sample(let s) = event { return s }
                return nil
            }
            XCTAssertEqual(samples.count,r.rawValue < 500 ? 2 : 8)
            for i in 1..<samples.count { XCTAssertGreaterThan(samples[i].time,samples[i-1].time) }
            if samples.count == 8 {
                XCTAssertEqual(samples[1].volts,Double(0x07e463)/1e5)
                XCTAssertEqual(samples[3].amps,Double(0x005cb5)/1e5)
                XCTAssertEqual(samples[3].dp,2.989)
                XCTAssertEqual(samples[3].time-samples[0].time,3/Double(r.rawValue),accuracy:1e-9)
            }
        }
    }
    func testTimeSelectionAndZoom() {
        let full = 0.0...10.0
        XCTAssertEqual(full.fitting(start:-2,length:4),0...4)
        XCTAssertEqual(full.fitting(start:9,length:4),6...10)
        XCTAssertEqual(full.zoom(around:4,factor:0.5,within:full),2...7)
        XCTAssertEqual(full.zoom(around:0,factor:2,within:full),full)
        let values = [Point(0,4),Point(0.2,9),Point(0.4,-2),Point(0.6,1)]
        XCTAssertEqual(values.nearest(0.32)?.y,-2)
        let stats = TraceStats(values.slice(0.2...0.4))
        XCTAssertEqual(stats?.mean,3.5)
        XCTAssertEqual(stats?.high,9)
        XCTAssertEqual(stats?.low,-2)
        XCTAssertNil(TraceStats(values.slice(0.3...0.35)))
    }
}
