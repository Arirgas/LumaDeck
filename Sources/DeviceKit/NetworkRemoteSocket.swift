import Foundation

extension RemoteAddress {
    func socketRequest() throws -> URLRequest {
        if kind == .webOS { return try request("/") }
        guard kind == .samsung else { throw DeviceIssue("Нужен протокол WebSocket.") }
        var params = [URLQueryItem(name: "name", value: Data("LumaDeck".utf8).base64EncodedString())]
        if !token.isEmpty {
            guard token.count <= 256, token.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw DeviceIssue("Некорректный токен Samsung.")
            }
            params.append(.init(name: "token", value: token))
        }
        return try request("/api/v2/channels/samsung.remote.control", query: params)
    }

    static func samsungButton(_ button: RemoteButton) throws -> [String: Any] {
        let keys: [RemoteButton: String] = [
            .louder: "VOLUP", .quieter: "VOLDOWN", .mute: "MUTE", .standby: "POWER", .menu: "HOME", .back: "RETURN",
            .up: "UP", .down: "DOWN", .left: "LEFT", .right: "RIGHT", .enter: "ENTER", .play: "PLAY", .pause: "PAUSE",
            .source: "SOURCE",
        ]
        guard let key = keys[button] else { throw DeviceIssue("Клавиша недоступна на Samsung.") }
        return [
            "method": "ms.remote.control",
            "params": [
                "Cmd": "Click", "TypeOfRemote": "SendRemoteKey",
                "Option": "false", "DataOfCmd": "KEY_" + key,
            ],
        ]
    }

    func registration() -> [String: Any] {
        var payload: [String: Any] = [
            "pairingType": "PROMPT", "forcePairing": false,
            "manifest": [
                "manifestVersion": 1, "appVersion": "1.0",
                "permissions": [
                    "CONTROL_AUDIO", "CONTROL_POWER", "CONTROL_INPUT_TV", "CONTROL_INPUT_MEDIA_PLAYBACK",
                    "READ_INPUT_DEVICE_LIST", "READ_CURRENT_CHANNEL",
                ],
            ],
        ]
        if !token.isEmpty { payload["client-key"] = token }
        return ["id": "pair", "type": "register", "payload": payload]
    }

    static func webOSButton(_ button: RemoteButton, muted: Bool? = nil) throws -> [String: Any] {
        let actions: [RemoteButton: String] = [
            .louder: "audio/volumeUp", .quieter: "audio/volumeDown", .mute: "audio/setMute", .check: "audio/getStatus",
            .standby: "system/turnOff", .play: "media.controls/play", .pause: "media.controls/pause",
            .hdmi1: "tv/switchInput", .hdmi2: "tv/switchInput", .hdmi3: "tv/switchInput", .hdmi4: "tv/switchInput",
        ]
        guard let action = actions[button] else { throw DeviceIssue("Действие недоступно на LG.") }
        var payload: [String: Any] = [:]
        if action == "tv/switchInput" { payload["inputId"] = "HDMI_" + button.rawValue.suffix(1) }
        if button == .mute {
            guard let muted else { throw DeviceIssue("Нет данных о состоянии звука.") }
            payload["mute"] = muted
        }
        return ["id": button.rawValue, "type": "request", "uri": "ssap://" + action, "payload": payload]
    }
}

extension NetworkRemote {
    func socket(_ button: RemoteButton, _ target: RemoteAddress, _ session: URLSession) async throws -> RemoteReply {
        try Task.checkCancellation()
        let socket = session.webSocketTask(with: try target.socketRequest())
        socket.maximumMessageSize = 131072
        let timeout = Task {
            try await Task.sleep(nanoseconds: 30_000_000_000)
            socket.cancel()
        }
        defer {
            timeout.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
        }
        try Task.checkCancellation()
        socket.resume()
        if target.kind == .samsung {
            let frame = try await Self.awaitFrame(socket) { $0["event"] as? String == "ms.channel.connect" }
            let token = (frame["data"] as? [String: Any])?["token"] as? String
            if button != .check {
                try await Self.write(RemoteAddress.samsungButton(button), socket)
            }
            return RemoteReply(
                message: button == .check ? "Samsung подключён." : "Клавиша отправлена в канал Samsung.", token: token)
        }
        try await Self.write(target.registration(), socket)
        let connected = try await Self.awaitFrame(socket) { $0["type"] as? String == "registered" }
        let token = (connected["payload"] as? [String: Any])?["client-key"] as? String
        guard button != .check else { return RemoteReply(message: "LG webOS подключён.", token: token) }
        var muted: Bool?
        if button == .mute {
            let state = try await Self.webCall(.check, nil, socket)
            guard let value = state["mute"] as? Bool ?? state["muteStatus"] as? Bool else {
                throw DeviceIssue("Телевизор не сообщает состояние звука.")
            }
            muted = !value
        }
        _ = try await Self.webCall(button, muted, socket)
        return RemoteReply(message: "LG принял команду.", token: token)
    }

    private static func webCall(_ button: RemoteButton, _ muted: Bool?, _ socket: URLSessionWebSocketTask) async throws
        -> [String: Any]
    {
        try await write(RemoteAddress.webOSButton(button, muted: muted), socket)
        let frame = try await awaitFrame(socket) { $0["id"] as? String == button.rawValue }
        guard frame["type"] as? String == "response", let payload = frame["payload"] as? [String: Any],
            payload["returnValue"] as? Bool != false
        else {
            throw DeviceIssue("Телевизор отклонил запрос.")
        }
        return payload
    }

    private static func write(_ message: [String: Any], _ socket: URLSessionWebSocketTask) async throws {
        try Task.checkCancellation()
        let data = try JSONSerialization.data(withJSONObject: message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private static func awaitFrame(_ socket: URLSessionWebSocketTask, where match: ([String: Any]) -> Bool) async throws
        -> [String: Any]
    {
        for _ in 0..<12 {
            let data: Data
            switch try await socket.receive() {
            case .data(let bytes): data = bytes
            case .string(let text): data = Data(text.utf8)
            @unknown default: continue
            }
            guard let packet = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if packet["type"] as? String == "error"
                || ["ms.channel.unauthorized", "ms.channel.timeOut", "ms.error"].contains(
                    packet["event"] as? String ?? "")
            {
                throw DeviceIssue("Телевизор отклонил управление. Проверьте разрешение на экране ТВ.")
            }
            if match(packet) { return packet }
        }
        throw DeviceIssue("Нет ожидаемого ответа WebSocket.")
    }
}
