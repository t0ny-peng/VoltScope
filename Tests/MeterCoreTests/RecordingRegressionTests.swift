import XCTest
@testable import MeterCore

final class RecordingRegressionTests: XCTestCase {
    private func read(_ csv: String, channel: Channel? = nil) throws -> Series {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(csv.utf8).write(to: url)
        return try Series.read(url, channel: channel)
    }

    func testAllChannelsRoundTripInStableColumnOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = try Journal(directory: dir, channels: Set(Channel.allCases))
        try journal.append(Reading(time: 500, volts: 5, amps: -0.25, dp: 1, dm: 2, cc1: 3, cc2: 4))
        try journal.finish()
        let header = try String(contentsOf: journal.url, encoding: .utf8).split(separator: "\n").first
        XCTAssertEqual(header, "elapsed_s,VBUS_V,IBUS_A,Power_W,DP_V,DM_V,CC1_V,CC2_V")
        let expected: [Channel: Double] = [.voltage: 5, .current: -0.25, .power: -1.25,
                                            .dp: 1, .dm: 2, .cc1: 3, .cc2: 4]
        for (channel, value) in expected {
            let series = try Series.read(journal.url, channel: channel)
            XCTAssertEqual(series.duration, 0)
            XCTAssertEqual(series.mean, value)
        }
    }

    func testMultiBlockCSVAndUnfinishedLastRow() throws {
        let header = "elapsed_s,Power_W,IBUS_A\n"
        let rows = (0..<10000).map { "\($0),1,\($0)\n" }.joined()
        XCTAssertGreaterThan(rows.utf8.count, 65536)
        let series = try read(header + rows + "10000,1,", channel: .current)
        XCTAssertEqual(series.count, 10000)
        XCTAssertEqual(series.duration, 9999)
        XCTAssertEqual(series.minimum, 0)
        XCTAssertEqual(series.maximum, 9999)
        XCTAssertEqual(series.mean, 4999.5)
    }

    func testMalformedHistoryFailsInsteadOfReportingPartialStatistics() {
        for bad in ["-1,3", "NaN,3", "1,inf", "1,", "1,2,3", "3,5\n2,5"] {
            XCTAssertThrowsError(try read("elapsed_s,VBUS_V\n0,5\n\(bad)\n"), bad) { error in
                XCTAssertEqual(error as? JournalError, .invalid)
            }
        }
        XCTAssertThrowsError(try read("elapsed_s,unknown\n0,1\n"))
        XCTAssertThrowsError(try read("elapsed_s,VBUS_V\n")) { error in
            XCTAssertEqual(error as? JournalError, .empty)
        }
    }

    func testEnvelopePreservesTimeOrderAndBothExtremaInEachBucket() {
        let input = [0, 10, -5, 3, 2, -11, 8, 0].enumerated().map { Point(Double($0), Double($1)) }
        let result = envelope(input, buckets: 2)
        XCTAssertEqual(result.map(\.x), [0, 1, 2, 5, 6, 7])
        XCTAssertEqual(result.map(\.y), [0, 10, -5, -11, 8, 0])
    }

    func testSelectionIncludesBothEdgesAndDuplicateTimes() {
        let points = [Point(1, 4), Point(2, -1), Point(2, 5), Point(3, 8)]
        XCTAssertEqual(points.slice(1...2).map(\.y), [4, -1, 5])
        XCTAssertEqual(points.slice(2...2).map(\.y), [-1, 5])
        XCTAssertEqual(points.nearest(-100)?.x, 1)
        XCTAssertEqual(points.nearest(100)?.x, 3)
        XCTAssertNil([Point]().nearest(0))
    }

    func testPanningAndZoomingStayInsideShiftedTimeDomain() {
        let full = 121.5...181.5
        let window = full.fitting(start: 130, length: 10)
        let zoom = window.zoom(around: 132, factor: 0.25, within: full)
        XCTAssertEqual(zoom, 131.5...134)
        XCTAssertEqual(full.fitting(start: 183, length: 5), 176.5...181.5)
        XCTAssertEqual(window.zoom(around: 135, factor: 10, within: full), full)
        XCTAssertEqual(window.zoom(around: 135, factor: 0, within: full).width, 0.001, accuracy: 1e-10)
    }
}
