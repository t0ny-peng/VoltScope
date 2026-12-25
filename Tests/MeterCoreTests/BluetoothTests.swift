import XCTest
@testable import MeterCore

final class BluetoothTests: XCTestCase {
    func testBluetoothFragmentsAndChannels() throws {
        var p = [UInt8](repeating: 0, count: 199)
        p.replaceSubrange(84...86, with: [32,161,7])
        p.replaceSubrange(114...116, with: [0x60,0x79,0xfe])
        p[135] = 10; p[155] = 20; p[175] = 30; p[195] = 40
        var frame: [UInt8] = [0xdf,10,3,4,199] + p
        frame.append(0 &- frame.reduce(0,&+))
        for i in 0..<frame.count {
            var decoder = BluetoothFrames()
            XCTAssertTrue(decoder.receive(Data(frame.prefix(i))).isEmpty)
            let decoded = try XCTUnwrap(decoder.receive(Data(frame.dropFirst(i))).first)
            let s = try XCTUnwrap(BluetoothFrames.latest(decoded.1, at: 1))
            XCTAssertEqual([s.volts,s.amps,s.dp,s.dm,s.cc1,s.cc2],[5,-1,0.01,0.02,0.03,0.04])
        }
        var decoder = BluetoothFrames()
        frame[35] ^= 1
        XCTAssertTrue(decoder.receive(Data(frame)).isEmpty)
        XCTAssertNil(BluetoothFrames.latest([], at: 1))
    }
    func testOnlyReadQueries() {
        for q in [BluetoothFrames.Query.register, .version, .reading] {
            XCTAssertEqual(q.packet.reduce(0, &+), 0)
            XCTAssertEqual(q.packet.count, 6)
        }
    }
}
