import LumaLanguage
import XCTest

final class LanguageTests: XCTestCase {
    func testRegionalLanguagesAndPreferenceOrder() {
        for tag in ["en", "en-US", "en_GB", "EN-au"] {
            XCTAssertEqual(L10n.resolve([tag, "ru"]), "en")
        }
        for tag in ["ru", "ru-FI", "ru_RU", "RU-Cyrl-KZ"] {
            XCTAssertEqual(L10n.resolve(["de-DE", tag, "en"]), "ru")
        }
        XCTAssertEqual(L10n.resolve([]), "en")
        XCTAssertEqual(L10n.resolve(["ja", "pt-BR"]), "en")
    }

    func testOnlySelectedTextIsEvaluated() {
        var calls: [String] = []
        func make(_ value: String) -> String { calls.append(value); return value }
        XCTAssertEqual(L10n.text(make("ru"), make("en")), L10n.language)
        XCTAssertEqual(calls, [L10n.language])
    }
}
