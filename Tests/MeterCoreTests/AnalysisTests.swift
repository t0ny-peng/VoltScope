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
    private func reply(_ supported: Bool, selected: UInt8 = 0) -> MeterEvent {
        var p = [UInt8](repeating:0,count:22)
        p[1] = 1; p[3] = supported ? 8 : 0; p[21] = selected
        return .pdResponse(PDResponse(p)!)
    }
    func testFixedPDRequiresFreshCapabilitiesAndThreeSecondsThenSendsOnce() {
        var state = ManualPD(.v9,at:0)
        XCTAssertNil(state.process([sample(0)], now:0))
        XCTAssertNil(state.process([reply(true)], now:1))
        for t in [1.0,2,3] { XCTAssertNil(state.process([sample(t)], now:t)) }
        XCTAssertEqual(state.process([sample(4)], now:4),.select(.v9))
        XCTAssertNil(state.process([sample(5)], now:5))
        XCTAssertNotNil(state.process([reply(true,selected:11)], now:5))
        XCTAssertEqual(state.phase,.finished)
        XCTAssertEqual(Array(Command.selectPD(.v9).bytes.prefix(9)),[238,5,6,2,0,11,40,35,1])
    }
    func testLastSampleOfTransferCanVetoVoltageChange() {
        for unsafe in [sample(3.01,amps:0.006), sample(3.01,volts:6), sample(2.99), MeterEvent.capture(true,2000000)] {
            var state = ManualPD(.v9,at:0)
            XCTAssertNil(state.process([reply(true),sample(0)],now:0))
            XCTAssertNil(state.process([sample(1)],now:1))
            XCTAssertNil(state.process([sample(2)],now:2))
            guard case .finish = state.process([sample(3),unsafe], now:3.01) else {
                XCTFail("Last event must cancel the request")
                continue
            }
            XCTAssertNil(state.process([sample(4)],now:4))
        }
    }
    func testFixedPDFailsClosed() {
        for invalid in [sample(1,amps:-0.1),sample(1,volts:9),sample(1,amps:0.005),reply(true)] {
            var state = ManualPD(.v9,at:0)
            XCTAssertNil(state.process([reply(true)], now:0))
            XCTAssertNotNil(state.process([invalid], now:1))
            XCTAssertEqual(state.phase,.finished)
            XCTAssertNil(state.process([sample(2)], now:2))
        }
        var state = ManualPD(.v9,at:0)
        XCTAssertNotNil(state.process([reply(false)], now:1))
        XCTAssertEqual(state.phase,.finished)
        var timeout = ManualPD(.v9,at:0)
        XCTAssertNotNil(timeout.process([], now:7))
        XCTAssertEqual(timeout.phase,.finished)
        XCTAssertNil(PDResponse([]))
    }
}
