import XCTest
@testable import MeterCore

final class AnalysisTests: XCTestCase {
    func testRippleSineAndDC() throws {
        let signal = (0..<1024).map { i in
            Point(Double(i)/1024, 5 + 0.01*sin(Double(i)*Double.pi/8))
        }
        let r = try XCTUnwrap(Ripple(signal))
        XCTAssertEqual(r.peakHz,64)
        XCTAssertEqual(r.spectrum[64],10,accuracy:1e-7)
        XCTAssertEqual(r.peakToPeak,20,accuracy:1e-7)
        XCTAssertEqual(r.rms,10/sqrt(2),accuracy:1e-7)
        let dc = try XCTUnwrap(Ripple(signal.map { Point($0.x,5) }))
        XCTAssertNil(dc.peakHz)
        XCTAssertEqual(dc.peakToPeak,0)
        XCTAssertNil(Ripple(Array(signal.prefix(5))))
        XCTAssertNil(Ripple(signal.map { Point($0.x < 0.5 ? $0.x : $0.x+3, $0.y) }))
    }
    func testFullRateTail() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let csv = "elapsed_s,VBUS_V\n" + (0..<100).map { "\($0),\($0%2)\n" }.joined()
        try Data(csv.utf8).write(to:file)
        let series = try Series.read(file,channel:.voltage,tailLimit:16)
        XCTAssertEqual(series.points.map(\.x), (84..<100).map(Double.init))
        XCTAssertEqual(series.count,100)
    }
    private func sample(_ t: Double, amps: Double = 0, volts: Double = 5) -> MeterEvent {
        .sample(Reading(time:t,volts:volts,amps:amps,dp:0,dm:0,cc1:0,cc2:0))
    }
    private let all: [FixedPD] = [.v5,.v9,.v12,.v15,.v20]
    private func reply(mask: UInt64 = 0x0104c8ac, selected: UInt8 = 255, ok: Bool = true) -> MeterEvent {
        var p = [UInt8](repeating:0,count:22)
        p[1] = ok ? 1 : 0
        for i in 0..<8 { p[i+2] = UInt8(truncatingIfNeeded:mask >> (8*i)) }
        p[21] = selected
        return .pdResponse(PDResponse(p)!)
    }
    private func ready(mask: UInt64 = 0x0104c8ac) -> ManualPD {
        var pd = ManualPD(at:0)
        pd.process([reply(mask:mask)],now:0)
        for t in 0...3 { pd.process([sample(Double(t))],now:Double(t)) }
        return pd
    }
    private func assertEnded(_ pd: ManualPD, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(pd.status.active,file:file,line:line)
        XCTAssertTrue(pd.status.profiles.isEmpty,file:file,line:line)
    }

    func testZeroVoltStartupAndRealCapabilityMaskNeverAutoSelect() {
        var pd = ManualPD(at:0)
        pd.process([sample(0.2,volts:0),sample(0.54,amps:0.017,volts:2.4),sample(0.56)],now:0.56)
        pd.process([sample(1,amps:0.018,volts:3.74),reply()],now:1)
        pd.process([sample(1.1,volts:0),sample(1.21,amps:0.0196,volts:1.7)],now:1.21)
        for t in [1.5,2.5,3.5] { pd.process([sample(t,volts:5.094)],now:t) }
        XCTAssertEqual(pd.status,.stabilizing(all,.v5))
        XCTAssertFalse(pd.select(.v9,confirmedAt:3,now:3.5))
        for t in 4...65 { pd.process([sample(Double(t),volts:5.093)],now:Double(t)) }
        XCTAssertEqual(pd.status,.ready(all,.v5))
        XCTAssertEqual(Array(Command.pdQuery.bytes.prefix(11)),[238,5,6,1,0,0,0,0,0,6,255])
    }

    func testFixedPDRequiresFreshCapabilitiesAndThreeSecondsThenSendsOnce() {
        var pd = ready(mask:0x880)
        XCTAssertEqual(pd.status,.ready([.v5,.v9],.v5))
        XCTAssertFalse(pd.select(.v12,confirmedAt:3,now:3))
        XCTAssertFalse(pd.select(.v9,confirmedAt:3.01,now:3.02))
        XCTAssertFalse(pd.select(.v5,confirmedAt:3,now:3))
        pd.process([sample(3.1)],now:3.1)
        XCTAssertTrue(pd.select(.v9,confirmedAt:3,now:3.1))
        XCTAssertFalse(pd.select(.v9,confirmedAt:3,now:3.1))
        XCTAssertEqual(Array(Command.selectPD(.v9).bytes.prefix(9)),[238,5,6,2,0,11,40,35,1])
        pd.process([reply(mask:0x880,selected:11)],now:3.2)
        XCTAssertEqual(pd.status,.stabilizing([.v5,.v9],.v9))
        for t in 4...7 { pd.process([sample(Double(t),volts:9)],now:Double(t)) }
        XCTAssertEqual(pd.status,.ready([.v5,.v9],.v9))
        XCTAssertTrue(pd.select(.v5,confirmedAt:6.9,now:7))
        pd.process([reply(mask:0x880,selected:7)],now:7.1)
        for t in 8...11 { pd.process([sample(Double(t))],now:Double(t)) }
        XCTAssertEqual(pd.status,.ready([.v5,.v9],.v5))
    }
    func testLastSampleOfTransferCanVetoVoltageChange() {
        for unsafe in [sample(3.02,amps:-0.005),sample(3.02,volts:0),sample(3.02,volts:6),
                       sample(3),MeterEvent.capture(true,2000000),reply()] {
            var pd = ready()
            pd.process([sample(3.01),unsafe],now:3.02)
            assertEnded(pd)
            XCTAssertFalse(pd.select(.v9,confirmedAt:3,now:3.02))
        }
    }
    func testFixedPDFailsClosed() {
        for invalid in [sample(1,volts:9),reply(mask:0),reply(mask:0x800),reply(selected:11),reply(ok:false)] {
            var pd = ManualPD(at:0)
            pd.process([invalid],now:1)
            assertEnded(pd)
        }
        var timeout = ManualPD(at:0)
        timeout.process([],now:9)
        assertEnded(timeout)
        var stale = ready()
        stale.process([],now:4.3)
        assertEnded(stale)
        XCTAssertNil(PDResponse([]))
    }
    func testWrongAcknowledgementAndUnverifiedOutputAreRejected() {
        var pd = ready()
        XCTAssertTrue(pd.select(.v9,confirmedAt:3,now:3))
        var bad = pd
        bad.process([reply(selected:15)],now:3.1)
        assertEnded(bad)
        pd.process([reply(selected:11)],now:3.1)
        for t in 4...14 { pd.process([sample(Double(t))],now:Double(t)) }
        assertEnded(pd)
    }

    func testRateChangeRequiresNewStabilityWindowAtConfirmedVoltage() {
        var pd = ready()
        XCTAssertTrue(pd.canPauseSampling(at:3.1))
        XCTAssertFalse(pd.canPauseSampling(at:4.5))
        XCTAssertTrue(pd.select(.v9,confirmedAt:3,now:3.1))
        XCTAssertFalse(pd.canPauseSampling(at:3.1))
        pd.process([reply(selected:11)],now:3.2)
        for t in 4...7 { pd.process([sample(Double(t),volts:9)],now:Double(t)) }
        XCTAssertTrue(pd.canPauseSampling(at:7.1))
        pd.resumeSampling(at:9)
        XCTAssertEqual(pd.status,.stabilizing(all,.v9))
        for t in 9...11 { pd.process([sample(Double(t),volts:9)],now:Double(t)) }
        XCTAssertFalse(pd.select(.v5,confirmedAt:11,now:11))
        XCTAssertFalse(pd.canPauseSampling(at:11))
        pd.process([sample(12,volts:9)],now:12)
        XCTAssertEqual(pd.status,.ready(all,.v9))
        XCTAssertTrue(pd.canPauseSampling(at:12))
    }

    func testRateChangeRejectsLostPowerOrUnexpectedLoad() {
        for unsafe in [sample(5,volts:0),sample(5,volts:9),sample(5,amps:-0.005),reply()] {
            var pd = ready()
            pd.resumeSampling(at:4)
            pd.process([unsafe],now:5)
            assertEnded(pd)
        }
        var stalled = ready()
        stalled.resumeSampling(at:4)
        stalled.process([],now:15)
        assertEnded(stalled)
    }
}
