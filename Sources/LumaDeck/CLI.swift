import LumaLanguage
import AppKit
import DeckCore
import LightKit
import MonitorKit
import DeviceKit

enum CLI {
    private static let usage = L10n.text(
        """
        LumaDeck — управление дисплеями из Терминала

          LumaDeck --offline               Запуск автономно до выхода из приложения
          LumaDeck list [--json]           Подключённые дисплеи и их ID
          LumaDeck modes [ID] [--json]     Доступные режимы, * означает текущий
          LumaDeck brightness [ID]         Аппаратная яркость панели Apple
          LumaDeck brightness ID 0…100     Задать яркость панели (минимум 1 %)
          LumaDeck ddc [ID]                Яркость внешнего монитора по DDC/CI
          LumaDeck ddc ID 0…100            Задать яркость внешнего монитора
          LumaDeck cec [ID]                Прочитать состояние HDMI-CEC без команд ТВ
          LumaDeck signal [ID]             Формат сигнала и варианты драйвера, JSON
          LumaDeck edid-check A B          Сравнить два файла EDID без записи, JSON
          LumaDeck link [ID]               Состояние DPCD, DSC и CEC
          LumaDeck cec ID КОМАНДА          Команда ТВ по HDMI-CEC
          LumaDeck vcp ID ИМЯ [ЗНАЧЕНИЕ]    Чтение или запись значения DDC
          LumaDeck nits [ID]               Оценка яркости совместимой панели Apple
          LumaDeck mcp                     Сервер MCP через стандартный ввод и вывод
          LumaDeck ctl status              Состояние запущенного приложения
          LumaDeck ctl state ID            Эффекты на экране
          LumaDeck ctl profiles|virtuals    Список профилей или виртуальных экранов
          LumaDeck ctl profile|virtual UUID Применить профиль или создать экран
          LumaDeck ctl light ID 1…100       Яркость
          LumaDeck ctl dim ID 0…90          Затемнение
          LumaDeck ctl nits ID ЧИСЛО        Яркость в нитах
          LumaDeck ctl temperature ID K     Температура 2500…9000 K
          LumaDeck ctl mode ID РЕЖИМ        ID режима из modes ID --json
          LumaDeck ctl preset ID НОМЕР      Системный пресет Apple
          LumaDeck ctl hdr ID on|off        Аналогично для night, tone, ambient
          LumaDeck ctl reset ID             Сброс эффектов на экране
          LumaDeck help                    Эта справка

        Без ID команда читает главный дисплей. Разрешение для изменений через ctl находится в разделе «Автоматизация».
        """,
        """
        LumaDeck — Display controls for macOS

          LumaDeck --offline               Run in offline mode until you quit
          LumaDeck list [--json]           List connected displays and their IDs
          LumaDeck modes [ID] [--json]     List modes (* marks the current one)
          LumaDeck brightness [ID]         Read Apple display brightness
          LumaDeck brightness ID 0…100     Set brightness (minimum 1%)
          LumaDeck ddc [ID]                Read an external monitor’s DDC/CI brightness
          LumaDeck ddc ID 0…100            Set brightness over DDC/CI
          LumaDeck cec [ID]                Check HDMI-CEC without sending a TV command
          LumaDeck signal [ID]             Show signal details and available formats as JSON
          LumaDeck edid-check A B          Compare two EDID files in memory and return JSON
          LumaDeck link [ID]               Show DPCD, DSC, and CEC status
          LumaDeck cec ID COMMAND          Send a TV command over HDMI-CEC
          LumaDeck vcp ID NAME [VALUE]     Read or write a DDC control
          LumaDeck nits [ID]               Estimate brightness in nits on an Apple display
          LumaDeck mcp                     Run the MCP server over standard I/O
          LumaDeck ctl status              Show the running app’s status
          LumaDeck ctl state ID            Show active adjustments on a display
          LumaDeck ctl profiles|virtuals   List profiles or virtual displays
          LumaDeck ctl profile|virtual UUID Apply a profile or create a virtual display
          LumaDeck ctl light ID 1…100      Set brightness
          LumaDeck ctl dim ID 0…90         Set software dimming
          LumaDeck ctl nits ID NUMBER      Set brightness in nits
          LumaDeck ctl temperature ID K    Set color temperature in kelvin (2500–9000)
          LumaDeck ctl mode ID MODE        Use a mode ID from modes ID --json
          LumaDeck ctl preset ID NUMBER    Select an Apple display preset
          LumaDeck ctl hdr ID on|off       Also works with night, tone, and ambient
          LumaDeck ctl reset ID            Reset adjustments for this display
          LumaDeck help                    Show this help

        If you omit the display ID, LumaDeck reads the main display. To allow changes via ctl, open Automation.
        """)

    @MainActor static func run(_ args: [String]) -> Int32 {
        guard let command = args.first else { print(usage); return 0 }
        let params = Array(args.dropFirst())
        do {
            switch command {
            case "help" where params.isEmpty:
                print(usage)
            case "list" where params.isEmpty || params == ["--json"]:
                print(try list(Screen.all(), json: !params.isEmpty))
            case "ctl" where !params.isEmpty:
                print(try ControlPort.request(params))
            case "mcp" where params.isEmpty:
                while let line = readLine() {
                    let result = ToolProtocol.response(to: Data(line.utf8)) { arguments in
                        switch arguments[0] {
                        case "displays": return try list(Screen.all(), json: true)
                        case "signal": return try MonitorControl.signalReport(target(arguments[1]).id)
                        case "modes": return try modesJSON(target(arguments[1]))
                        default: return try ControlPort.request(arguments)
                        }
                    }
                    if let result { FileHandle.standardOutput.write(result + Data([10])) }
                }
            case "native-link" where params.count == 1:
                print(try MonitorControl.nativeLink(target(params.first).id))
            case "edid-check" where params.count == 2:
                func input(_ file: String) throws -> Data {
                    let url = URL(fileURLWithPath: file)
                    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw DisplayError(L10n.text("Выберите обычный файл EDID.", "Choose a regular EDID file."))
                    }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    return try handle.read(upToCount: 128 * 256 + 1) ?? Data()
                }
                print(try MonitorControl.previewEDID(original: input(params[0]), candidate: input(params[1])))
            case "signal" where params.count <= 1:
                print(try MonitorControl.signalReport(target(params.first).id))
            case "link" where params.count <= 1:
                let screen = try target(params.first)
                let report = try waitFor { try await CEC.link(screen.id) }
                print(String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
            case "cec":
                guard params.count <= 3 else { throw UsageError() }
                let screen = try target(params.first)
                var key: RemoteButton?
                if params.count >= 2 {
                    guard let button = RemoteButton(rawValue: params[1]) else { throw UsageError() }
                    let confirm = button.confirm || button == .source
                    guard confirm ? params.count == 3 && params[2] == "--confirm" : params.count == 2 else {
                        throw DisplayError(
                            L10n.text(
                                "Проверьте команду и добавьте --confirm только при смене питания или входа.",
                                "Check the command. Use --confirm only to change power or input."))
                    }
                    key = button
                }
                print(try waitFor { try await CEC.send(key, to: screen.id) })
            case "vcp":
                guard (2...4).contains(params.count) else { throw UsageError() }
                let screen = try target(params[0])
                let name = params[1]
                if params.count == 2 {
                    print(try waitFor { try await MonitorControl.readVCP(name, for: screen.id) })
                } else {
                    guard let value = UInt16(params[2]), params.count == 4, params[3] == "--confirm" else {
                        throw DisplayError(
                            L10n.text(
                                "Для записи VCP введите целое число и добавьте --confirm.",
                                "To write a VCP value, supply an integer and add --confirm."))
                    }
                    print(try waitFor { try await MonitorControl.setVCP(name, value: value, for: screen.id) })
                }
            case "nits" where params.count <= 1:
                let screen = try target(params.first)
                guard let level = LightController().nits(screen.id) else {
                    throw DisplayError(
                        L10n.text(
                            "Оценка яркости недоступна на этом дисплее.",
                            "This display doesn’t report brightness in nits."))
                }
                print(Int(level.rounded()))
            case "modes" where params.count <= 1 || (params.count == 2 && params.last == "--json"):
                let screen = try target(params.first == "--json" ? nil : params.first)
                if params.last == "--json" { print(try modesJSON(screen)); break }
                guard !screen.modes.isEmpty else {
                    throw DisplayError(L10n.text("Нет доступных режимов.", "No display modes available."))
                }
                for mode in screen.modes {
                    let marker = screen.current == mode ? "*" : " "
                    print(
                        L10n.text(
                            "\(marker) \(mode.size.detail) · \(mode.frequency) · \(mode.size.pixels) пикс.",
                            "\(marker) \(mode.size.detail) · \(mode.frequency) · \(mode.size.pixels) px"))
                }
            case "brightness", "ddc":
                guard params.count <= 2 else { throw UsageError() }
                var requested: Double?
                if params.count == 2 {
                    guard let percent = UInt(params[1]), percent <= 100 else { throw UsageError() }
                    requested = Double(percent) / 100
                }
                let screen = try target(params.first)
                let level = try command == "ddc" ? ddc(screen, requested) : panel(screen, requested)
                print(Int((level * 100).rounded()))
            default:
                throw UsageError()
            }
            return 0
        } catch is UsageError {
            FileHandle.standardError.write(
                Data((L10n.text("Неверные аргументы.\n\n", "Invalid arguments.\n\n") + usage + "\n").utf8))
            return 2
        } catch {
            FileHandle.standardError.write(Data(("LumaDeck: \(error.localizedDescription)\n").utf8))
            return 1
        }
    }

    private struct UsageError: Error {}

    @MainActor private static func target(_ argument: String?) throws -> Screen {
        let id: CGDirectDisplayID
        if let argument {
            guard let parsed = CGDirectDisplayID(argument), parsed != kCGNullDirectDisplay else { throw UsageError() }
            id = parsed
        } else {
            id = CGMainDisplayID()
        }
        guard let screen = Screen.all().first(where: { $0.id == id }) else {
            throw DisplayError(
                L10n.text(
                    "Дисплей \(id) не найден. Проверьте ID командой list.",
                    "Display \(id) wasn’t found. Run list to check display IDs."))
        }
        return screen
    }

    private struct DisplayRecord: Encodable {
        let id: UInt32
        let name: String
        let main: Bool
        let builtin: Bool
        let active: Bool
        let mirroredBy: UInt32?
        let size: PixelSize?
        let refreshHz: Double?
        let maxHz: Int
        let rotation: Int
        let color: String
        let hdr: Bool?
        let edr: Double
        let activePreset: String?
        let presets: [Int: String]
        let customICC: String?
    }
    private struct ModeEntry: Encodable {
        let id: String
        let active: Bool
        let size: PixelSize
        let refreshHz: Double
    }
    private static func modesJSON(_ screen: Screen) throws -> String {
        let entries = screen.modes.map {
            ModeEntry(id: $0.id, active: screen.current == $0, size: $0.size, refreshHz: $0.hz)
        }
        return String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
    }

    private static func list(_ screens: [Screen], json: Bool) throws -> String {
        if json {
            let records = screens.map { screen in
                DisplayRecord(
                    id: screen.id, name: screen.name, main: screen.main, builtin: screen.builtin,
                    active: screen.active, mirroredBy: screen.mirroredBy == 0 ? nil : screen.mirroredBy,
                    size: screen.current?.size, refreshHz: screen.current.flatMap { $0.hz > 0 ? $0.hz : nil },
                    maxHz: screen.maxHz, rotation: screen.rotation, color: screen.colorName,
                    hdr: screen.hdr >= 0 ? screen.hdr == 1 : nil, edr: screen.edr, activePreset: screen.activePreset,
                    presets: screen.presets,
                    customICC: screen.customICC.map { URL(fileURLWithPath: $0).lastPathComponent })
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return String(decoding: try encoder.encode(records), as: UTF8.self)
        } else {
            return screens.map { screen in
                let mode = screen.current.map { "\($0.size.detail) · \($0.frequency)" } ?? "—"
                let role = screen.inUse ? screen.symbol : L10n.text("Неактивен", "Inactive")
                return "\(screen.id)\t\(screen.name) · \(role) · \(mode)"
            }.joined(separator: "\n")
        }
    }

    @MainActor private static func panel(_ screen: Screen, _ level: Double?) throws -> Double {
        let controller = LightController()
        let id = screen.id
        guard controller.hasHardware(id) else {
            throw DisplayError(
                L10n.text(
                    "Аппаратная яркость панели недоступна. Для внешнего монитора попробуйте ddc.",
                    "Hardware brightness control is unavailable. For an external monitor, try ddc."))
        }
        if let level {
            guard CGDisplayIsOnline(id) != 0, Screen.key(for: id) == screen.key else {
                throw DisplayError(L10n.text("Дисплей отключён.", "Display disconnected."))
            }
            controller.setBrightness(max(0.01, level), for: id)
            if let message = controller.notice(id) { throw DisplayError(message) }
            controller.refresh()
            guard controller.hasHardware(id) else {
                throw DisplayError(
                    L10n.text("Не удалось прочитать яркость панели.", "Couldn’t read the panel brightness."))
            }
        }
        return controller.brightness(id)
    }

    @MainActor private static func waitFor<T>(_ job: @escaping @MainActor () async throws -> T) throws -> T {
        var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await job()) } catch { result = .failure(error) }
        }
        while result == nil { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return try result!.get()
    }
    @MainActor private static func ddc(_ screen: Screen, _ level: Double?) throws -> Double {
        try waitFor {
            guard screen.isCurrent else { throw DisplayError(L10n.text("Дисплей отключён.", "Display disconnected.")) }
            if let level { try await MonitorControl.setBrightness(level, for: screen.id) }
            return try await MonitorControl.brightness(for: screen.id)
        }
    }
}
