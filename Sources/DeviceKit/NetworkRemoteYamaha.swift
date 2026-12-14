import Foundation

enum YamahaID: String, CaseIterable {
    case main, zone2, zone3, zone4
    var title: String { self == .main ? "Основная" : "Зона " + rawValue.suffix(1) }
}

enum YamahaAction: Equatable {
    case read, input(String), scene(Int), program(String), key(RemoteButton)

    var title: String {
        switch self {
        case .read: return "Проверить"
        case .scene(let number): return "Сцена \(number)"
        case .program(let name): return "Программа «\(name)»"
        case .input(let name): return "Вход «\(name)»"
        case .key(.standby): return "Перейти в ожидание"
        case .key(.wake): return "Включить зону"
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
        guard target.kind == .musicCast else { throw DeviceIssue("Нужен адрес Yamaha MusicCast.") }
        let path = YamahaReceiver.base + id.rawValue + "/"
        switch action {
        case .read: return try target.http(.check, zone: id)
        case .key(let button) where buttons.contains(button):
            if button == .mute && muted == nil { throw DeviceIssue("Нет данных о состоянии звука.") }
            return try target.http(button, muted: muted.map { !$0 }, zone: id)
        case .input(let value) where inputs.contains(value):
            return try target.request(path + "setInput", query: [.init(name: "input", value: value)])
        case .scene(let number) where scenes.contains(number):
            return try target.request(path + "recallScene", query: [.init(name: "num", value: String(number))])
        case .program(let name) where programs.contains(name):
            return try target.request(path + "setSoundProgram", query: [.init(name: "program", value: name)])
        default: throw DeviceIssue("Эта команда недоступна в выбранной зоне. Обновите список.")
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
        else { throw DeviceIssue("Некорректный ответ MusicCast.") }
        guard code == 0 else { throw DeviceIssue("MusicCast отклонил запрос (код \(code)).") }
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
        guard !zones.isEmpty else { throw DeviceIssue("Ресивер не сообщил доступные зоны MusicCast.") }
        return zones
    }

    static func status(_ body: [String: Any]) -> String {
        var fields = [String]()
        if let power = body["power"] as? String {
            if power == "on" { fields.append("Включено") }
            if power == "standby" { fields.append("Ожидание") }
        }
        if let input = body["input"] as? String, identifier(input) { fields.append("Вход " + input) }
        if let program = body["sound_program"] as? String, identifier(program) { fields.append(program) }
        if let volume = body["volume"] as? Int { fields.append("Громкость \(volume)") }
        if body["mute"] as? Bool == true { fields.append("Без звука") }
        return fields.isEmpty ? "На связи" : fields.joined(separator: " · ")
    }

    // Only the selected, manually entered endpoint is queried. Re-read the
    // selected zone's capabilities before any action, never default to main.
    static func exchange(
        target: RemoteAddress, zone: YamahaID, action: YamahaAction,
        fetch: (URLRequest) async throws -> Data
    ) async throws -> YamahaState {
        guard target.kind == .musicCast else { throw DeviceIssue("Нужен адрес Yamaha MusicCast.") }
        try Task.checkCancellation()
        let zones = try features(try await fetch(target.request(base + "system/getFeatures")))
        guard let selected = zones.first(where: { $0.id == zone }) else {
            throw DeviceIssue("Выбранная зона недоступна.")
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
            return YamahaState(zones: zones, current: selected, status: status(after), notice: "Ресивер принял запрос.")
        } catch {
            try Task.checkCancellation()
            return YamahaState(
                zones: zones, current: selected, status: "Состояние не подтверждено.",
                notice: "Ресивер принял запрос, повторное чтение недоступно.")
        }
    }
}

extension NetworkRemote {
    func yamaha(target: RemoteAddress, zone: YamahaID, action: YamahaAction) async throws -> YamahaState {
        try await access.withExternalAccess { [self] in
            try await transmitYamaha(target: target, zone: zone, action: action)
        }
    }

    private func transmitYamaha(target: RemoteAddress, zone: YamahaID, action: YamahaAction) async throws -> YamahaState {
        try Task.checkCancellation()
        let session = URLSession(configuration: Self.configuration(), delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            do {
                return try await YamahaReceiver.exchange(target: target, zone: zone, action: action) {
                    try await Self.fetch($0, session)
                }
            } catch let issue as DeviceIssue { throw issue } catch {
                throw DeviceIssue("Нет ответа Yamaha. Проверьте адрес и доступ к локальной сети.")
            }
        } onCancel: {
            // Invalidate only on exit. A concurrently invalidated session
            // can reject creation of the next task with an ObjC exception.
            session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        }
    }
}
