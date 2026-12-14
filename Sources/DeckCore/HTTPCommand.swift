import LumaLanguage
import Darwin
import Foundation
import Security

/// One allowlisted command. Both the local text box and the HTTP endpoint pass
/// arguments directly to Deck.runCommand. No shell, interpolation or subprocess.
public struct HTTPCommand: Equatable, Sendable {
    public enum Failure: Int, LocalizedError, Sendable {
        case malformed = 400, unauthenticated = 401, denied = 403, notFound = 404, timeout = 408
        case tooLarge = 413, unsupported = 415, invalid = 422, unavailable = 503

        public var errorDescription: String? {
            switch self {
            case .malformed:
                return L10n.text("Проверьте заголовки и формат JSON.", "Check the request headers and JSON format.")
            case .unauthenticated:
                return L10n.text("Требуется токен текущего сеанса.", "Enter the token for the current session.")
            case .denied: return L10n.text("Доступ запрещён.", "Access denied.")
            case .notFound: return L10n.text("Используйте POST /v1/command.", "Use POST /v1/command.")
            case .timeout: return L10n.text("Истекло время приёма запроса.", "The request timed out.")
            case .tooLarge: return L10n.text("Превышен допустимый размер данных.", "The request is too large.")
            case .unsupported:
                return L10n.text("Требуется Content-Type application/json.", "Set Content-Type to application/json.")
            case .invalid:
                return L10n.text(
                    "Проверьте имя команды и аргументы. Для справки введите help.",
                    "Check the command name and arguments. Type help for a list of commands.")
            case .unavailable: return L10n.text("Локальный сервер недоступен.", "The local server is unavailable.")
            }
        }
    }

    public let arguments: [String]
    public let readOnly: Bool
    static let maxHeader = 4096
    static let maxBody = 4096
    static let maxPacket = maxHeader + maxBody
    private static let separator = Data([13, 10, 13, 10])
    private static let fields: Set<String> = [
        "host", "authorization", "content-type", "content-length", "user-agent", "accept",
        "accept-encoding", "accept-language", "connection", "cache-control",
    ]

    public init(line: String) throws {
        guard line.utf8.count <= Self.maxBody,
            !line.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) && $0.value != 9
            })
        else { throw Failure.invalid }
        var rest = line.trimmingCharacters(in: .whitespaces)[...]
        if let first = rest.split(maxSplits: 1, whereSeparator: \.isWhitespace).first, first == "LumaDeck" {
            rest = rest.dropFirst(first.count).drop(while: \.isWhitespace)
            guard rest.hasPrefix("ctl ") || rest.hasPrefix("ctl\t") else { throw Failure.invalid }
        }
        if rest.hasPrefix("ctl ") || rest.hasPrefix("ctl\t") {
            rest = rest.dropFirst(3).drop(while: \.isWhitespace)
        }
        var args = rest.split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init)
        if args.count == 3, let first = args[2].first, first == "\"" || first == "'" {
            guard args[2].count > 2, args[2].last == first else { throw Failure.invalid }
            args[2] = String(args[2].dropFirst().dropLast())
        }
        try self.init(arguments: args)
    }

    public init(arguments args: [String]) throws {
        guard let action = args.first, args.count <= 3,
            args.allSatisfy({
                !$0.isEmpty && $0.utf8.count <= 512 && $0.rangeOfCharacter(from: .controlCharacters) == nil
            })
        else { throw Failure.invalid }
        let queries = ["status", "profiles", "virtuals"]
        if queries.contains(action) {
            guard args.count == 1 else { throw Failure.invalid }
        } else if action == "profile" || action == "virtual" {
            guard args.count == 2, UUID(uuidString: args[1]) != nil else { throw Failure.invalid }
        } else {
            guard args.count >= 2, let id = UInt32(args[1]), id != 0, String(id) == args[1] else {
                throw Failure.invalid
            }
            switch action {
            case "reset", "state", "signal":
                guard args.count == 2 else { throw Failure.invalid }
            case "night", "tone", "ambient", "hdr":
                guard args.count == 3, ["on", "off"].contains(args[2]) else { throw Failure.invalid }
            case "preset":
                guard args.count == 3, let index = Int(args[2]), index >= 0 else { throw Failure.invalid }
            case "mode":
                // Mode.id includes spaces and a multiplication sign. Keep it as a
                // single argument and let runCommand match it against the live modes.
                guard args.count == 3,
                    args[2].range(
                        of: #"^-?[0-9]+:[0-9]+ × [0-9]+(?:  HiDPI)?:[0-9]+$"#, options: .regularExpression
                    ) != nil
                else { throw Failure.invalid }
            case "light", "dim", "temperature", "contrast", "gamma", "redGamma", "greenGamma", "blueGamma", "tint",
                "red", "green", "blue", "boost", "nits":
                guard args.count == 3, let value = Double(args[2]), value.isFinite else { throw Failure.invalid }
            default: throw Failure.invalid
            }
        }
        arguments = args
        readOnly = queries.contains(action) || action == "state" || action == "signal"
    }

    /// nil means that another chunk is needed. The header allowlist excludes
    /// Origin, Referer, Sec-Fetch-*, proxy headers and alternate message framing.
    public static func parse(_ packet: Data, port: UInt16, token: String) throws -> Self? {
        guard packet.count <= maxPacket else { throw Failure.tooLarge }
        guard let separatorRange = packet.range(of: separator) else {
            if packet.count >= maxHeader { throw Failure.tooLarge }
            return nil
        }
        let head = packet[..<separatorRange.lowerBound]
        guard head.count + separator.count <= maxHeader else { throw Failure.tooLarge }
        guard head.allSatisfy({ (32...126).contains($0) || $0 == 13 || $0 == 10 }),
            let raw = String(data: head, encoding: .ascii)
        else { throw Failure.malformed }
        let lines = raw.components(separatedBy: "\r\n")
        guard lines.first == "POST /v1/command HTTP/1.1" else { throw Failure.notFound }
        guard lines.count <= fields.count + 1 else { throw Failure.denied }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.contains("\r"), !line.contains("\n")
            else {
                throw Failure.malformed
            }
            let key = line[..<colon].lowercased()
            guard fields.contains(key) else { throw Failure.denied }
            guard headers[key] == nil else { throw Failure.malformed }
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["host"] == "127.0.0.1:\(port)" else { throw Failure.denied }
        let expected = ("Bearer " + token).utf8
        let actual = (headers["authorization"] ?? "").utf8
        guard !token.isEmpty, actual.count == expected.count,
            zip(actual, expected).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0
        else { throw Failure.unauthenticated }
        if let connection = headers["connection"]?.lowercased(), !["close", "keep-alive"].contains(connection) {
            throw Failure.denied
        }
        guard let type = headers["content-type"]?.lowercased(),
            ["application/json", "application/json; charset=utf-8", "application/json;charset=utf-8"].contains(type)
        else { throw Failure.unsupported }
        guard let size = headers["content-length"], let count = Int(size), count > 0, String(count) == size else {
            throw Failure.malformed
        }
        guard count <= maxBody else { throw Failure.tooLarge }
        let body = packet[separatorRange.upperBound...]
        guard body.count >= count else { return nil }
        guard body.count == count, !body.contains(0), String(data: body, encoding: .utf8) != nil,
            let args = try? JSONDecoder().decode([String].self, from: body)
        else { throw Failure.malformed }
        return try Self(arguments: args)
    }

    static func response(status: Int, text: String, rawJSON: Bool = false) -> Data {
        guard text.utf8.count <= 512 * 1024 else {
            return response(status: 413, text: L10n.text("Ответ слишком большой.", "The response is too large."))
        }
        let content: [String: Any]
        if status == 200 {
            let value: Any = rawJSON ? (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text : text
            content = ["ok": true, "value": value]
        } else {
            content = ["ok": false, "error": text]
        }
        let payload =
            (try? JSONSerialization.data(withJSONObject: content, options: [.withoutEscapingSlashes])) ?? Data()
        let reason =
            HTTPURLResponse.localizedString(forStatusCode: status).allSatisfy(\.isASCII)
            ? HTTPURLResponse.localizedString(forStatusCode: status) : (status == 200 ? "OK" : "Error")
        let challenge = status == 401 ? "WWW-Authenticate: Bearer\r\n" : ""
        let headers =
            "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\n"
            + "Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
            + challenge + "Content-Length: \(payload.count)\r\n\r\n"
        return Data(headers.utf8) + payload
    }
}

/// A session binds an ephemeral IPv4 loopback port and accepts at most four
/// simultaneous requests. All descriptors are nonblocking. Deadlines are
/// absolute so that a slow sender cannot extend a request by dripping bytes.
public final class LoopbackHTTPServer: @unchecked Sendable {
    public typealias Handler = @MainActor @Sendable (HTTPCommand) throws -> String
    public let port: UInt16
    public let token: String
    private let listener: DispatchSourceRead
    private let slots = DispatchSemaphore(value: 4)
    private let handler: Handler
    private typealias Failure = HTTPCommand.Failure

    public init(handler: @escaping Handler) throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Failure.unavailable
        }
        token = bytes.map { String(format: "%02x", $0) }.joined()
        self.handler = handler
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw Failure.unavailable }
        var owned = false
        defer { if !owned { close(fd) } }
        let loopback = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = loopback
        address.sin_port = 0
        var size = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.bind(fd, socketAddress, size) == 0 && getsockname(fd, socketAddress, &size) == 0
            }
        }
        guard bound, address.sin_addr.s_addr == loopback.s_addr, address.sin_port != 0,
            Self.configure(fd), listen(fd, 4) == 0
        else { throw Failure.unavailable }
        port = UInt16(bigEndian: address.sin_port)
        let queue = DispatchQueue(label: "org.lumadeck.http.accept", qos: .utility)
        listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        listener.setCancelHandler { close(fd) }
        listener.setEventHandler { [weak self] in self?.acceptOne(fd) }
        owned = true
        listener.resume()
    }

    public func stop() { listener.cancel() }
    deinit { stop() }

    private static func configure(_ fd: Int32) -> Bool {
        var flag: Int32 = 1
        return fcntl(fd, F_SETFL, O_NONBLOCK) != -1 && fcntl(fd, F_SETFD, FD_CLOEXEC) != -1
            && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    private func acceptOne(_ fd: Int32) {
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let client = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &size) }
        }
        guard client >= 0 else { return }
        guard address.sin_family == AF_INET, address.sin_addr.s_addr == INADDR_LOOPBACK.bigEndian,
            Self.configure(client), slots.wait(timeout: .now()) == .success
        else { close(client); return }
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { close(client); slots.signal() }
            serve(client)
        }
    }

    private func ready(_ fd: Int32, event: Int32, before deadline: TimeInterval) -> Bool {
        var item = pollfd(fd: fd, events: Int16(event), revents: 0)
        while !listener.isCancelled {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { return false }
            let status = poll(&item, 1, Int32(min(100, ceil(remaining * 1000))))
            if status > 0 { return item.revents & Int16(event) != 0 }
            if status < 0 && errno != EINTR { return false }
        }
        return false
    }

    private func receive(_ fd: Int32, before deadline: TimeInterval) throws -> HTTPCommand {
        var request = Data()
        var chunk = [UInt8](repeating: 0, count: 2048)
        while ready(fd, event: POLLIN, before: deadline) {
            let count = Darwin.recv(fd, &chunk, 2048, 0)
            if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard count > 0 else { throw Failure.malformed }
            request.append(contentsOf: chunk.prefix(count))
            if let command = try HTTPCommand.parse(request, port: port, token: token) { return command }
        }
        throw Failure.timeout
    }

    private func serve(_ fd: Int32) {
        let response: Data
        do {
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            let command = try receive(fd, before: deadline)
            let result: String = try DispatchQueue.main.sync { [self] in
                guard !listener.isCancelled else { throw Failure.unavailable }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timeout }
                return try handler(command)
            }
            response = HTTPCommand.response(status: 200, text: result, rawJSON: command.readOnly)
        } catch {
            let status = (error as? Failure)?.rawValue ?? 422
            response = HTTPCommand.response(status: status, text: error.localizedDescription)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        response.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count, ready(fd, event: POLLOUT, before: deadline) {
                let sent = Darwin.send(fd, start.advanced(by: offset), bytes.count - offset, 0)
                if sent < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard sent > 0 else { return }
                offset += sent
            }
        }
    }
}
