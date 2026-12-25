import XCTest
@testable import VoltScope

final class VerticalScaleTests: XCTestCase {
    func testPowerRangeFromScreenshotUsesWholeWatts() throws {
        let scale = try XCTUnwrap(VerticalScale(low: 1.123, high: 34.1959))
        XCTAssertEqual(scale.ticks, [0, 10, 20, 30, 40])
        XCTAssertEqual(scale.digits, 0)
        XCTAssertEqual(scale.fraction(1.123), 1.123 / 40, accuracy: 1e-12)
        XCTAssertEqual(scale.fraction(20), 0.5)
    }

    func testZeroCrossingAndNegativePowerKeepTheirSign() throws {
        let mixed = try XCTUnwrap(VerticalScale(low: -0.1, high: 3.6))
        XCTAssertEqual(mixed.ticks, [-1, 0, 1, 2, 3, 4])
        XCTAssertLessThan(mixed.fraction(-0.1), mixed.fraction(0))
        let negative = try XCTUnwrap(VerticalScale(low: -34.1959, high: -1.123))
        XCTAssertEqual(negative.ticks, [-40, -30, -20, -10, 0])
        XCTAssertEqual(number(negative.ticks.last!, negative.digits), "0")
    }

    func testSmallVoltageRippleStaysZoomedAndTicksRemainDistinct() throws {
        let scale = try XCTUnwrap(VerticalScale(low: 19.99996, high: 20.00004))
        XCTAssertGreaterThan(scale.ticks.first!, 19.999)
        XCTAssertLessThan(scale.ticks.last!, 20.001)
        XCTAssertEqual(scale.digits, 5)
        let labels = scale.ticks.map { number($0, scale.digits) }
        XCTAssertEqual(Set(labels).count, labels.count)
    }

    func testFlatSignalsAndTinyValuesStayInRange() throws {
        for value in [0, 5, -5, 0.000001, -0.000001] {
            let scale = try XCTUnwrap(VerticalScale(low: value, high: value))
            XCTAssertTrue((0...1).contains(scale.fraction(value)))
            if value >= 0 { XCTAssertGreaterThanOrEqual(scale.ticks.first!, 0) }
            if value < 0 { XCTAssertLessThanOrEqual(scale.ticks.last!, 0) }
        }
    }

    func testFractionalTicksHaveReadablePrecision() throws {
        let scale = try XCTUnwrap(VerticalScale(low: 0.02, high: 0.93))
        XCTAssertEqual(scale.ticks.map { number($0, scale.digits) },
                       ["0.0", "0.2", "0.4", "0.6", "0.8", "1.0"])
    }

    func testInvalidRangesAreNotPlotted() {
        XCTAssertNil(VerticalScale(low: .nan, high: 1))
        XCTAssertNil(VerticalScale(low: 0, high: .infinity))
        XCTAssertNil(VerticalScale(low: 2, high: 1))
        XCTAssertNil(VerticalScale(low: -.greatestFiniteMagnitude, high: .greatestFiniteMagnitude))
    }
}
