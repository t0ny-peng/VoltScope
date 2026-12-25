import XCTest
@testable import MeterCore

final class OfflineTests: XCTestCase {
    func testFragmentsAndBothWidths() throws {
        for format in [UInt8(0),1] {
            var entry = [UInt8](repeating: 0, count: 21)
            entry[0] = 1; entry[2] = 50; entry[10] = 2; entry[20] = format
            var packet: [UInt8] = [0xee,8,21] + entry
            packet.append(0 &- packet.reduce(0, &+))
            for n in 0..<packet.count {
                var transfer = OfflineTransfer()
                XCTAssertFalse(try transfer.accept(Array(packet.prefix(n)), slot: nil))
                XCTAssertTrue(try transfer.accept(Array(packet.dropFirst(n)), slot: nil))
                let slot = try XCTUnwrap(transfer.slots.first)
                let point: [UInt8] = format == 0 ? [136,19,0,244,1,0] : [136,19,244,1]
                let csv = try slot.csv(point + point)
                XCTAssertTrue(String(decoding: csv, as: UTF8.self).hasSuffix("0.05,5.0,0.5,2.5\n"))
                XCTAssertThrowsError(try slot.csv(point))
                XCTAssertEqual(Array(Command.download(slot).bytes.prefix(7)), [238,9,4,0,0,2,0])
            }
            packet[4] ^= 1
            var broken = OfflineTransfer()
            XCTAssertThrowsError(try broken.accept(packet, slot: nil))
        }
    }

    func testBadMetadata() {
        XCTAssertThrowsError(try OfflineSlot([]))
        XCTAssertThrowsError(try OfflineSlot(Array(repeating: 255, count: 21)))
    }
}
