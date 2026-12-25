import XCTest
@testable import MeterCore
@testable import VoltScope

final class LanguageTests: XCTestCase {
    private let en = AppLanguage.english
    private let zh = AppLanguage.chinese

    func testInitialLanguageAndStoredValues() {
        XCTAssertEqual(AppLanguage.preferred(["zh-Hans-CN", "en"]), zh)
        XCTAssertEqual(AppLanguage.preferred(["zh-Hant-TW"]), zh)
        XCTAssertEqual(AppLanguage.preferred(["en-US", "zh-Hans"]), en)
        XCTAssertEqual(AppLanguage.preferred(["fr-FR"]), en)
        XCTAssertEqual(AppLanguage(rawValue: "en"), en)
        XCTAssertEqual(AppLanguage(rawValue: "zh-Hans"), zh)
    }

    func testNavigationAndSafetyCopy() {
        XCTAssertEqual(Page.allCases.map { en[$0.rawValue] },
                       ["Live", "History", "Protocols", "PD Analysis", "Compare", "Tools", "Ripple"])
        XCTAssertEqual(Channel.primary.map { en[$0.title] }, ["Voltage", "Current", "Power"])
        XCTAssertEqual(Channel.primary.map(\.rawValue), ["VBUS_V", "IBUS_A", "Power_W"])
        XCTAssertTrue(en["高压危险 · 必须先拔掉所有受电设备"].contains("Disconnect all loads"))
        XCTAssertTrue(en["电压超出预期范围，请立即断开充电器。"].contains("Disconnect the charger immediately"))
        XCTAssertEqual(en.text("调压至 %@ V", 15), "Set output to 15 V")
        XCTAssertEqual(zh.text("调压至 %@ V", 15), "调压至 15 V")
    }

    func testTablePreservesArgumentsAndRawValues() {
        XCTAssertFalse(AppLanguage.englishTable.isEmpty)
        for (key, value) in AppLanguage.englishTable {
            XCTAssertFalse(value.isEmpty, key)
            XCTAssertEqual(key.components(separatedBy: "%@").count,
                           value.components(separatedBy: "%@").count, key)
            XCTAssertEqual(zh[key], key)
        }
        let file = "样品 100% %@.csv"
        XCTAssertEqual(en.text("已导入 %@ 点 · %@", 5, file), "Imported 5 samples · " + file)
        XCTAssertEqual(en.status("USB 读取中断（-4），请检查连接。"), "USB read interrupted (-4). Check the connection.")
        XCTAssertEqual(en.status("型号不匹配：C2-Lite"), "Unexpected model: C2-Lite")
    }

    func testStoredPDRequestRetainsItsOriginalProfileInBothLanguages() throws {
        var log = PacketLog()
        func packet(_ type: UInt16, _ word: UInt32) -> PDPacket {
            PDPacket(sample:0, sop:"SOP", header:type, words:[word], valid:true)
        }
        log.append(packet(1, (100 << 10) | 300))
        log.append(packet(2, (1 << 28) | (150 << 10)))
        log.append(packet(1, (180 << 10) | 200))
        let request = try XCTUnwrap(log.rows.first { $0.packet.type == 2 })
        XCTAssertEqual(request.detail(en), "Request #1  Fixed  5.00 V  3.00 A · Operating 1.50 A")
        XCTAssertTrue(request.detail(zh).contains("固定  5.00 V"))
        XCTAssertEqual(log.rows.last?.detail(en), "Fixed  9.00 V  2.00 A")
    }
}
