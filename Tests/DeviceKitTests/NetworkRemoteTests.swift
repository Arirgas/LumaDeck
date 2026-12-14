import XCTest
@testable import DeviceKit

/// Fully synthetic. Request objects and protocol frames never leave this process.
final class NetworkRemoteTests: XCTestCase {
    let host = "192.168.20.7"

    func testOnlyCanonicalPrivateIPv4() {
        for address in [host, "10.0.0.1", "172.16.0.1", "172.31.255.13"] {
            XCTAssertNoThrow(try RemoteAddress(host: address, kind: .roku))
        }
        for address in [
            "", "localhost", "roku.local", "192.168.0.2:8080", "192.168.0.2@10.0.0.1",
            "http://192.168.1.1", "192.168.1.1/", "127.0.0.1", "169.254.169.254", "8.8.8.8",
            "172.15.0.1", "172.32.0.1", "::1", "10.1", "10.0.0.01", "10.1.1.256",
            "010.0.0.1", "10.0.0.1\n", "10..1.1", "10.1.1.1.", "3232235777",
        ] {
            XCTAssertThrowsError(try RemoteAddress(host: address, kind: .roku), address)
        }
    }

    func testNoSharedCredentialsOrCookies() {
        let config = NetworkRemote.configuration()
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertEqual(config.connectionProxyDictionary?["HTTPEnable"] as? Int, 0)
    }

    func testHomeAssistantBearerAndSourceRequest() throws {
        let target = try RemoteAddress(
            host: host, kind: .assistant, secure: true, port: "8443", token: "local-test-token",
            entity: "media_player.sample")
        let check = try target.http(.check)
        XCTAssertEqual(check.url?.absoluteString, "https://192.168.20.7:8443/api/states/media_player.sample")
        XCTAssertEqual(check.value(forHTTPHeaderField: "Authorization"), "Bearer local-test-token")
        XCTAssertEqual(check.httpMethod, "GET")
        let select = try target.http(.source, source: "HDMI 3")
        XCTAssertEqual(select.httpMethod, "POST")
        XCTAssertEqual(select.url?.path, "/api/services/media_player/select_source")
        let body = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: try XCTUnwrap(select.httpBody)) as? [String: String])
        XCTAssertEqual(body, ["entity_id": "media_player.sample", "source": "HDMI 3"])
        XCTAssertThrowsError(try target.http(.source))
        XCTAssertThrowsError(try target.http(.mute))
        XCTAssertEqual(try target.http(.mute, muted: true).url?.path, "/api/services/media_player/volume_mute")
    }

    func testRejectsUnscopedHomeAssistantAndMalformedBearer() {
        for entity in ["media_player.", "light.room", "all", "media_player../server", "media_player.room\r\n"] {
            XCTAssertThrowsError(try RemoteAddress(host: host, kind: .assistant, token: "test", entity: entity))
        }
        for token in ["", "abc def", "abc\r\nX-Header: test"] {
            XCTAssertThrowsError(
                try RemoteAddress(host: host, kind: .assistant, token: token, entity: "media_player.tv"))
        }
        XCTAssertThrowsError(
            try RemoteAddress(host: host, kind: .assistant, port: "65536", token: "x", entity: "media_player.tv"))
    }

    func testAssistantStateAndMismatch() throws {
        let target = try RemoteAddress(host: host, kind: .assistant, token: "test", entity: "media_player.tv")
        let data = Data(
            #"{"entity_id":"media_player.tv","state":"on","attributes":{"source_list":["HDMI 2","HDMI 1","HDMI 2",""],"is_volume_muted":false}}"#
                .utf8)
        let parsed = try NetworkRemote.status(data, target)
        XCTAssertEqual(parsed.result.sources, ["HDMI 1", "HDMI 2"])
        XCTAssertEqual(parsed.mute, false)
        XCTAssertThrowsError(try NetworkRemote.status(Data(#"{"entity_id":"light.sample"}"#.utf8), target))
    }

    func testRokuUsesOnlyECPAndNoCredentials() throws {
        let target = try RemoteAddress(host: host, kind: .roku, token: "unused")
        let info = try target.http(.check)
        XCTAssertEqual(info.url?.absoluteString, "http://192.168.20.7:8060/query/device-info")
        XCTAssertNil(info.value(forHTTPHeaderField: "Authorization"))
        let hdmi = try target.http(.hdmi2)
        XCTAssertEqual(hdmi.url?.path, "/keypress/InputHDMI2")
        XCTAssertEqual(hdmi.httpMethod, "POST")
        XCTAssertEqual(try target.http(.enter).url?.path, "/keypress/Select")
        XCTAssertNoThrow(try NetworkRemote.status(Data("<device-info></device-info>".utf8), target))
        XCTAssertThrowsError(try NetworkRemote.status(Data("<html>".utf8), target))
    }

    func testYamahaPhilipsAndDeclaredHTTPKeys() throws {
        let receiver = try RemoteAddress(host: host, kind: .musicCast)
        XCTAssertEqual(try receiver.http(.quieter).url?.query, "volume=down")
        XCTAssertEqual(try receiver.http(.wake).url?.query, "power=on")
        XCTAssertEqual(try receiver.http(.mute, muted: true).url?.query, "enable=true")
        XCTAssertThrowsError(try NetworkRemote.status(Data(#"{"response_code":3}"#.utf8), receiver))
        let philips = try RemoteAddress(host: host, kind: .philips)
        XCTAssertEqual(try philips.http(.menu).url?.absoluteString, "http://192.168.20.7:1925/1/input/key")
        for kind in RemoteProtocol.allCases where !kind.socket {
            let device = try RemoteAddress(host: host, kind: kind, token: "test", entity: "media_player.test")
            for key in kind.buttons {
                let request = try device.http(key, muted: false)
                XCTAssertEqual(request.url?.host, host)
                XCTAssertEqual(request.url?.port, device.port)
            }
        }
    }

    func testSocketDestinationsAndPayloads() throws {
        let samsung = try RemoteAddress(host: host, kind: .samsung, secure: true, token: "1234")
        let request = try samsung.socketRequest()
        XCTAssertEqual(request.url?.scheme, "wss")
        XCTAssertEqual(request.url?.port, 8002)
        XCTAssertEqual(request.url?.host, host)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let key = try RemoteAddress.samsungButton(.up)
        XCTAssertEqual((key["params"] as? [String: String])?["DataOfCmd"], "KEY_UP")
        XCTAssertThrowsError(try RemoteAddress(host: host, kind: .samsung, token: "test&name=bad").socketRequest())
        let lg = try RemoteAddress(host: host, kind: .webOS, token: "pair-key")
        XCTAssertEqual(try lg.socketRequest().url?.port, 3000)
        XCTAssertFalse(try XCTUnwrap(lg.socketRequest().url?.absoluteString).contains("pair-key"))
        XCTAssertEqual((lg.registration()["payload"] as? [String: Any])?["client-key"] as? String, "pair-key")
        let change = try RemoteAddress.webOSButton(.hdmi3)
        XCTAssertEqual((change["payload"] as? [String: Any])?["inputId"] as? String, "HDMI_3")
        XCTAssertEqual(change["uri"] as? String, "ssap://tv/switchInput")
        for command in RemoteProtocol.samsung.buttons { XCTAssertNoThrow(try RemoteAddress.samsungButton(command)) }
        for command in RemoteProtocol.webOS.buttons {
            XCTAssertNoThrow(try RemoteAddress.webOSButton(command, muted: true))
        }
    }
}
