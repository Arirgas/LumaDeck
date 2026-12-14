import XCTest
@testable import DeviceKit

private struct DenyAll: RemoteAuthorization {
    struct Blocked: Error {}
    func withExternalAccess<Result: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Result
    ) async throws -> Result {
        throw Blocked()
    }
}

final class RemoteAuthorizationTests: XCTestCase {
    func testTransportRequiresAuthorizationForHTTPWebSocketAndReceiver() async throws {
        let remote = NetworkRemote(access: DenyAll())
        for kind in [RemoteProtocol.roku, .samsung, .webOS, .musicCast] {
            let address = try RemoteAddress(host: "192.168.1.1", kind: kind)
            do {
                if kind == .musicCast {
                    _ = try await remote.yamaha(target: address, zone: .main, action: .read)
                } else {
                    _ = try await remote.send(.check, target: address)
                }
                XCTFail("Expected denial")
            } catch { XCTAssertTrue(error is DenyAll.Blocked) }
        }
    }
}
