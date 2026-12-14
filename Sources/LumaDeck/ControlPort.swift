import LumaLanguage
import Foundation
import DeckCore
import LightKit
import MonitorKit
import Darwin

// One request per connection. Never listen on a network interface. Require
// matching effective UID in both directions, including after a stale socket.
private enum LocalChannel {
    static let path = FileManager.default.temporaryDirectory.appendingPathComponent("org.lumadeck.v2.sock").path
    static func connectOrBind(_ fd: Int32, server: Bool) -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.stride)
        let bytes = path.utf8CString.map { UInt8(bitPattern: $0) }
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(address.sun_len)
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                (server ? Darwin.bind(fd, $0, length) : Darwin.connect(fd, $0, length)) == 0
            }
        }
    }
    static func prepare(_ fd: Int32) -> Bool {
        guard fd >= 0 else { return false }
        var uid = uid_t.max, gid = gid_t.max
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { return false }
        var flag: Int32 = 1
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        return fcntl(fd, F_SETFL, 0) != -1 && fcntl(fd, F_SETFD, FD_CLOEXEC) != -1
            && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, 4) == 0
            && setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0
            && setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0
    }
    static func write(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { buf in
            var i = 0
            while i < buf.count {
                let sent = Darwin.send(fd, buf.baseAddress!.advanced(by: i), buf.count - i, 0)
                guard sent > 0 else {
                    throw DisplayError(L10n.text("Связь с LumaDeck прервана.", "Lost the connection to LumaDeck."))
                }
                i += sent
            }
        }
        shutdown(fd, SHUT_WR)
    }
    static func read(_ fd: Int32, max: Int) throws -> Data {
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        while ProcessInfo.processInfo.systemUptime <= deadline {
            let count = Darwin.recv(fd, &bytes, 4096, 0)
            if count == 0 && !data.isEmpty { return data }
            guard count > 0, data.count + count <= max else { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        throw DisplayError(L10n.text("Нет ответа от LumaDeck.", "LumaDeck didn’t respond."))
    }
}
private struct Reply: Codable { let success: Bool; let value: String }
final class ControlPort {
    private let source: DispatchSourceRead
    @MainActor init?(_ deck: Deck) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var statBuffer = stat()
        let path = LocalChannel.path
        if lstat(path, &statBuffer) == 0 {
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            defer { if probe >= 0 { close(probe) } }
            guard statBuffer.st_uid == geteuid(), (statBuffer.st_mode & S_IFMT) == S_IFSOCK, probe >= 0,
                !LocalChannel.connectOrBind(probe, server: false), errno == ECONNREFUSED, unlink(path) == 0
            else { close(fd); return nil }
        }
        guard LocalChannel.connectOrBind(fd, server: true), chmod(path, 0o600) == 0,
            fcntl(fd, F_SETFL, O_NONBLOCK) != -1,
            fcntl(fd, F_SETFD, FD_CLOEXEC) != -1, listen(fd, 8) == 0
        else { close(fd); return nil }
        let queue = DispatchQueue(label: "org.lumadeck.local.commands", qos: .utility)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak deck] in
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            guard LocalChannel.prepare(client),
                let data = try? LocalChannel.read(client, max: 8192),
                let args = try? JSONDecoder().decode([String].self, from: data), !args.isEmpty
            else { return }
            let reply: Reply = DispatchQueue.main.sync { [weak deck] in
                do {
                    guard let deck else {
                        throw DisplayError(L10n.text("Приложение завершает работу.", "LumaDeck is quitting."))
                    }
                    return Reply(success: true, value: try deck.runCommand(args))
                } catch { return Reply(success: false, value: error.localizedDescription) }
            }
            if let result = try? JSONEncoder().encode(reply) { try? LocalChannel.write(result, to: client) }
        }
        source.setCancelHandler {
            close(fd); unlink(path)
        }
        source.resume()
    }
    deinit { source.cancel() }
    static func request(_ args: [String]) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { if fd >= 0 { close(fd) } }
        guard fd >= 0, LocalChannel.connectOrBind(fd, server: false), LocalChannel.prepare(fd) else {
            throw DisplayError(
                L10n.text(
                    "Откройте LumaDeck, чтобы управлять текущим сеансом.",
                    "Open LumaDeck to control the current session."))
        }
        try LocalChannel.write(JSONEncoder().encode(args), to: fd)
        let result = try JSONDecoder().decode(Reply.self, from: LocalChannel.read(fd, max: 1024 * 1024))
        guard result.success else { throw DisplayError(result.value) }
        return result.value
    }
}

extension Deck {
    func runCommand(_ args: [String]) throws -> String {
        let invalid = DisplayError(
            L10n.text("Неверные параметры. Вызовите LumaDeck help.", "Invalid arguments. Run LumaDeck help."))
        guard let command = args.first else { throw invalid }
        func json<T: Encodable>(_ value: T) throws -> String {
            String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        }
        if args == ["profiles"] {
            return try json(preferences.profiles.map { ["name": $0.name, "id": $0.id.uuidString] })
        }
        if args == ["status"] {
            return try json([
                "writes": preferences.allowRemote == true, "locked": locked, "streaming": studio.isStreaming,
                "mixer": mixer.isActive, "mixStarting": mixer.starting,
                "offline": offline, "forcedOffline": forcedOffline,
            ])
        }
        if args == ["virtuals"] { return try json(studio.savedDisplays) }
        if command == "signal", args.count == 2, let s = available.first(where: { $0.id == UInt32(args[1]) }),
            s.isCurrent
        {
            return try MonitorControl.signalReport(s.id)
        }
        if command == "state", args.count == 2, let s = available.first(where: { $0.id == UInt32(args[1]) }) {
            return try json(light.settings(s.id))
        }
        guard preferences.allowRemote == true else {
            throw DisplayError(
                L10n.text(
                    "Изменения через CLI и MCP выключены. Разрешение находится во вкладке «Автоматизация».",
                    "To make changes from the CLI or MCP, allow control from other apps in Automation."))
        }
        guard !locked else {
            throw DisplayError(
                L10n.text(
                    "Завершите предыдущую операцию в LumaDeck.", "Finish the current operation in LumaDeck first."))
        }
        if command == "profile" || command == "virtual" {
            guard args.count == 2, let uuid = UUID(uuidString: args[1]) else { throw invalid }
            message = nil
            if command == "profile", let item = preferences.profiles.first(where: { $0.id == uuid }) {
                apply(item)
            } else if command == "virtual", let item = studio.savedDisplays.first(where: { $0.id == uuid }) {
                create(item)
            } else {
                throw DisplayError(L10n.text("Запись с таким ID не найдена.", "No item matches that ID."))
            }
        } else {
            guard args.count >= 2, let id = UInt32(args[1]), let s = available.first(where: { $0.id == id }),
                s.isCurrent
            else {
                throw DisplayError(L10n.text("Укажите ID активного дисплея.", "Enter the ID of an active display."))
            }
            let value = args.count == 3 ? Double(args[2]) : nil
            message = nil
            switch command {
            case "reset" where args.count == 2: light.reset(id)
            case "night", "tone", "ambient", "hdr":
                guard args.count == 3, ["on", "off"].contains(args[2]) else { throw invalid }
                let enabled = args[2] == "on"
                if command == "hdr" {
                    guard s.hdr >= 0 else { throw DisplayError(L10n.text("HDR недоступен.", "HDR is unavailable.")) }
                    changeHDR(s, to: enabled)
                } else {
                    let ok =
                        command == "night"
                        ? light.setNightShift(enabled)
                        : command == "tone" ? light.setTrueTone(enabled) : light.setAutoBrightness(enabled, for: id)
                    guard ok else {
                        throw DisplayError(L10n.text("Эта настройка недоступна.", "This setting is unavailable."))
                    }
                }
            case "preset":
                guard args.count == 3, let index = Int(args[2]), s.presets[index] != nil else { throw invalid }
                changePreset(s, index: index)
            case "nits":
                guard let value, let bounds = light.nitsRange(id), bounds.contains(value) else {
                    throw DisplayError(
                        L10n.text("Значение яркости в нитах недоступно.", "Brightness in nits is unavailable."))
                }
                adjustNits(value, s)
            case "mode":
                guard args.count == 3, let mode = s.modes.first(where: { $0.id == args[2] }) else {
                    throw DisplayError(
                        L10n.text(
                            "Скопируйте идентификатор режима из modes ID --json.",
                            "Copy the mode ID from modes ID --json."))
                }
                useMode(mode, screen: s)
            default:
                let parameters: [String: (WritableKeyPath<LightSettings, Double>, ClosedRange<Double>, Double)] = [
                    "light": (\.brightness, 1...100, 100), "dim": (\.dimming, 0...90, 100),
                    "temperature": (\.temperature, 2500...9000, 1),
                    "contrast": (\.contrast, 60...150, 100), "gamma": (\.gamma, 60...180, 100),
                    "tint": (\.tint, -100...100, 100),
                    "red": (\.red, 50...125, 100), "green": (\.green, 50...125, 100), "blue": (\.blue, 50...125, 100),
                    "redGamma": (\.redGamma, 60...180, 100), "greenGamma": (\.greenGamma, 60...180, 100),
                    "blueGamma": (\.blueGamma, 60...180, 100),
                    "boost": (\.boost, 100...200, 100),
                ]
                guard let (path, range, divisor) = parameters[command], let value, range.contains(value) else {
                    throw invalid
                }
                if command == "boost", !light.supportsBoost(id) {
                    throw DisplayError(L10n.text("XDR недоступен.", "XDR is unavailable."))
                }
                adjust(value / divisor, path, s)
                if let error = light.notice(id) { throw DisplayError(error) }
            }
        }
        if let message { throw DisplayError(message) }
        logEvent(L10n.text("Внешняя команда · ", "External command · ") + command)
        return locked
            ? L10n.text("Подтвердите изменение в LumaDeck.", "Confirm the change in LumaDeck.")
            : L10n.text("Выполнено", "Done")
    }
}
