import LumaLanguage
import Foundation

enum YamahaID: String, CaseIterable {
    case main, zone2, zone3, zone4
    var title: String {
        self == .main ? L10n.text("Основная", "Main") : L10n.text("Зона ", "Zone ") + rawValue.suffix(1)
    }
}

enum YamahaAction: Equatable {
    case read, input(String), scene(Int), program(String), key(RemoteButton)

    var title: String {
        switch self {
        case .read: return L10n.text("Проверить", "Check")
        case .scene(let number): return L10n.text("Сцена \(number)", "Scene \(number)")
        case .program(let name): return L10n.text("Программа «\(name)»", "Sound program “\(name)”")
        case .input(let name): return L10n.text("Вход «\(name)»", "Input “\(name)”")
        case .key(.standby): return L10n.text("Перейти в ожидание", "Enter Standby")
        case .key(.wake): return L10n.text("Включить зону", "Turn Zone On")
        case .key(let command): return command.title
        }
    }

    var confirm: Bool {
        switch self {
        case .input, .scene, .program: return true
        case .key(let key): return key.confirm
        case .read: return false
        }
    }
}

struct YamahaZone {
    let id: YamahaID
    let buttons: [RemoteButton]
    let inputs: [String]
    let scenes: [Int]
    let programs: [String]

    func request(_ action: YamahaAction, target: RemoteAddress, muted: Bool?) throws -> URLRequest {
        guard target.kind == .musicCast else {
            throw DeviceIssue(
                L10n.text("Нужен адрес Yamaha MusicCast.", "Enter the address of a Yamaha MusicCast receiver."))
        }
        let path = YamahaReceiver.base + id.rawValue + "/"
        switch action {
        case .read: return try target.http(.check, zone: id)
        case .key(let button) where buttons.contains(button):
            if button == .mute && muted == nil {
                throw DeviceIssue(
                    L10n.text("Нет данных о состоянии звука.", "The device didn’t report its mute status."))
            }
            return try target.http(button, muted: muted.map { !$0 }, zone: id)
        case .input(let value) where inputs.contains(value):
            return try target.request(path + "setInput", query: [.init(name: "input", value: value)])
        case .scene(let number) where scenes.contains(number):
            return try target.request(path + "recallScene", query: [.init(name: "num", value: String(number))])
        case .program(let name) where programs.contains(name):
            return try target.request(path + "setSoundProgram", query: [.init(name: "program", value: name)])
        default:
            throw DeviceIssue(
                L10n.text(
                    "Эта команда недоступна в выбранной зоне. Обновите список.",
                    "This command isn’t available in the selected zone. Refresh the list."))
        }
    }
}

struct YamahaState {
    let zones: [YamahaZone]
    let current: YamahaZone
    let status: String
    var notice: String?
}

enum YamahaReceiver {
    static let base = "/YamahaExtendedControl/v1/"

    static func identifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64
            && value.utf8.allSatisfy {
                (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
            }
    }

    private static func names(_ value: Any?) -> [String] {
        var seen = Set<String>()
        return ((value as? [String]) ?? []).prefix(256).filter { identifier($0) && seen.insert($0).inserted }
    }

    static func response(_ data: Data) throws -> [String: Any] {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let raw = body["response_code"] as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID(),
            let code = body["response_code"] as? Int
        else { throw DeviceIssue(L10n.text("Некорректный ответ MusicCast.", "Invalid response from MusicCast.")) }
        guard code == 0 else {
            throw DeviceIssue(
                L10n.text("MusicCast отклонил запрос (код \(code)).", "MusicCast rejected the request (code \(code))."))
        }
        return body
    }

    static func features(_ data: Data) throws -> [YamahaZone] {
        let body = try response(data)
        let items = body["zone"] as? [[String: Any]] ?? []
        let zones = YamahaID.allCases.compactMap { id -> YamahaZone? in
            let candidates = items.filter { $0["id"] as? String == id.rawValue }
            guard candidates.count == 1, let item = candidates.first else { return nil }
            let flags = Set(names(item["func_list"]))
            var keys: [RemoteButton] = []
            if flags.contains("volume") { keys += [.louder, .quieter] }
            if flags.contains("mute") { keys.append(.mute) }
            if id == .main, body["netusb"] is [String: Any] { keys += [.play, .pause] }
            if flags.contains("power") { keys += [.wake, .standby] }
            var scenes = [Int]()
            if flags.contains("scene"), let count = item["scene_num"] as? Int, (1...64).contains(count),
                let raw = item["scene_num"] as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID()
            {
                scenes = Array(1...count)
            }
            return YamahaZone(
                id: id, buttons: keys, inputs: names(item["input_list"]), scenes: scenes,
                programs: flags.contains("sound_program") ? names(item["sound_program_list"]) : [])
        }
        guard !zones.isEmpty else {
            throw DeviceIssue(
                L10n.text(
                    "Ресивер не сообщил доступные зоны MusicCast.",
                    "The receiver didn’t report any available MusicCast zones."))
        }
        return zones
    }

    static func status(_ body: [String: Any]) -> String {
        var fields = [String]()
        if let power = body["power"] as? String {
            if power == "on" { fields.append(L10n.text("Включено", "On")) }
            if power == "standby" { fields.append(L10n.text("Ожидание", "Standby")) }
        }
        if let input = body["input"] as? String, identifier(input) {
            fields.append(L10n.text("Вход ", "Input ") + input)
        }
        if let program = body["sound_program"] as? String, identifier(program) { fields.append(program) }
        if let volume = body["volume"] as? Int { fields.append(L10n.text("Громкость \(volume)", "Volume \(volume)")) }
        if body["mute"] as? Bool == true { fields.append(L10n.text("Без звука", "Muted")) }
        return fields.isEmpty ? L10n.text("На связи", "Connected") : fields.joined(separator: " · ")
    }

    // Only the selected, manually entered endpoint is queried. Re-read the
    // selected zone's capabilities before any action, never default to main.
    static func exchange(
        target: RemoteAddress, zone: YamahaID, action: YamahaAction,
        fetch: (URLRequest) async throws -> Data
    ) async throws -> YamahaState {
        guard target.kind == .musicCast else {
            throw DeviceIssue(
                L10n.text("Нужен адрес Yamaha MusicCast.", "Enter the address of a Yamaha MusicCast receiver."))
        }
        try Task.checkCancellation()
        let zones = try features(try await fetch(target.request(base + "system/getFeatures")))
        guard let selected = zones.first(where: { $0.id == zone }) else {
            throw DeviceIssue(L10n.text("Выбранная зона недоступна.", "The selected zone is unavailable."))
        }
        let check = try selected.request(.read, target: target, muted: nil)
        try Task.checkCancellation()
        let before = try response(try await fetch(check))
        if action == .read { return YamahaState(zones: zones, current: selected, status: status(before)) }
        let write = try selected.request(action, target: target, muted: before["mute"] as? Bool)
        try Task.checkCancellation()
        _ = try response(try await fetch(write))
        try Task.checkCancellation()
        do {
            let after = try response(try await fetch(check))
            return YamahaState(
                zones: zones, current: selected, status: status(after),
                notice: L10n.text("Ресивер принял запрос.", "The receiver accepted the request."))
        } catch {
            try Task.checkCancellation()
            return YamahaState(
                zones: zones, current: selected,
                status: L10n.text("Состояние не подтверждено.", "Couldn’t confirm the receiver’s status."),
                notice: L10n.text(
                    "Ресивер принял запрос, повторное чтение недоступно.",
                    "The receiver accepted the request, but LumaDeck couldn’t read the updated status."))
        }
    }
}

extension NetworkRemote {
    func yamaha(target: RemoteAddress, zone: YamahaID, action: YamahaAction) async throws -> YamahaState {
        try await access.withExternalAccess { [self] in
            try await transmitYamaha(target: target, zone: zone, action: action)
        }
    }

    private func transmitYamaha(target: RemoteAddress, zone: YamahaID, action: YamahaAction) async throws -> YamahaState
    {
        try Task.checkCancellation()
        let session = URLSession(configuration: Self.configuration(), delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            do {
                return try await YamahaReceiver.exchange(target: target, zone: zone, action: action) {
                    try await Self.fetch($0, session)
                }
            } catch let issue as DeviceIssue { throw issue } catch {
                throw DeviceIssue(
                    L10n.text(
                        "Нет ответа Yamaha. Проверьте адрес и доступ к локальной сети.",
                        "No response from Yamaha. Check the address and local network access."))
            }
        } onCancel: {
            // Invalidate only on exit. A concurrently invalidated session
            // can reject creation of the next task with an ObjC exception.
            session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        }
    }
}
