import LumaLanguage
import Foundation
import CoreGraphics
import SignalBridge

public struct DeviceIssue: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum RemoteButton: String, CaseIterable, Identifiable, Codable, Sendable {
    case check, louder, quieter, mute, wake, standby, source, hdmi1, hdmi2, hdmi3, hdmi4
    case menu, back, up, down, left, right, enter, play, pause
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .check: return L10n.text("Проверить", "Check")
        case .louder: return L10n.text("Громче", "Volume Up")
        case .quieter: return L10n.text("Тише", "Volume Down")
        case .mute: return L10n.text("Без звука", "Mute")
        case .standby: return L10n.text("Выключить ТВ", "Turn TV Off")
        case .wake: return L10n.text("Включить ТВ", "Turn TV On")
        case .source: return L10n.text("Входы", "Inputs")
        case .hdmi1, .hdmi2, .hdmi3, .hdmi4: return "HDMI " + String(rawValue.suffix(1))
        case .menu: return L10n.text("Меню", "Menu")
        case .up: return L10n.text("Вверх", "Up")
        case .down: return L10n.text("Вниз", "Down")
        case .left: return L10n.text("Влево", "Left")
        case .right: return L10n.text("Вправо", "Right")
        case .back: return L10n.text("Назад", "Back")
        case .enter: return "OK"
        case .play: return L10n.text("Пуск", "Play")
        case .pause: return L10n.text("Пауза", "Pause")
        }
    }
    public var confirm: Bool { [.standby, .wake, .hdmi1, .hdmi2, .hdmi3, .hdmi4].contains(self) }
    var key: UInt8? {
        switch self {
        case .up: return 1
        case .down: return 2
        case .left: return 3
        case .right: return 4
        case .menu: return 9
        case .back: return 0x0d
        case .enter: return 0
        case .source: return 0x34
        case .louder: return 0x41
        case .quieter: return 0x42
        case .mute: return 0x43
        case .play: return 0x44
        case .pause: return 0x46
        default: return nil
        }
    }
    // The bridge obtains the sender from the driver's allocated playback mask.
    func frames(receiver: Bool) -> [[UInt8]] {
        if let key {
            let audio = [RemoteButton.louder, .quieter, .mute].contains(self)
            let dest: UInt8 = receiver && audio ? 5 : 0
            return [[dest, 0x44, key], [dest, 0x45]]
        }
        switch self {
        case .standby: return [[0, 0x36]]
        case .wake: return [[0, 0x04]]
        case .hdmi1, .hdmi2, .hdmi3, .hdmi4:
            guard let port = UInt8(rawValue.suffix(1)) else { return [] }
            return [[15, 0x86, port << 4, 0]]
        default: return [[0]]
        }
    }
}

public enum CEC {
    private static let queue = DispatchQueue(label: "org.lumadeck.cec")
    static func validate(_ code: Int32) throws {
        if code == 0 { return }
        let errors: [Int32: String] = [
            -1: L10n.text(
                "Для HDMI-CEC нужен внешний дисплей и поддерживаемый порт Apple Silicon.",
                "HDMI-CEC requires an external display and a supported port on a Mac with Apple silicon."),
            -2: L10n.text(
                "Не удалось связать канал HDMI с выбранным экраном. Проверьте подключение.",
                "Couldn’t match the HDMI connection to the selected display. Check the cable and port."),
            -3: L10n.text("Канал не поддерживает передачу HDMI-CEC.", "This connection doesn’t support HDMI-CEC."),
            -4: L10n.text("Канал занят. Повторите команду позже.", "The CEC channel is busy. Try again later."),
            -5: L10n.text("macOS отклонила обмен HDMI-CEC.", "macOS declined the HDMI-CEC request."),
            -6: L10n.text("Ошибка на линии HDMI-CEC.", "There was an error on the HDMI-CEC bus."),
            -7: L10n.text(
                "Нет подтверждения от устройства. Проверьте, включён ли CEC в настройках ТВ.",
                "The device didn’t respond. Check that CEC is on in your TV settings."),
            -8: L10n.text(
                "Устройство не подтвердило передачу за отведённое время.",
                "The device didn’t acknowledge the command in time."),
            -9:
                L10n.text(
                    "Порт поддерживает передачу CEC, но канал на Mac не активен. Проверьте CEC на телевизоре и совместимость порта или адаптера с macOS.",
                    "The port supports CEC, but the channel is inactive on this Mac. Check that CEC is on for your TV and that the port or adapter is compatible with macOS."
                ),
            -10: L10n.text(
                "macOS не назначила Mac логический адрес проигрывателя. Проверьте CEC и переподключите HDMI.",
                "macOS didn’t assign a CEC playback address to this Mac. Check your CEC settings and reconnect the HDMI cable."
            ),
        ]
        throw DeviceIssue(errors[code] ?? L10n.text("Ошибка HDMI-CEC.", "HDMI-CEC error."))
    }

    public static func send(_ button: RemoteButton?, to id: UInt32, receiver: Bool = false) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result {
                        guard CGDisplayIsOnline(id) != 0 && CGDisplayIsBuiltin(id) == 0 else {
                            throw DeviceIssue(L10n.text("Выберите подключённый телевизор.", "Select a connected TV."))
                        }
                        guard let button else {
                            try validate(LDCECOperation(id, nil, 0))
                            return L10n.text(
                                "Канал CEC включён. Для проверки ответа ТВ нажмите «Проверить».",
                                "The CEC channel is active. Click Check to test the connection to your TV.")
                        }
                        let frames = button.frames(receiver: receiver)
                        for (index, frame) in frames.enumerated() {
                            if index > 0 { Thread.sleep(forTimeInterval: 0.065) }
                            try validate(frame.withUnsafeBufferPointer { LDCECOperation(id, $0.baseAddress, $0.count) })
                        }
                        return button == .check
                            ? L10n.text("Телевизор подтвердил связь по HDMI-CEC.", "The TV responded over HDMI-CEC.")
                            : L10n.text("Команда передана в канал HDMI-CEC.", "Command sent over HDMI-CEC.")
                    })
            }
        }
    }
}

public struct LinkStatus: Codable, Equatable, Sendable {
    public let revision: String?
    public let lanes: Int?
    public let gigabitsPerLane: Double?
    public let dscSupported: Bool?
    public let dscEnabled: Bool?
    public let cecSupported: Bool?
    public let cecEnabled: Bool?
    public let cecAddress: Int?
    init(bytes: [UInt8]) {
        func field(_ n: Int) -> UInt8? { bytes.indices.contains(n) && bytes[n] != 255 ? bytes[n] : nil }
        func flag(_ n: Int) -> Bool? { field(n).map { $0 & 1 != 0 } }
        revision = field(0).flatMap {
            [0x10, 0x11, 0x12, 0x13, 0x14, 0x20, 0x21].contains($0) ? "\($0>>4).\($0 & 15)" : nil
        }
        let rates: [UInt8: Double] = [0x06: 1.62, 0x0a: 2.7, 0x14: 5.4, 0x1e: 8.1, 0x01: 10, 0x04: 13.5, 0x02: 20]
        gigabitsPerLane = field(1).flatMap { rates[$0] }
        lanes = field(2).map { Int($0 & 31) }.flatMap { [1, 2, 4].contains($0) ? $0 : nil }
        dscSupported = flag(3)
        dscEnabled = flag(4)
        cecSupported = flag(5)
        cecEnabled = flag(6)
        if let low = field(7), let high = field(8) {
            let mask = Int(low) | (Int(high) << 8)
            cecAddress = [4, 8, 11].first { mask & (1 << $0) != 0 }
        } else {
            cecAddress = nil
        }
    }
}
extension CEC {
    public static func link(_ id: UInt32) async throws -> LinkStatus {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result {
                        var bytes = [UInt8](repeating: 0, count: 9)
                        try validate(LDLinkStatus(id, &bytes))
                        return LinkStatus(bytes: bytes)
                    })
            }
        }
    }
}
