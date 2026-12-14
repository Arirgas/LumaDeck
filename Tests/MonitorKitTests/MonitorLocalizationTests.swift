import Foundation
import LumaLanguage
import XCTest
@testable import MonitorKit

final class MonitorLocalizationTests: XCTestCase {
    func testTranslatedVCPLabelsDoNotAffectCommandsOrJSON() throws {
        XCTAssertEqual(VCP.contrast.label, L10n.isEnglish ? "Contrast" : "Контрастность")
        XCTAssertEqual(VCP.powerName(2), L10n.isEnglish ? "Standby" : "Ожидание")
        XCTAssertEqual(VCP.inputName(0x43), L10n.isEnglish ? "Input 0x43" : "Вход 0x43")
        for code in VCP.allCases {
            XCTAssertEqual(try VCP.resolve(code.name), code)
            if L10n.isEnglish { XCTAssertNil(code.label.range(of: #"\p{Cyrillic}"#, options: .regularExpression)) }
        }
        let text = try VCP.contrast.report(Reading(current: 55, maximum: 100))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(json["name"] as? String, "contrast")
        XCTAssertEqual(json["code"] as? String, "0x12")
    }

    func testDriverIDsDoNotUseDisplayText() throws {
        let link = try XCTUnwrap(
            LinkMode([
                "key": UInt64(101), "format": "HDR10_444LimitedRange",
                "transfer": "HDR10", "depth": 10,
            ]))
        XCTAssertEqual(link.id, 101)
        XCTAssertEqual(link.color.encoding, 3)
        XCTAssertEqual(link.color.range, 1)
        XCTAssertEqual(
            link.description,
            L10n.isEnglish
                ? "YCbCr 4:4:4 · 10-bit · limited range · HDR10" : "YCbCr 4:4:4 · 10 бит · ограниченный · HDR10")
        XCTAssertEqual(FrameSetting.dither.rawValue, "enableDither")
        XCTAssertEqual(FrameSetting.dither.title, L10n.isEnglish ? "GPU Temporal Dithering" : "Временной дизеринг GPU")
    }

    func testInstallerErrorsUseSelectedLanguage() throws {
        let profile = NativeOverride(model: MonitorID(vendor: 0x1234, model: 2, serial: 0))
        let script = try profile.script(install: nil, replacing: nil)
        XCTAssertTrue(
            script.contains(L10n.isEnglish ? "No installation record was found." : "Нет записи об установке."))
        XCTAssertEqual(
            DDCError.invalidValue.localizedDescription,
            L10n.isEnglish ? "The value is out of range." : "Значение вне допустимого диапазона.")
    }
}
