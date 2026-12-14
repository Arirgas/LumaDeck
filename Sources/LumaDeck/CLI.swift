import AppKit
import DeckCore
import LightKit
import MonitorKit

enum CLI {
    private static let usage = """
        LumaDeck — управление дисплеями из Терминала

          LumaDeck list [--json]           Подключённые дисплеи и их ID
          LumaDeck modes [ID]              Доступные режимы, * означает текущий
          LumaDeck brightness [ID]         Аппаратная яркость панели Apple
          LumaDeck brightness ID 0…100     Задать яркость панели (минимум 1 %)
          LumaDeck ddc [ID]                Яркость внешнего монитора по DDC/CI
          LumaDeck ddc ID 0…100            Задать яркость внешнего монитора
          LumaDeck help                    Эта справка

        Без ID команда читает главный дисплей. Для записи нужны ID и целый процент.
        """

    @MainActor static func run(_ args: [String]) -> Int32 {
        guard let command = args.first else { print(usage); return 0 }
        let params = Array(args.dropFirst())
        do {
            switch command {
            case "help" where params.isEmpty:
                print(usage)
            case "list" where params.isEmpty || params == ["--json"]:
                try list(Screen.all(), json: !params.isEmpty)
            case "modes" where params.count <= 1:
                let screen = try target(params.first)
                guard !screen.modes.isEmpty else { throw DisplayError("Нет доступных режимов.") }
                for mode in screen.modes {
                    let marker = screen.current == mode ? "*" : " "
                    print("\(marker) \(mode.size.detail) · \(mode.frequency) · \(mode.size.pixels) пикс.")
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
            FileHandle.standardError.write(Data(("Неверные аргументы.\n\n" + usage + "\n").utf8))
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
            throw DisplayError("Дисплей \(id) не найден. Проверьте ID командой list.")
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
    }

    private static func list(_ screens: [Screen], json: Bool) throws {
        if json {
            let records = screens.map { screen in
                DisplayRecord(
                    id: screen.id, name: screen.name, main: screen.main, builtin: screen.builtin,
                    active: screen.active, mirroredBy: screen.mirroredBy == 0 ? nil : screen.mirroredBy,
                    size: screen.current?.size, refreshHz: screen.current.flatMap { $0.hz > 0 ? $0.hz : nil },
                    maxHz: screen.maxHz, rotation: screen.rotation, color: screen.colorName)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(records), as: UTF8.self))
        } else {
            for screen in screens {
                let mode = screen.current.map { "\($0.size.detail) · \($0.frequency)" } ?? "—"
                let role = screen.inUse ? screen.symbol : "Неактивен"
                print("\(screen.id)\t\(screen.name) · \(role) · \(mode)")
            }
        }
    }

    @MainActor private static func panel(_ screen: Screen, _ level: Double?) throws -> Double {
        let controller = LightController()
        let id = screen.id
        guard controller.hasHardware(id) else {
            throw DisplayError("Аппаратная яркость панели недоступна. Для внешнего монитора попробуйте ddc.")
        }
        if let level {
            guard CGDisplayIsOnline(id) != 0, Screen.key(for: id) == screen.key else {
                throw DisplayError("Дисплей отключён.")
            }
            controller.setBrightness(max(0.01, level), for: id)
            if let message = controller.notice(id) { throw DisplayError(message) }
            controller.refresh()
            guard controller.hasHardware(id) else { throw DisplayError("Не удалось прочитать яркость панели.") }
        }
        return controller.brightness(id)
    }

    @MainActor private static func ddc(_ screen: Screen, _ level: Double?) throws -> Double {
        let id = screen.id
        var result: Result<Double, Error>?
        // The CLI runs before NSApplication.run(). Pump the main run loop only
        // until the serialized I²C job finishes, without blocking its executor.
        Task { @MainActor in
            do {
                guard CGDisplayIsOnline(id) != 0, Screen.key(for: id) == screen.key else {
                    throw DisplayError("Дисплей отключён.")
                }
                if let level { try await MonitorControl.setBrightness(level, for: id) }
                result = .success(try await MonitorControl.brightness(for: id))
            } catch {
                result = .failure(error)
            }
        }
        while result == nil { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return try result!.get()
    }
}
