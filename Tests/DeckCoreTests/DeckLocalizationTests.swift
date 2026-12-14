import Foundation
import LumaLanguage
import XCTest
@testable import DeckCore

final class DeckLocalizationTests: XCTestCase {
    func testModeIDAndSerializedModeRemainLanguageIndependent() throws {
        let mode = Mode(size: PixelSize(1600, 900, 3200, 1800), hz: 120, systemID: 42)
        XCTAssertEqual(mode.id, "42:1600 × 900  HiDPI:12000")
        XCTAssertEqual(mode.frequency, L10n.isEnglish ? "120 Hz" : "120 Гц")
        let data = try JSONEncoder().encode(mode)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["hundredths"] as? Int, 12000)
        XCTAssertNil(object["frequency"])
        XCTAssertEqual(try JSONDecoder().decode(Mode.self, from: data), mode)
    }

    func testAccessoryAndGroupTitlesAreSeparateFromSavedKeys() throws {
        let decoder = JSONDecoder()
        let event = try decoder.decode(Accessory.Event.self, from: Data(#""Смена режима""#.utf8))
        XCTAssertEqual(event.title, L10n.isEnglish ? "Display Mode Changed" : "Смена режима")
        XCTAssertEqual(event.rawValue, "Смена режима")
        XCTAssertEqual(Accessory.Style.slider.title, L10n.isEnglish ? "Slider" : "Регулятор")
        XCTAssertEqual(Accessory.Transport.notice.title, L10n.isEnglish ? "macOS Notification" : "Уведомление macOS")
        var plan = SyncPlan()
        plan.controls = ["Яркость": .delta, "ddc.contrast": .level]
        let bytes = try JSONEncoder().encode(plan)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(object["controls"] as? [String: String], ["Яркость": "Изменение", "ddc.contrast": "Значение"])
        let copy = try decoder.decode(SyncPlan.self, from: bytes)
        XCTAssertEqual(copy.behavior("Яркость").title, L10n.isEnglish ? "Relative" : "Изменение")
        XCTAssertEqual(copy.behavior("ddc.contrast").title, L10n.isEnglish ? "Match" : "Значение")
    }

    func testPositionTitlesUseNaturalWordOrder() throws {
        let side = try JSONDecoder().decode(Placement.Side.self, from: Data(#""Сверху""#.utf8))
        XCTAssertEqual(side, .top)
        XCTAssertEqual(side.relativeTitle, L10n.isEnglish ? "above" : "сверху от")
        XCTAssertEqual(Placement.Side.leading.title, L10n.isEnglish ? "Left" : "Слева")
        XCTAssertEqual(Placement.Orientation.portrait.title, L10n.isEnglish ? "Portrait" : "Портретная")
    }
}
