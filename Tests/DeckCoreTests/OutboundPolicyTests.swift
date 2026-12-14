import LumaLanguage
import Foundation
import XCTest
@testable import DeckCore

final class OutboundPolicyTests: XCTestCase {
    func testFreshAndMigratedPreferences() {
        let local = OutboundPolicy.offlineMode
        XCTAssertTrue(local(nil, []))
        XCTAssertFalse(local(false, []))
        var item = Accessory(key: "fixture")
        item.name = "Fixture"
        item.endpoint = "https://example.invalid/{value}"
        XCTAssertTrue(local(nil, [item]))
        item.enabled = true
        XCTAssertFalse(local(nil, [item]))
        XCTAssertTrue(local(true, [item]))
        item.endpoint = "http://127.0.0.1:8080/set/{value}"
        XCTAssertTrue(local(nil, [item]))
        item.readback = "http://example.invalid/get"
        XCTAssertFalse(local(nil, [item]))
        item.transport = .notice
        XCTAssertTrue(local(nil, [item]))
        item.transport = .script
        XCTAssertFalse(local(nil, [item]))
    }

    func testLoopbackIsLiteralAndNeverResolvesANaiveSuffix() throws {
        for host in ["127.0.0.1", "localhost", "LOCALHOST", "[::1]"] {
            let url = try XCTUnwrap(URL(string: "http://\(host):8999/status?color=warm"))
            let loopback = try XCTUnwrap(OutboundPolicy.loopback(url))
            XCTAssertEqual(
                loopback.absoluteString, "http://\(host == "[::1]" ? host : "127.0.0.1"):8999/status?color=warm")
        }
        for host in [
            "localhost.invalid", "127.0.0.1.invalid", "127.1", "127.0.0.2", "0.0.0.0", "127.0.0.1@invalid",
            "invalid@127.0.0.1", "10.0.0.1", "192.168.1.1", "[::]", "localhost.", "%6cocalhost",
        ] {
            let url = try XCTUnwrap(URL(string: "http://\(host)/r"))
            XCTAssertNil(OutboundPolicy.loopback(url), host)
        }
    }

    func testAccessIsDeniedBeforeScriptLoadingOrHTTP() async throws {
        var item = Accessory(key: "fixture")
        item.enabled = true
        item.name = "Fixture"
        item.endpoint = "http://127.0.0.1:8123/set/{value}"
        item.readback = "http://example.invalid/read"
        for transport in [Accessory.Transport.url, .script] {
            item.transport = transport
            if transport == .script {
                item.endpoint = "/nonexistent-fixture"
                item.digest = "fixture"
            }
            do {
                _ = try await item.perform(value: 0, display: 17, reading: true)
                XCTFail("Expected denial")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(L10n.text("Автономный режим", "Offline mode")))
            }
        }
    }

    func testRevocationCancelsAnInFlightJobAndDoesNotReopenIt() async throws {
        let access = OutboundPolicy(offline: false)
        let started = expectation(description: "Running")
        let operation = Task {
            try await access.withExternalAccess {
                started.fulfill()
                try await Task.sleep(for: .seconds(5))
            }
        }
        await fulfillment(of: [started], timeout: 1)
        access.revoke()
        do {
            try await operation.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        let next = OutboundPolicy(offline: false)
        let result = try await next.withExternalAccess { 42 }
        XCTAssertEqual(result, 42)
        do {
            try await access.withExternalAccess { XCTFail("Old access must stay revoked") }
            XCTFail("Expected denial")
        } catch { XCTAssertTrue(error is DisplayError) }
    }
}
