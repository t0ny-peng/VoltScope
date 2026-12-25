import XCTest
@testable import MeterCore

final class AccessoryTests: XCTestCase {
    func testCableIdentityRequiresValidStructuredAck() throws {
        let words: [UInt32] = [0xff00a041,0x18001234,0,0xabcd0100,0x643]
        let valid = PDPacket(sample:0,sop:"SOP′",header:0x508f,words:words,valid:true)
        let cable = try XCTUnwrap(Accessory(identity:valid))
        XCTAssertEqual(cable.specification,"被动线缆 · 5 A · 50 V · USB4 Gen 3")
        XCTAssertEqual(cable.vendor,0x1234)
        XCTAssertNil(Accessory(identity:PDPacket(sample:0,sop:"SOP′",header:0x508f,words:words,valid:false)))
        XCTAssertNil(Accessory(identity:PDPacket(sample:0,sop:"SOP′",header:0x408f,words:Array(words.prefix(4)),valid:true)))
    }
    func testAppleIdentification() throws {
        let p = PDPacket(sample:0,sop:"SOP",header:0x418f,words:[0xff00a041,0x5ac,0,0x56780100],valid:true)
        let charger = try XCTUnwrap(Accessory(identity:p))
        XCTAssertFalse(charger.cable)
        XCTAssertEqual(charger.product,0x5678)
        XCTAssertEqual(charger.specification,"Apple 厂商标识")
    }
    func testDropEstimateRejectsChangingVoltageAndSmallCurrent() throws {
        let first = LoadPoint(volts:5, amps:0.1)
        XCTAssertEqual(try XCTUnwrap(first.resistance(to:LoadPoint(volts:4.9,amps:1.1))),0.1,accuracy:1e-10)
        XCTAssertNil(first.resistance(to:LoadPoint(volts:5,amps:0.15)))
        XCTAssertNil(first.resistance(to:LoadPoint(volts:3,amps:2)))
        XCTAssertNil(first.resistance(to:LoadPoint(volts:5.1,amps:2)))
    }
}
