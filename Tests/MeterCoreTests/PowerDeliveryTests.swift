import XCTest
@testable import MeterCore

final class PowerDeliveryTests: XCTestCase {
    private func capture(corrupt: Bool) -> [UInt8] {
        let body: [UInt8] = [1, 0x11, 0x2c,0x91,0x01,0]
        let crc = PDDecoder.crc(body) ^ (corrupt ? 1 : 0)
        let raw = body + (0..<4).map { UInt8(truncatingIfNeeded: crc >> ($0*8)) }
        let symbols = [30,9,20,21,10,11,14,15,18,19,22,23,26,27,28,29]
        let encoded = [24,24,24,17] + raw.flatMap { [symbols[Int($0 & 15)],symbols[Int($0 >> 4)]] } + [13]
        var bits = (0..<64).map { $0 % 2 }
        for code in encoded { for b in 0..<5 { bits.append((code >> b) & 1) } }
        var high = false
        var wire: [UInt8] = [0,0]
        for bit in bits {
            high.toggle()
            var byte: UInt8 = high ? 15 : 0
            if bit == 1 { high.toggle() }
            if high { byte |= 240 }
            wire.append(byte)
        }
        wire += Array(repeating: high ? 0 : 255, count: 4)
        return wire
    }
    func testPDDecodingAcrossFragmentsAndCRC() throws {
        XCTAssertEqual(PDDecoder.crc(Array("123456789".utf8)),0xcbf43926)
        for bad in [true,false] {
            var decoder = PDDecoder(hz:2400000)
            let data = capture(corrupt:bad)
            let packets = stride(from: 0,to:data.count,by:59).flatMap { decoder.push(Array(data.dropFirst($0).prefix(59))) }
            let packet = try XCTUnwrap(packets.first)
            XCTAssertEqual(packet.valid,!bad)
            XCTAssertEqual(packet.title,"Source_Capabilities")
            XCTAssertEqual(PDPacket.profile(packet.words[0]),"固定  5.00 V  3.00 A")
        }
    }
    func testPPSAndListenCommands() {
        let pps: UInt32 = 0xc0000000 | (110 << 17) | (33 << 8) | 60
        XCTAssertEqual(PDPacket.profile(pps),"PPS  3.3–11.0 V  3.00 A")
        XCTAssertEqual(Array(Command.sniff(true).bytes.prefix(7)),[238,12,2,1,0,3,255])
        XCTAssertEqual(Command.sniff(false).bytes[3],0)
    }
}
