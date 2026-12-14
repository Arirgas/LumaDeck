import LumaLanguage
import XCTest
@testable import DeckCore

final class AccessoryTests: XCTestCase {
    func testEndpointValidation() throws {
        var item = Accessory(key: "test")
        item.name = "Test"
        item.endpoint = "http://127.0.0.1:8080/switch/{display}?v={value}"
        try item.validate()
        XCTAssertEqual(
            try item.url(value: 52, display: 3, reading: false).absoluteString, "http://127.0.0.1:8080/switch/3?v=52")
        for bad in [
            "file:///tmp/test", "http://user:pass@localhost", "http://localhost/{unknown}", "lumadeck://overview",
        ] {
            item.endpoint = bad
            XCTAssertThrowsError(try item.validate())
        }
        item.style = .toggle
        XCTAssertEqual(try item.parse("On\n"), 1)
        XCTAssertThrowsError(try item.parse("2"))
    }
    func testScriptReadAndModification() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try "test \"$1\" = get && printf '%s' \"$3\"".write(to: url, atomically: true, encoding: .utf8)
        var item = Accessory(key: "test")
        item.name = "test"
        item.transport = .script
        item.endpoint = url.path
        item.digest = try Accessory.loadScript(url).digest
        item.enabled = true
        item.readback = "get"
        let value = try await item.perform(value: 0, display: 17, reading: true, access: OutboundPolicy(offline: false))
        XCTAssertEqual(value, 17)
        try "printf 20".write(to: url, atomically: true, encoding: .utf8)
        do {
            _ = try await item.perform(value: 0, display: 1, reading: true, access: OutboundPolicy(offline: false));
            XCTFail()
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(L10n.text("изменился", "has changed")))
        }
    }
}
