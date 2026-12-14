import Darwin
import Foundation
import XCTest
@testable import DeckCore

/// A short-lived HTTP peer, bound to an OS-assigned port on IPv4 loopback.
/// Only the paths carrying this test's nonce may update the in-memory value.
private final class AccessoryLoopback: @unchecked Sendable {
    private let fd: Int32
    let base: String
    let nonce: String

    init() throws {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard socket >= 0 else { throw POSIXError(.ENOTSOCK) }
        var ready = false
        defer { if !ready { Darwin.close(socket) } }
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let configured = withUnsafeMutablePointer(to: &local) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                Darwin.bind(socket, address, length) == 0 && Darwin.listen(socket, 2) == 0
                    && Darwin.getsockname(socket, address, &length) == 0
            }
        }
        guard configured, local.sin_addr.s_addr == inet_addr("127.0.0.1"), local.sin_port != 0 else {
            throw POSIXError(.EADDRNOTAVAIL)
        }
        fd = socket
        nonce = UUID().uuidString
        base = "http://127.0.0.1:\(UInt16(bigEndian:local.sin_port))/\(nonce)"
        ready = true
    }

    deinit { Darwin.close(fd) }

    private func receive(_ client: Int32) throws -> String {
        var request = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while request.count < 8192 {
            var poller = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&poller, 1, 2000) > 0 else { throw POSIXError(.ETIMEDOUT) }
            let n = Darwin.recv(client, &chunk, chunk.count, 0)
            guard n > 0 else { throw POSIXError(.ECONNRESET) }
            request.append(contentsOf: chunk.prefix(n))
            let text = String(decoding: request, as: UTF8.self)
            if text.contains("\r\n\r\n"), let first = text.components(separatedBy: "\r\n").first { return first }
        }
        throw POSIXError(.EMSGSIZE)
    }

    func serve() throws -> [String] {
        var paths = [String]()
        var value: Int?
        for _ in 0..<2 {
            try Task.checkCancellation()
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&poller, 1, 4000) > 0 else { throw POSIXError(.ETIMEDOUT) }
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { throw POSIXError(.ECONNABORTED) }
            defer { Darwin.close(client) }
            var on: Int32 = 1
            guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0
            else { throw POSIXError(.EINVAL) }
            let line = try receive(client)
            paths.append(line)
            let prefix = "GET /\(nonce)/set?display=42&value="
            let body: String
            if line.hasPrefix(prefix), line.hasSuffix(" HTTP/1.1"),
                let number = Int(line.dropFirst(prefix.count).dropLast(" HTTP/1.1".count))
            {
                value = number
                body = "ok"
            } else if line == "GET /\(nonce)/get?display=42 HTTP/1.1", let value {
                body = " \(value)\n"
            } else {
                throw POSIXError(.EINVAL)
            }
            let bytes = Array(
                "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    .utf8)
            try bytes.withUnsafeBytes { raw in
                guard let address = raw.baseAddress else { throw POSIXError(.EINVAL) }
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.send(client, address.advanced(by: offset), raw.count - offset, 0)
                    guard n > 0 else { throw POSIXError(.EPIPE) }
                    offset += n
                }
            }
        }
        return paths
    }
}

final class IntegrationTransportTests: XCTestCase {
    func testAccessoryHTTPSetReadbackOnlyOnIPv4Loopback() async throws {
        let peer = try AccessoryLoopback()
        var item = Accessory(key: "fixture")
        item.enabled = true
        item.name = "Test"
        item.transport = .url
        item.endpoint = peer.base + "/set?display={display}&value={value}"
        item.readback = peer.base + "/get?display={display}"
        let responder = Task.detached { try peer.serve() }
        defer { responder.cancel() }
        let written = try await item.perform(value: 73, display: 42, reading: false)
        let read = try await item.perform(value: 0, display: 42, reading: true)
        XCTAssertEqual(written, 73)
        XCTAssertEqual(read, 73)
        let paths = try await responder.value
        XCTAssertEqual(
            paths,
            [
                "GET /\(peer.nonce)/set?display=42&value=73 HTTP/1.1",
                "GET /\(peer.nonce)/get?display=42 HTTP/1.1",
            ])
    }

    @MainActor func testAccessoryNotificationUsesOwnUniqueNameAndObject() async throws {
        let identifier = "LumaDeck.Tests.transport." + UUID().uuidString
        let expectedObject = "self-\(getpid())-display-42-value-1"
        let delivered = expectation(description: "Own distributed notification")
        let center = DistributedNotificationCenter.default()
        let token = center.addObserver(forName: .init(identifier), object: expectedObject, queue: .main) { notice in
            XCTAssertEqual(notice.name.rawValue, identifier)
            XCTAssertEqual(notice.object as? String, expectedObject)
            delivered.fulfill()
        }
        defer { center.removeObserver(token) }
        var item = Accessory(key: "fixture")
        item.name = "Test"
        item.transport = .notice
        item.style = .toggle
        item.enabled = true
        item.endpoint = identifier
        item.payload = "self-\(getpid())-display-{display}-value-{value}"
        let sent = try await item.perform(value: 1, display: 42, reading: false)
        XCTAssertEqual(sent, 1)
        await fulfillment(of: [delivered], timeout: 3)
    }
}
