import LumaLanguage
import XCTest
@testable import StudioKit

final class StudioLocalizationTests: XCTestCase {
    func testMenuLabelsUsePresentationLanguageWithoutChangingIdentifiers() {
        func check<T: RawRepresentable & CaseIterable>(_ type: T.Type, label: KeyPath<T, String>)
        where T.RawValue == String {
            var labels = Set<String>()
            for value in T.allCases {
                let name = value[keyPath: label]
                XCTAssertFalse(name.isEmpty)
                XCTAssertTrue(labels.insert(name).inserted, "Duplicate \(type) label \(name)")
                XCTAssertNotNil(value.rawValue.range(of: "[А-Яа-яЁё]", options: .regularExpression))
                if L10n.isEnglish {
                    XCTAssertNil(name.range(of: "[А-Яа-яЁё]", options: .regularExpression), name)
                } else {
                    XCTAssertEqual(name, value.rawValue)
                }
            }
        }

        check(CaptureKind.self, label: \.localizedTitle)
        check(LinkRule.self, label: \.localizedTitle)
        check(LinkPresentation.self, label: \.localizedTitle)
        check(VideoFit.self, label: \.localizedTitle)
        check(PiPLevel.self, label: \.localizedTitle)
        check(PointerMode.self, label: \.localizedTitle)
        check(PointerHighlight.self, label: \.localizedTitle)
        check(VideoFilter.self, label: \.localizedTitle)
        check(VideoBlend.self, label: \.localizedTitle)
    }

    func testLegacyPresetNamesAndModesSurviveLanguageChange() throws {
        let json =
            #"{"display":{"identity":"abc","label":"Левый экран"},"rule":"Когда подключён","presentation":"Трансляция","matchAspect":true}"#
        let link = try JSONDecoder().decode(DisplayLink.self, from: Data(json.utf8))
        XCTAssertEqual(link.display.label, "Левый экран")
        XCTAssertEqual(link.presentation.localizedTitle, L10n.isEnglish ? "Stream" : "Трансляция")
        let data = try JSONEncoder().encode(link)
        let saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(saved["presentation"] as? String, "Трансляция")
        XCTAssertEqual(saved["rule"] as? String, "Когда подключён")
        XCTAssertEqual(try JSONDecoder().decode(DisplayLink.self, from: data), link)
        XCTAssertEqual(try JSONDecoder().decode(VideoFilter.self, from: Data(#""Постеризация""#.utf8)), .posterize)
    }

    func testRatesUnitsAndErrors() throws {
        let mode = try VirtualMode(width: "1920", height: "1080", refresh: "59.94", retina: true)
        XCTAssertEqual(
            mode.description, L10n.isEnglish ? "1920 × 1080 · 59.94 Hz · HiDPI" : "1920 × 1080 · 59,94 Гц · HiDPI")
        let exactRates = [24.0, 59.94005994005994, 120.0]
        let editable = exactRates.map(StudioFormat.editable).joined(separator: "; ")
        XCTAssertEqual(try VirtualOptions.rates(from: editable), exactRates)
        XCTAssertEqual(CaptureDetail.hd.description, L10n.isEnglish ? "Up to 1920 px" : "До 1920 пикс.")
        XCTAssertEqual(CaptureKind.window.action, L10n.isEnglish ? "Choose Window…" : "Выбрать окно…")
        XCTAssertEqual(FrameGrid.none.title, L10n.isEnglish ? "Off" : "Нет")
        XCTAssertThrowsError(try VirtualMode(width: "1920", height: "1080", refresh: "241", retina: false)) { error in
            XCTAssertEqual(
                error.localizedDescription,
                L10n.isEnglish ? "Enter a refresh rate between 24 and 240 Hz." : "Укажите частоту от 24 до 240 Гц.")
        }
    }
}
