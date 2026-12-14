import LumaLanguage
import Foundation

enum RemoteProtocol: String, Identifiable, CaseIterable {
    case assistant = "Home Assistant"
    case roku = "Hisense / Roku TV"
    case samsung = "Samsung Tizen"
    case webOS = "LG webOS"
    case musicCast = "Yamaha MusicCast"
    case philips = "Philips JointSpace v1"
    var id: String { rawValue }
    var socket: Bool { self == .samsung || self == .webOS }
    var supportsTLS: Bool { self == .assistant || socket }

    var description: String {
        switch self {
        case .assistant:
            return
                L10n.text(
                    "Для VIDAA, Android TV и других устройств, уже подключённых к Home Assistant. Введите IP сервера и сущность media_player.",
                    "For VIDAA, Android TV, and other devices already connected to Home Assistant. Enter the server’s IP address and media_player entity ID."
                )
        case .roku:
            return
                L10n.text(
                    "Для телевизоров на Roku OS. Разрешите управление через мобильные приложения в настройках ТВ. Для Hisense с VIDAA выберите Home Assistant.",
                    "For TVs running Roku OS. Allow control by mobile apps in your TV settings. For Hisense TVs running VIDAA, choose Home Assistant."
                )
        case .samsung:
            return L10n.text(
                "Tizen с локальным WebSocket. При первом подключении разрешите управление на телевизоре.",
                "For Tizen TVs that support local WebSocket connections. Allow remote control on your TV the first time you connect."
            )
        case .webOS:
            return
                L10n.text(
                    "Включите управление с мобильных устройств и подтвердите сопряжение на телевизоре. Требуется поддержка SSAP.",
                    "Enable mobile device control and confirm pairing on your TV. The TV must support SSAP.")
        case .musicCast:
            return
                L10n.text(
                    "Ресивер Yamaha Extended Control. Сначала запросите зоны и доступные команды. Сетевой и USB-плеер общие для всех зон.",
                    "For receivers that support Yamaha Extended Control. Check for available zones and commands first. All zones share the network and USB player."
                )
        case .philips:
            return
                L10n.text(
                    "Для старых телевизоров с открытым JointSpace v1. Для Android TV и защищённого JointSpace v6 используйте Home Assistant.",
                    "For older TVs with open access to JointSpace v1. For Android TV and secured JointSpace v6 devices, use Home Assistant."
                )
        }
    }

    var buttons: [RemoteButton] {
        switch self {
        case .assistant: return [.louder, .quieter, .mute, .play, .pause, .wake, .standby]
        case .roku:
            return [
                .louder, .quieter, .mute, .menu, .back, .play, .up, .down, .left, .right, .enter, .hdmi1, .hdmi2,
                .hdmi3, .hdmi4, .standby,
            ]
        case .samsung:
            return [
                .louder, .quieter, .mute, .menu, .back, .play, .pause, .up, .down, .left, .right, .enter, .source,
                .standby,
            ]
        case .webOS: return [.louder, .quieter, .mute, .play, .pause, .hdmi1, .hdmi2, .hdmi3, .hdmi4, .standby]
        case .musicCast:
            return [.louder, .quieter, .mute, .play, .pause, .hdmi1, .hdmi2, .hdmi3, .hdmi4, .wake, .standby]
        case .philips:
            return [
                .louder, .quieter, .mute, .menu, .back, .play, .pause, .up, .down, .left, .right, .enter, .source,
                .standby,
            ]
        }
    }
}

struct RemoteAddress {
    let host: String
    let port: Int
    let kind: RemoteProtocol
    let secure: Bool
    let token: String
    let entity: String

    init(
        host: String, kind: RemoteProtocol, secure: Bool = false, port: String = "8123",
        token: String = "", entity: String = ""
    ) throws {
        // Canonical four-part private IPv4 literals only. Never resolve hostnames,
        // octal integers, IPv6 aliases, URL components or service-discovery data.
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { UInt8($0) }
        guard host.utf8.count <= 15, bytes.count == 4, parts.count == 4,
            bytes.map({ String($0) }).joined(separator: ".") == host,
            bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) || (bytes[0] == 192 && bytes[1] == 168)
        else {
            throw DeviceIssue(
                L10n.text(
                    "Введите частный IPv4-адрес из сети 10.x.x.x, 172.16–31.x.x или 192.168.x.x.",
                    "Enter a private IPv4 address in the 10.x.x.x, 172.16–31.x.x, or 192.168.x.x range."))
        }
        self.host = host
        self.kind = kind
        self.secure = secure && kind.supportsTLS
        self.token = kind == .assistant || kind.socket ? token : ""
        self.entity = kind == .assistant ? entity : ""
        switch kind {
        case .assistant:
            guard let number = UInt16(port), number > 0 else {
                throw DeviceIssue(L10n.text("Порт должен быть от 1 до 65535.", "Enter a port number from 1 to 65535."))
            }
            self.port = Int(number)
            guard entity.hasPrefix("media_player."), entity.count > 13, entity.count <= 255,
                entity.dropFirst(13).utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 })
            else {
                throw DeviceIssue(
                    L10n.text(
                        "Проверьте имя сущности, например media_player.living_room.",
                        "Check the entity ID. For example, use media_player.living_room."))
            }
            guard !token.isEmpty, token.utf8.count <= 4096,
                token.utf8.allSatisfy({ (33...126).contains($0) })
            else {
                throw DeviceIssue(
                    L10n.text("Проверьте токен Home Assistant.", "Check your Home Assistant access token."))
            }
        case .roku: self.port = 8060
        case .musicCast: self.port = 80
        case .philips: self.port = 1925
        case .samsung: self.port = secure ? 8002 : 8001
        case .webOS: self.port = secure ? 3001 : 3000
        }
    }

    func request(_ path: String, query: [URLQueryItem] = [], post: Bool = false, json: [String: Any]? = nil) throws
        -> URLRequest
    {
        var url = URLComponents()
        url.scheme = kind.socket ? (secure ? "wss" : "ws") : (secure ? "https" : "http")
        url.host = host
        url.port = port
        url.path = path
        if !query.isEmpty { url.queryItems = query }
        guard let address = url.url, address.host == host, address.port == port else {
            throw DeviceIssue(L10n.text("Ошибка локального адреса.", "The local address is invalid."))
        }
        var result = URLRequest(
            url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: kind.socket ? 30 : 8)
        if post || json != nil { result.httpMethod = "POST"; result.httpBody = Data() }
        if let json {
            result.setValue("application/json", forHTTPHeaderField: "Content-Type")
            result.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        if kind == .assistant { result.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return result
    }

    func http(_ button: RemoteButton, source: String? = nil, muted: Bool? = nil, zone: YamahaID = .main) throws
        -> URLRequest
    {
        let unsupported = DeviceIssue(
            L10n.text(
                "Команда не поддерживается выбранным протоколом.",
                "The selected protocol doesn’t support this command."))
        switch kind {
        case .roku:
            if button == .check { return try request("/query/device-info") }
            let names: [RemoteButton: String] = [
                .menu: "Home", .enter: "Select", .back: "Back", .up: "Up", .down: "Down", .left: "Left",
                .right: "Right",
                .louder: "VolumeUp", .quieter: "VolumeDown", .mute: "VolumeMute", .play: "Play", .standby: "PowerOff",
                .hdmi1: "InputHDMI1", .hdmi2: "InputHDMI2", .hdmi3: "InputHDMI3", .hdmi4: "InputHDMI4",
            ]
            guard let key = names[button] else { throw unsupported }
            return try request("/keypress/" + key, post: true)
        case .philips:
            if button == .check { return try request("/1/system") }
            let names: [RemoteButton: String] = [
                .menu: "Home", .enter: "Confirm", .back: "Back", .source: "Source", .up: "CursorUp",
                .down: "CursorDown",
                .left: "CursorLeft", .right: "CursorRight", .louder: "VolumeUp", .quieter: "VolumeDown", .mute: "Mute",
                .play: "PlayPause", .pause: "Pause", .standby: "Standby",
            ]
            guard let key = names[button] else { throw unsupported }
            return try request("/1/input/key", json: ["key": key])
        case .musicCast:
            let base = YamahaReceiver.base
            let route = zone.rawValue + "/"
            let command: (String, String, String)
            switch button {
            case .check: return try request(base + route + "getStatus")
            case .louder, .quieter: command = (route + "setVolume", "volume", button == .louder ? "up" : "down")
            case .standby, .wake: command = (route + "setPower", "power", button == .wake ? "on" : "standby")
            case .hdmi1, .hdmi2, .hdmi3, .hdmi4: command = (route + "setInput", "input", button.rawValue)
            case .mute:
                guard let muted else { throw unsupported }
                command = (route + "setMute", "enable", muted ? "true" : "false")
            case .play, .pause: command = ("netusb/setPlayback", "playback", button.rawValue)
            default: throw unsupported
            }
            return try request(base + command.0, query: [.init(name: command.1, value: command.2)])
        case .assistant:
            if button == .check { return try request("/api/states/" + entity) }
            let names: [RemoteButton: String] = [
                .louder: "volume_up", .quieter: "volume_down", .mute: "volume_mute", .play: "media_play",
                .pause: "media_pause", .wake: "turn_on", .standby: "turn_off", .source: "select_source",
            ]
            guard let command = names[button] else { throw unsupported }
            var body: [String: Any] = ["entity_id": entity]
            if button == .mute {
                guard let muted else { throw unsupported }
                body["is_volume_muted"] = muted
            }
            if button == .source {
                guard let source, Self.safeSource(source) else {
                    throw DeviceIssue(
                        L10n.text("Выберите вход из списка устройства.", "Choose an input from the device’s list."))
                }
                body["source"] = source
            }
            return try request("/api/services/media_player/" + command, json: body)
        default: throw unsupported
        }
    }

    static func safeSource(_ source: String) -> Bool {
        !source.isEmpty && source.count <= 96 && source.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

struct RemoteReply {
    var message: String
    var token: String?
    var sources: [String]?
}

/// No shared cookies, credentials, proxy discovery, caching or redirects.
/// The destination never changes after the user checks the address.
/// The app owns a revocable policy. Both TV and receiver requests must
/// acquire it before opening a session, including WebSocket handshakes.
public protocol RemoteAuthorization: Sendable {
    func withExternalAccess<Result: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Result
    ) async throws -> Result
}

final class NetworkRemote: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let access: any RemoteAuthorization
    init(access: any RemoteAuthorization) { self.access = access }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
        ]
        config.timeoutIntervalForResource = 35
        config.waitsForConnectivity = false
        return config
    }

    func send(_ button: RemoteButton, target: RemoteAddress, source: String? = nil) async throws -> RemoteReply {
        try await access.withExternalAccess { [self] in
            try await transmit(button, target: target, source: source)
        }
    }

    private func transmit(_ button: RemoteButton, target: RemoteAddress, source: String?) async throws -> RemoteReply {
        try Task.checkCancellation()
        let session = URLSession(configuration: Self.configuration(), delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                if target.kind.socket { return try await socket(button, target, session) }
                var muted: Bool?
                if button == .mute && (target.kind == .assistant || target.kind == .musicCast) {
                    let info = try await Self.fetch(target.http(.check), session)
                    guard let value = try Self.status(info, target).mute else {
                        throw DeviceIssue(
                            L10n.text("Нет данных о состоянии звука.", "The device didn’t report its mute status."))
                    }
                    muted = !value
                }
                try Task.checkCancellation()
                let reply = try await Self.fetch(target.http(button, source: source, muted: muted), session)
                if button == .check || target.kind == .musicCast {
                    return try Self.status(reply, target, check: button == .check).result
                }
                return RemoteReply(message: L10n.text("Устройство приняло запрос.", "The device accepted the request."))
            } catch let error as DeviceIssue {
                throw error
            } catch {
                // URL errors can include the endpoint and WebSocket token.
                throw DeviceIssue(
                    L10n.text(
                        "Нет ответа. Проверьте адрес, доступ к локальной сети и настройки устройства. Для TLS нужен действительный сертификат.",
                        "No response. Check the address, local network access, and device settings. TLS requires a valid certificate."
                    )
                )
            }
        } onCancel: {
            // Invalidate only on exit. A concurrently invalidated session
            // can reject creation of the next task with an ObjC exception.
            session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        }
    }

    static func fetch(_ request: URLRequest, _ session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw DeviceIssue(L10n.text("Неожиданный ответ устройства.", "Unexpected response from the device."))
        }
        guard (200...299).contains(http.statusCode) else {
            if (300...399).contains(http.statusCode) {
                throw DeviceIssue(L10n.text("Перенаправление заблокировано.", "Redirect blocked."))
            }
            throw DeviceIssue(
                L10n.text(
                    "Устройство вернуло HTTP \(http.statusCode). Проверьте адрес, протокол и права доступа.",
                    "The device returned HTTP \(http.statusCode). Check the address, protocol, and access permissions.")
            )
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 262144 else {
                throw DeviceIssue(L10n.text("Слишком большой ответ устройства.", "The device’s response is too large."))
            }
            data.append(byte)
        }
        return data
    }

    static func status(_ data: Data, _ target: RemoteAddress, check: Bool = true) throws -> (
        result: RemoteReply, mute: Bool?
    ) {
        let invalid = DeviceIssue(
            L10n.text(
                "Ответ не соответствует выбранному протоколу.", "The response doesn’t match the selected protocol."))
        if target.kind == .roku {
            guard String(decoding: data, as: UTF8.self).contains("<device-info") else { throw invalid }
            return (.init(message: L10n.text("Roku ECP доступен.", "Roku ECP is available.")), nil)
        }
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw invalid }
        switch target.kind {
        case .assistant:
            guard body["entity_id"] as? String == target.entity, let state = body["state"] as? String,
                let attrs = body["attributes"] as? [String: Any]
            else { throw invalid }
            let sources = (attrs["source_list"] as? [String] ?? []).filter(RemoteAddress.safeSource)
            let names = [
                "off": L10n.text("выключено", "off"), "on": L10n.text("включено", "on"),
                "playing": L10n.text("воспроизведение", "playing"), "paused": L10n.text("пауза", "paused"),
                "idle": L10n.text("ожидание", "on standby"),
                "standby": L10n.text("ожидание", "on standby"), "unknown": L10n.text("неизвестно", "unknown"),
                "unavailable": L10n.text("недоступно", "unavailable"),
            ]
            return (
                .init(
                    message: L10n.text("Состояние — ", "Status — ")
                        + (names[state] ?? L10n.text("на связи", "connected")), sources: Array(Set(sources)).sorted()),
                attrs["is_volume_muted"] as? Bool
            )
        case .musicCast:
            guard let code = body["response_code"] as? Int else { throw invalid }
            guard code == 0 else {
                throw DeviceIssue(
                    L10n.text(
                        "MusicCast отклонил запрос (код \(code)).", "MusicCast rejected the request (code \(code))."))
            }
            return (
                .init(
                    message: check
                        ? L10n.text("Ресивер MusicCast доступен.", "The MusicCast receiver is available.")
                        : L10n.text("Ресивер принял запрос.", "The receiver accepted the request.")),
                body["mute"] as? Bool
            )
        case .philips:
            guard body["model"] != nil || body["name"] != nil || body["softwareversion"] != nil else { throw invalid }
            return (.init(message: L10n.text("JointSpace доступен.", "JointSpace is available.")), nil)
        default: throw invalid
        }
    }
}
