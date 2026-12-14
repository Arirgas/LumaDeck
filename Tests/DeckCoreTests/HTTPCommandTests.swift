import Darwin
import Foundation
import XCTest
@testable import DeckCore

final class HTTPCommandTests: XCTestCase {
    let token = String(repeating: "a1", count: 32)

    private func request(port: UInt16 = 55123, key: String? = nil, body: String = #"["status"]"#) -> String {
        [
            "POST /v1/command HTTP/1.1", "Host: 127.0.0.1:\(port)", "Authorization: Bearer \(key ?? token)",
            "Content-Type: application/json", "Content-Length: \(body.utf8.count)", "Connection: close", "", body,
        ].joined(separator: "\r\n")
    }

    private func parse(_ raw: String) throws -> HTTPCommand? {
        try HTTPCommand.parse(Data(raw.utf8), port: 55123, token: token)
    }

    func testPartialPacketsNeverExecute() throws {
        let wire = Data(request().utf8)
        for end in 0..<wire.count {
            XCTAssertNil(try HTTPCommand.parse(wire.prefix(end), port: 55123, token: token))
        }
        let status = try XCTUnwrap(try HTTPCommand.parse(wire, port: 55123, token: token))
        XCTAssertEqual(status.arguments, ["status"])
        XCTAssertTrue(status.readOnly)
    }

    func testRequiresLoopbackHostSessionAndSameEndpoint() {
        let good = request()
        for (old, new) in [
            ("127.0.0.1", "localhost"), ("127.0.0.1", "example.com"), ("55123", "55124"),
            ("POST", "GET"), ("POST", "OPTIONS"), ("/v1/command", "/v1/command?token=other"),
            ("Bearer ", "Basic "), ("HTTP/1.1", "HTTP/1.0"), ("application/json", "text/plain"),
        ] {
            XCTAssertThrowsError(try parse(good.replacingOccurrences(of: old, with: new)))
        }
        XCTAssertThrowsError(try parse(request(key: String(repeating: "b2", count: 32))))
        XCTAssertThrowsError(try parse(good.replacingOccurrences(of: "Authorization: Bearer \(token)\r\n", with: "")))
    }

    func testRefusesBrowserAndAmbiguousHeaders() {
        for header in [
            "Origin: null", "origin: https://example.com", "Referer: http://127.0.0.1",
            "Sec-Fetch-Site: cross-site", "Sec-Fetch-Mode: cors", "X-Forwarded-Host: example.com",
            "Host: 127.0.0.1:55123", "Content-Length: 10", "Authorization: Bearer \(token)",
            "Transfer-Encoding: chunked", "Content-Encoding: gzip", "Expect: 100-continue", " Host: test",
        ] {
            let raw = request().replacingOccurrences(of: "Connection: close", with: header)
            XCTAssertThrowsError(try parse(raw), header)
        }
    }

    func testLengthLimitsAndOnlyOneCommand() {
        XCTAssertThrowsError(try parse(String(repeating: "x", count: HTTPCommand.maxHeader)))
        XCTAssertThrowsError(try parse(request(body: String(repeating: "x", count: HTTPCommand.maxBody + 1))))
        XCTAssertThrowsError(try parse(request() + request()))
        XCTAssertThrowsError(try parse(request().replacingOccurrences(of: "Length: 10", with: "Length: +10")))
        for invalid in [
            #"{"command":"status"}"#, #"["reset",1]"#, #"["status","stop"]"#, #"[]"#,
            #"["state","0"]"#, #"["light","1","nan"]"#, #"["state","2\u000a"]"#,
        ] {
            XCTAssertThrowsError(try parse(request(body: invalid)))
        }
    }

    func testOnlyAllowlistedCommandsAndQuotedModes() throws {
        let mode = "42:1728 × 1117  HiDPI:6000"
        let line = try HTTPCommand(line: "LumaDeck ctl mode 1 \"\(mode)\"")
        XCTAssertEqual(line.arguments, ["mode", "1", mode])
        XCTAssertFalse(line.readOnly)
        XCTAssertEqual(try HTTPCommand(line: "ctl state 3").arguments, ["state", "3"])
        XCTAssertTrue(try HTTPCommand(line: "profiles").readOnly)
        XCTAssertFalse(try HTTPCommand(line: "profile \(UUID().uuidString)").readOnly)
        XCTAssertFalse(try HTTPCommand(line: "tone 1 on").readOnly)
        for invalid in [
            "", "LumaDeck list", "help ; echo", "status\nvirtuals", "state -1", "reset 3 4",
            "night 1 true", "light 1 NaN", "open .", "profile unknown", "mode 1 \"incomplete",
        ] {
            XCTAssertThrowsError(try HTTPCommand(line: invalid), invalid)
        }
    }

    func testModeIdentifiersMatchNativeAndHiDPISizes() throws {
        for pixels in [PixelSize(1920, 1080, 1920, 1080), PixelSize(1920, 1080, 3840, 2160)] {
            let id = Mode(size: pixels, hz: 59.94, systemID: 42).id
            let args = ["mode", "1", id]
            let body = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
            XCTAssertEqual(try HTTPCommand(line: "mode 1 \"\(id)\"").arguments, args)
            XCTAssertEqual(try parse(request(body: body))?.arguments, args)
        }
        XCTAssertThrowsError(try HTTPCommand(line: "mode 1 \"42:1920 × 1080  1×:5994\""))
    }

    func testWireReplyContainsStructuredDataNoCORSAndNoCaching() throws {
        let reply = HTTPCommand.response(status: 200, text: #"[{"name":"Ночь"}]"#, rawJSON: true)
        let split = try XCTUnwrap(reply.range(of: Data("\r\n\r\n".utf8)))
        let header = String(decoding: reply[..<split.lowerBound], as: UTF8.self)
        let body = reply[split.upperBound...]
        XCTAssertTrue(header.contains("Content-Length: \(body.count)"))
        XCTAssertTrue(header.contains("Cache-Control: no-store"))
        XCTAssertFalse(header.lowercased().contains("access-control-allow-origin"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual((json["value"] as? [[String: String]])?.first?["name"], "Ночь")
    }

    // Only the test handler below is reachable. These requests never instantiate
    // Deck, open a display or invoke a real app action.
    func testLoopbackSessionRotationAndReadOnlyHandler() async throws {
        let first = try LoopbackHTTPServer { command in
            guard command.readOnly else { throw HTTPCommand.Failure.denied }
            return #"{"test":true}"#
        }
        defer { first.stop() }
        XCTAssertGreaterThan(first.port, 0)
        XCTAssertEqual(first.token.utf8.count, 64)
        let packet = request(port: first.port, key: first.token)
        let port = first.port
        let valid = try await Task.detached { try Self.send(packet, to: port) }.value
        XCTAssertTrue(valid.hasPrefix("HTTP/1.1 200 "))
        XCTAssertTrue(valid.contains(#""test":true"#))
        let write = request(port: port, key: first.token, body: #"["reset","1"]"#)
        let rejected = try await Task.detached { try Self.send(write, to: port) }.value
        XCTAssertTrue(rejected.hasPrefix("HTTP/1.1 403 "))
        first.stop()
        let next = try LoopbackHTTPServer { _ in
            XCTFail("Stale token reached a handler"); return ""
        }
        defer { next.stop() }
        XCTAssertNotEqual(first.token, next.token)
        let stale = request(port: next.port, key: first.token)
        let denied = try await Task.detached { try Self.send(stale, to: next.port) }.value
        XCTAssertTrue(denied.hasPrefix("HTTP/1.1 401 "))
    }

    func testReadDeadlineOnUnfinishedPacket() async throws {
        let session = try LoopbackHTTPServer { _ in
            XCTFail("Incomplete request"); return ""
        }
        defer { session.stop() }
        let response = try await Task.detached { try Self.send("POST /v1/command HTTP/1.1\r\n", to: session.port) }
            .value
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 408 "))
    }

    private static func send(_ text: String, to port: UInt16) throws -> String {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw HTTPCommand.Failure.unavailable }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 6, tv_usec: 0)
        var flag: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, 4) == 0
        else { throw HTTPCommand.Failure.unavailable }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        address.sin_port = port.bigEndian
        let status = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard status == 0 else { throw HTTPCommand.Failure.unavailable }
        try Data(text.utf8).withUnsafeBytes { bytes in
            guard Darwin.send(fd, bytes.baseAddress!, bytes.count, 0) == bytes.count else {
                throw HTTPCommand.Failure.unavailable
            }
        }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = Darwin.recv(fd, &bytes, 1024, 0)
            guard count >= 0 else { throw HTTPCommand.Failure.timeout }
            if count == 0 { break }
            result.append(contentsOf: bytes.prefix(count))
        }
        return String(decoding: result, as: UTF8.self)
    }
}

extension HTTPCommandTests {
    func testSignalAndPerChannelGammaAreSeparated() throws {
        let signal = try HTTPCommand(line: "signal 3")
        XCTAssertTrue(signal.readOnly)
        XCTAssertThrowsError(try HTTPCommand(line: "signal 3 HDR10"))
        for channel in ["redGamma", "greenGamma", "blueGamma"] {
            XCTAssertFalse(try HTTPCommand(line: "\(channel) 3 100").readOnly)
            XCTAssertThrowsError(try HTTPCommand(line: "\(channel) 3 NaN"))
        }
        for item in ["bash 3 test", "accessory 3 1", "notify 3 1", "action 3 2"] {
            XCTAssertThrowsError(try HTTPCommand(line: item))
        }
    }
}
