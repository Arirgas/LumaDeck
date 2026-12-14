import LumaLanguage
import Foundation
import CryptoKit

/// An outgoing control belongs to exactly one physical display. It cannot
/// be added or invoked via the incoming HTTP or URL handlers.
public struct Accessory: Codable, Equatable, Identifiable, Sendable {
    public enum Style: String, CaseIterable, Codable, Sendable {
        case slider = "Регулятор", toggle = "Выключатель", button = "Кнопка", event = "Событие"
        public var title: String {
            switch self {
            case .slider: return L10n.text(rawValue, "Slider")
            case .toggle: return L10n.text(rawValue, "Switch")
            case .button: return L10n.text(rawValue, "Button")
            case .event: return L10n.text(rawValue, "Event")
            }
        }
    }
    public enum Transport: String, CaseIterable, Codable, Sendable {
        case url = "HTTP / HTTPS", notice = "Уведомление macOS", script = "Файл Bash"
        public var title: String {
            switch self {
            case .url: return L10n.text(rawValue, "HTTP / HTTPS")
            case .notice: return L10n.text(rawValue, "macOS Notification")
            case .script: return L10n.text(rawValue, "Bash Script")
            }
        }
    }
    public enum Event: String, CaseIterable, Codable, Sendable {
        case connect = "Подключение", disconnect = "Отключение", wake = "Пробуждение", sleep = "Сон", hdr =
            "HDR включён", sdr = "HDR выключен", mode = "Смена режима"
        public var title: String {
            switch self {
            case .connect: return L10n.text(rawValue, "Display Connected")
            case .disconnect: return L10n.text(rawValue, "Display Disconnected")
            case .wake: return L10n.text(rawValue, "Mac Wakes")
            case .sleep: return L10n.text(rawValue, "Mac Sleeps")
            case .hdr: return L10n.text(rawValue, "HDR On")
            case .sdr: return L10n.text(rawValue, "HDR Off")
            case .mode: return L10n.text(rawValue, "Display Mode Changed")
            }
        }
    }
    public var id = UUID()
    public var key: String
    public var name = ""
    public var style = Style.slider
    public var transport = Transport.url
    public var event = Event.connect
    public var endpoint = ""
    public var readback = ""
    public var payload = "{value}"
    public var minValue = 0
    public var maxValue = 100
    public var digest = ""
    public var enabled = false
    public var interval = 0
    public init(key: String) { self.key = key }
    public var bounds: ClosedRange<Int> {
        style == .slider && (-100000...100000).contains(minValue) && (-100000...100000).contains(maxValue)
            && minValue < maxValue ? minValue...maxValue : 0...1
    }
    public var canRead: Bool { (style == .slider || style == .toggle) && transport != .notice && !readback.isEmpty }
    public func replacing(_ text: String, value: Int, display: UInt32) -> String {
        text.replacingOccurrences(of: "{value}", with: String(value)).replacingOccurrences(
            of: "{display}", with: String(display))
    }
    public func url(value: Int, display: UInt32, reading: Bool) throws -> URL {
        let text = replacing(reading ? readback : endpoint, value: value, display: display)
        guard text.utf8.count <= 4096, !text.contains("{"), !text.contains("}"),
            let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
            url.user == nil, url.password == nil, let host = url.host, !host.isEmpty, url.fragment == nil
        else { throw DisplayError(L10n.text("Проверьте адрес HTTP или HTTPS.", "Check the HTTP or HTTPS address.")) }
        return url
    }
    public static func loadScript(_ url: URL) throws -> (code: String, digest: String) {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw DisplayError(L10n.text("Выберите обычный файл Bash.", "Select a regular Bash script file."))
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 65537), data.count <= 65536, !data.contains(0),
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        else {
            throw DisplayError(L10n.text("Нужен файл UTF-8 до 64 КБ.", "Choose a UTF-8 file no larger than 64 KB."))
        }
        return (text, Data(SHA256.hash(data: data)).base64EncodedString())
    }
    public func validate() throws {
        guard !key.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !endpoint.isEmpty else {
            throw DisplayError(L10n.text("Укажите название и действие.", "Enter a name and choose an action."))
        }
        if style == .slider && (bounds.lowerBound != minValue || bounds.upperBound != maxValue) {
            throw DisplayError(
                L10n.text(
                    "Укажите возрастающий диапазон от −100000 до 100000.",
                    "Enter a range from −100,000 to 100,000, with the smaller value first."))
        }
        switch transport {
        case .url:
            _ = try url(value: bounds.lowerBound, display: 1, reading: false)
            if canRead { _ = try url(value: 0, display: 1, reading: true) }
        case .script:
            guard endpoint.hasPrefix("/"), !digest.isEmpty else {
                throw DisplayError(L10n.text("Сначала выберите файл.", "Select a file first."))
            }
        case .notice:
            guard endpoint.utf8.count < 256, !payload.isEmpty, payload.utf8.count <= 2048,
                endpoint.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
            else {
                throw DisplayError(
                    L10n.text("Проверьте имя и текст уведомления.", "Check the notification name and message."))
            }
        }
    }
    public func parse(_ reply: String) throws -> Int {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if style == .toggle {
            if ["true", "on"].contains(text.lowercased()) { return 1 }
            if ["false", "off"].contains(text.lowercased()) { return 0 }
        }
        guard let value = Int(text), bounds.contains(value) else {
            throw DisplayError(
                L10n.text(
                    "Ожидается целое число в заданном диапазоне.", "Enter a whole number within the specified range."))
        }
        return value
    }
}

private final class AccessorySession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}
extension Accessory {
    public func localOnly(reading: Bool) -> Bool {
        if transport == .notice { return true }
        guard transport == .url, let target = try? url(value: bounds.lowerBound, display: 1, reading: reading) else {
            return false
        }
        return OutboundPolicy.loopback(target) != nil
    }

    public func perform(
        value: Int, display: UInt32, reading: Bool, access: OutboundPolicy = OutboundPolicy()
    ) async throws -> Int {
        try validate()
        guard enabled, bounds.contains(value), !reading || canRead else {
            throw DisplayError(L10n.text("Действие недоступно.", "This action is unavailable."))
        }
        if transport == .notice {
            return try await execute(value: value, display: display, reading: reading, access: access)
        }
        // Check the final URL after template expansion, including readback.
        if transport == .url,
            let local = OutboundPolicy.loopback(try url(value: value, display: display, reading: reading))
        {
            return try await execute(value: value, display: display, reading: reading, access: access, local: local)
        }
        return try await access.withExternalAccess {
            try await execute(value: value, display: display, reading: reading, access: access)
        }
    }

    private func execute(
        value: Int, display: UInt32, reading: Bool, access: OutboundPolicy, local: URL? = nil
    ) async throws -> Int {
        try Task.checkCancellation()
        let response: String
        switch transport {
        case .notice:
            DistributedNotificationCenter.default().postNotificationName(
                .init(endpoint), object: replacing(payload, value: value, display: display), userInfo: nil,
                deliverImmediately: true)
            return value
        case .url:
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.urlCache = nil
            cfg.httpCookieStorage = nil
            if local != nil {
                cfg.connectionProxyDictionary = [
                    "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                    "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
                ]
            }
            cfg.urlCredentialStorage = nil
            cfg.timeoutIntervalForResource = 8
            let session = URLSession(configuration: cfg, delegate: AccessorySession(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let target = try local ?? url(value: value, display: display, reading: reading)
            try Task.checkCancellation()
            response = try await withTaskCancellationHandler {
                let (stream, result) = try await session.bytes(
                    for: URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6))
                guard let http = result as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    throw DisplayError(
                        L10n.text("Устройство вернуло ошибку HTTP.", "The device returned an HTTP error."))
                }
                if !reading { return "" }
                var data = Data()
                for try await byte in stream {
                    guard data.count < 16384 else {
                        throw DisplayError(
                            L10n.text("Ответ устройства слишком длинный.", "The response from the device is too long."))
                    }
                    data.append(byte)
                }
                return String(decoding: data, as: UTF8.self)
            } onCancel: {
                session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
            }
        case .script:
            let script = try Self.loadScript(URL(fileURLWithPath: endpoint))
            guard script.digest == digest else {
                throw DisplayError(
                    L10n.text(
                        "Файл изменился. Проверьте код и заново выберите его в редакторе.",
                        "The file has changed. Review the script and select it again in the editor."))
            }
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [
                "--noprofile", "--norc", "-c", script.code, "LumaDeck", reading ? "get" : "set", String(value),
                String(display), event.rawValue,
            ]
            process.environment = [
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8",
            ]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try Task.checkCancellation()
            try access.launch(process)
            let output = pipe.fileHandleForReading
            defer { try? output.close(); if process.isRunning { process.terminate() } }
            guard fcntl(output.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
                throw DisplayError(L10n.text("Не удалось прочитать вывод.", "Couldn’t read the output."))
            }
            var result = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    throw DisplayError(
                        L10n.text("Сценарий не ответил за 8 секунд.", "The script didn’t respond within 8 seconds."))
                }
                let amount = Darwin.read(output.fileDescriptor, &buffer, buffer.count)
                if amount > 0 {
                    guard result.count + amount <= 16384 else {
                        throw DisplayError(
                            L10n.text("Ответ сценария слишком длинный.", "The script’s response is too long."))
                    }
                    result.append(contentsOf: buffer.prefix(amount))
                } else if amount < 0 && errno != EAGAIN && errno != EINTR {
                    throw DisplayError(L10n.text("Ошибка чтения ответа.", "Couldn’t read the response."))
                } else if !process.isRunning && amount == 0 {
                    break
                } else {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            guard process.terminationStatus == 0 else {
                throw DisplayError(L10n.text("Сценарий вернул ошибку.", "The script returned an error."))
            }
            response = String(decoding: result, as: UTF8.self)
        }
        return try reading ? parse(response) : value
    }
}
