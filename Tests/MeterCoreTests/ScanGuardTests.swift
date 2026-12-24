import XCTest
@testable import MeterCore

final class ScanGuardTests: XCTestCase {
    private func reading(_ t: Double, _ amps: Double = 0, _ volts: Double = 5) -> Reading {
        Reading(time: t, volts: volts, amps: amps, dp: 0, dm: 0, cc1: 0, cc2: 0)
    }

    func testMustObserveThreeSecondsAndUseFreshReadings() {
        var guardState = ScanGuard()
        for t in [0, 1, 2, 2.999] { guardState.observe(reading(t, 0.00499, 5.5)) }
        XCTAssertFalse(guardState.ready(at: 3))
        guardState.observe(reading(3, -0.00499, 5.5))
        XCTAssertFalse(guardState.ready(at: 2.99))
        XCTAssertTrue(guardState.ready(at: 3))
        XCTAssertTrue(guardState.ready(at: 4.25))
        XCTAssertFalse(guardState.ready(at: 4.251))
    }

    func testUnsafeValuesResetTheEntireObservationPeriod() {
        let unsafe = [reading(3.1, 0.005), reading(3.1, -0.005), reading(3.1, 0, 5.501),
                      reading(3.1, 0, -0.1), reading(3.1, .nan), reading(3.1, 0, .infinity)]
        for bad in unsafe {
            var guardState = ScanGuard()
            for i in 0...3 { guardState.observe(reading(Double(i))) }
            guardState.observe(bad)
            XCTAssertFalse(guardState.ready(at: 3.1))
            for i in 4...6 { guardState.observe(reading(Double(i))) }
            XCTAssertFalse(guardState.ready(at: 6))
            guardState.observe(reading(7))
            XCTAssertTrue(guardState.ready(at: 7))
        }
    }

    func testSamplingGapRestartsSafetyWindow() {
        var guardState = ScanGuard()
        for t in [0, 1, 2, 3.3, 4.3, 5.3] { guardState.observe(reading(t)) }
        XCTAssertFalse(guardState.ready(at: 5.3))
        guardState.observe(reading(6.3))
        XCTAssertTrue(guardState.ready(at: 6.3))
    }
}
