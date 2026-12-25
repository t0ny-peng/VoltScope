import XCTest
import PDFKit
@testable import MeterCore
@testable import VoltScope

final class ComparisonTests: XCTestCase {
    @MainActor func testAlignedSeriesAndReport() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let files = try (0...1).map { i in
            let url = dir.appending(path:"曲线\(i).csv")
            try Data("elapsed_s,VBUS_V,IBUS_A\n\(i),5,2\n\(i+3600),5,0\n".utf8).write(to:url)
            return RecordingFile(url:url,relativePath:url.lastPathComponent,fileID:nil)
        }
        let report = try Comparison.load(files,channel:.current)
        XCTAssertEqual(report.items.count,2)
        for item in report.items {
            XCTAssertEqual(item.data.points.first?.x,0)
            XCTAssertEqual(item.data.duration,3600)
            XCTAssertEqual(item.data.wattHours,5)
            XCTAssertEqual(item.data.milliampHours,1000)
        }
        let pdf = try XCTUnwrap(PDFDocument(data:report.pdf()))
        XCTAssertEqual(pdf.pageCount,1)
        XCTAssertTrue(pdf.string?.contains("VoltScope") == true)
        let english = try XCTUnwrap(PDFDocument(data:report.pdf(language:.english)))
        XCTAssertEqual(english.pageCount, 1)
        XCTAssertTrue(english.string?.contains("Current comparison") == true)
        XCTAssertFalse(english.string?.contains("电流对比") == true)
        XCTAssertEqual(try Comparison.load(files,channel:.cc1).failures.count,2)
    }
}
