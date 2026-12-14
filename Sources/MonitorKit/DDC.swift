import LumaLanguage
import Foundation

enum DDCError: LocalizedError, Equatable {
    case offline, internalPanel, noChannel, ambiguous, invalidEDID, noReply, unsupported, badFrame, invalidValue,
        unconfirmed, unknownFeature

    var errorDescription: String? {
        switch self {
        case .offline:
            return L10n.text(
                "Дисплей отключён. Повторите поиск после подключения.",
                "The display is disconnected. Reconnect it and try again.")
        case .internalPanel:
            return L10n.text("Для встроенного экрана DDC/CI не требуется.", "The built-in display doesn’t need DDC/CI.")
        case .noChannel:
            return
                L10n.text(
                    "Не удалось связать этот дисплей с каналом DDC/CI. Проверьте подключение и поддержку DDC/CI на мониторе.",
                    "Couldn’t find the DDC/CI channel for this display. Check the connection and make sure the monitor supports DDC/CI."
                )
        case .ambiguous:
            return
                L10n.text(
                    "Есть несколько одинаковых мониторов без уникальных идентификаторов. Подключите нужный монитор отдельно.",
                    "Several identical monitors share the same identifier. Connect only the monitor you want to control."
                )
        case .invalidEDID:
            return L10n.text(
                "Контрольная сумма базового блока EDID неверна. Управление отключено.",
                "The EDID base block has an invalid checksum. Monitor controls are disabled.")
        case .noReply:
            return L10n.text(
                "Монитор не ответил. Включите DDC/CI в его меню и проверьте кабель или переходник.",
                "The monitor didn’t respond. Turn on DDC/CI in its menu and check the cable or adapter.")
        case .unsupported:
            return L10n.text("Монитор не поддерживает эту команду.", "This monitor doesn’t support that command.")
        case .badFrame:
            return L10n.text("Не удалось проверить ответ монитора.", "Couldn’t verify the monitor’s response.")
        case .invalidValue: return L10n.text("Значение вне допустимого диапазона.", "The value is out of range.")
        case .unconfirmed:
            return L10n.text(
                "Монитор не подтвердил изменение. Обновите показания.",
                "The monitor didn’t confirm the change. Refresh the readings.")
        case .unknownFeature:
            return L10n.text(
                "Неизвестная или недоступная для записи команда VCP.", "This VCP code is unknown or read-only.")
        }
    }
}

enum VCP: UInt8, CaseIterable {
    case brightness = 0x10
    case contrast = 0x12
    case volume = 0x62
    case mute = 0x8d
    case input = 0x60
    case redGain = 0x16
    case greenGain = 0x18
    case blueGain = 0x1a
    case sharpness = 0x87
    case saturation = 0x8a
    case hue = 0x90
    case redBlack = 0x6c
    case greenBlack = 0x6e
    case blueBlack = 0x70
    case power = 0xd6
    case tvSharpness = 0x8c
    case tvContrast = 0x8e
    case tvBlack = 0x92
    case redSaturation = 0x59
    case yellowSaturation = 0x5a
    case greenSaturation = 0x5b
    case cyanSaturation = 0x5c
    case blueSaturation = 0x5d
    case magentaSaturation = 0x5e
    case redHue = 0x9b
    case yellowHue = 0x9c
    case greenHue = 0x9d
    case cyanHue = 0x9e
    case blueHue = 0x9f
    case magentaHue = 0xa0

    static let basic: [Self] = [.brightness, .contrast, .volume, .mute, .input]
    static let standardInputs: [UInt16] = [1, 2, 3, 4, 0x0f, 0x10, 0x11, 0x12]
    static let advanced: [Self] = [
        .redGain, .greenGain, .blueGain, .sharpness, .saturation, .hue, .redBlack, .greenBlack, .blueBlack, .power,
    ]
    static let tv: [Self] = [.tvSharpness, .tvContrast, .tvBlack]
    static let sixAxis: [Self] = [
        .redSaturation, .yellowSaturation, .greenSaturation, .cyanSaturation, .blueSaturation, .magentaSaturation,
        .redHue, .yellowHue, .greenHue, .cyanHue, .blueHue, .magentaHue,
    ]
    var continuous: Bool { self != .mute && self != .input && self != .power }
    var hex: String { String(format: "0x%02X", rawValue) }
    var name: String { String(describing: self) }

    static func resolve(_ input: String) throws -> Self {
        let text = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count == 4, text.hasPrefix("0x"),
            let number = UInt8(text.dropFirst(2), radix: 16), let code = Self(rawValue: number)
        {
            return code
        }
        let normalized = text.filter { $0 != "-" && $0 != "_" }
        if let code = allCases.first(where: { $0.name.lowercased() == normalized }) { return code }
        let aliases: [String: Self] = [
            "red": .redGain, "green": .greenGain, "blue": .blueGain,
            "gainred": .redGain, "gaingreen": .greenGain, "gainblue": .blueGain,
        ]
        if let code = aliases[normalized] { return code }
        throw DDCError.unknownFeature
    }

    func validatedTarget(_ value: UInt16, current: Reading, inputs: [UInt16] = []) throws -> UInt16 {
        switch self {
        case .power:
            guard (1...4).contains(current.current), (1...4).contains(value), inputs.contains(value),
                current.maximum == 0 || value <= current.maximum
            else { throw DDCError.invalidValue }
        case .input:
            let allowed = inputs.isEmpty ? Self.standardInputs : inputs
            guard (1...255).contains(current.current), (1...255).contains(value), allowed.contains(value),
                current.maximum == 0 || value <= current.maximum
            else { throw DDCError.invalidValue }
        case .mute:
            guard [1, 2].contains(current.current & 255), value == 1 || value == 2,
                current.maximum == 0 || value <= current.maximum
            else {
                throw DDCError.invalidValue
            }
            // MCCS 2.2 stores screen blanking in the high byte.
            return current.current & 0xff00 | value
        default:
            _ = try current.normalized()
            guard value <= current.maximum else { throw DDCError.invalidValue }
        }
        return value
    }

    /// Always read on the same connection immediately before writing. A
    /// successful transport result alone does not confirm the requested value.
    func update(
        read: () throws -> Reading, value: (Reading) throws -> UInt16,
        inputs: () throws -> [UInt16], write: (UInt16) throws -> Void
    ) throws -> Reading? {
        let options: [UInt16] = [.input, .power].contains(self) ? (try? inputs()) ?? [] : []
        let current = try read()
        let desired = try value(current)
        let target = try validatedTarget(desired, current: current, inputs: options)
        if target == current.current { return current }
        try write(target)
        if self == .input || (self == .power && target != 1) { return nil }
        guard let actual = try? read(), actual.current == target else { throw DDCError.unconfirmed }
        return actual
    }

    func report(_ reading: Reading?, requested: UInt16? = nil) throws -> String {
        var fields: [String: Any] = ["name": name, "code": hex, "confirmed": reading != nil]
        if let reading {
            fields["current"] = self == .mute ? reading.current & 0xff : reading.current
            fields["maximum"] = reading.maximum
        }
        if let requested { fields["requested"] = requested }
        let result = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        return String(decoding: result, as: UTF8.self)
    }

    var label: String {
        switch self {
        case .brightness: return L10n.text("Яркость", "Brightness")
        case .contrast: return L10n.text("Контрастность", "Contrast")
        case .volume: return L10n.text("Громкость", "Volume")
        case .mute: return L10n.text("Без звука", "Mute")
        case .input: return L10n.text("Видеовход", "Video Input")
        case .power: return L10n.text("Питание", "Power")
        case .redGain: return L10n.text("Усиление R", "Red Gain")
        case .greenGain: return L10n.text("Усиление G", "Green Gain")
        case .blueGain: return L10n.text("Усиление B", "Blue Gain")
        case .sharpness: return L10n.text("Резкость", "Sharpness")
        case .saturation: return L10n.text("Насыщенность", "Saturation")
        case .hue: return L10n.text("Оттенок", "Hue")
        case .redBlack: return L10n.text("Уровень чёрного R", "Black Level (Red)")
        case .greenBlack: return L10n.text("Уровень чёрного G", "Black Level (Green)")
        case .blueBlack: return L10n.text("Уровень чёрного B", "Black Level (Blue)")
        case .tvSharpness: return L10n.text("ТВ · резкость", "TV Sharpness")
        case .tvContrast: return L10n.text("ТВ · контраст", "TV Contrast")
        case .tvBlack: return L10n.text("ТВ · чёрный", "TV Black Level")
        case .redSaturation: return L10n.text("Насыщенность R", "Red Saturation")
        case .yellowSaturation: return L10n.text("Насыщенность Y", "Yellow Saturation")
        case .greenSaturation: return L10n.text("Насыщенность G", "Green Saturation")
        case .cyanSaturation: return L10n.text("Насыщенность C", "Cyan Saturation")
        case .blueSaturation: return L10n.text("Насыщенность B", "Blue Saturation")
        case .magentaSaturation: return L10n.text("Насыщенность M", "Magenta Saturation")
        case .redHue: return L10n.text("Оттенок R", "Red Hue")
        case .yellowHue: return L10n.text("Оттенок Y", "Yellow Hue")
        case .greenHue: return L10n.text("Оттенок G", "Green Hue")
        case .cyanHue: return L10n.text("Оттенок C", "Cyan Hue")
        case .blueHue: return L10n.text("Оттенок B", "Blue Hue")
        case .magentaHue: return L10n.text("Оттенок M", "Magenta Hue")
        }
    }

    static func powerName(_ code: UInt16) -> String {
        switch code {
        case 1: return L10n.text("Включено", "On")
        case 2: return L10n.text("Ожидание", "Standby")
        case 3: return L10n.text("Сон", "Sleep")
        case 4: return L10n.text("Выключено", "Off")
        default: return L10n.text("Неизвестно", "Unknown")
        }
    }

    static func inputName(_ code: UInt16) -> String {
        switch code {
        case 0x01, 0x02: return "VGA \(code)"
        case 0x03, 0x04: return "DVI \(code - 2)"
        case 0x0f, 0x10: return "DisplayPort \(code - 14)"
        case 0x11, 0x12: return "HDMI \(code - 16)"
        default: return String(format: L10n.text("Вход 0x%02X", "Input 0x%02X"), code)
        }
    }
}

struct Reading: Equatable {
    let current: UInt16
    let maximum: UInt16

    func normalized() throws -> Double {
        guard maximum > 0, current <= maximum else { throw DDCError.invalidValue }
        return Double(current) / Double(maximum)
    }

    func scale(_ level: Double) throws -> UInt16 {
        guard (0...1).contains(level), maximum > 0 else { throw DDCError.invalidValue }
        return UInt16((level * Double(maximum)).rounded())
    }
}

/// VESA DDC/CI framing. The monitor address is included in the outgoing
/// checksum. The checksum on replies uses the virtual host address 0x50.
enum DDC {
    static func request(_ body: [UInt8]) -> [UInt8] {
        let packet = [0x51, UInt8(0x80 | body.count)] + body
        return packet + [packet.reduce(UInt8(0x6e), ^)]
    }

    static func read(_ code: VCP) -> [UInt8] { request([1, code.rawValue]) }

    static func write(_ code: VCP, _ value: UInt16) -> [UInt8] {
        request([3, code.rawValue, UInt8(value >> 8), UInt8(truncatingIfNeeded: value)])
    }

    static func parse(_ reply: [UInt8], expecting code: VCP) throws -> Reading {
        guard reply.count >= 11, reply[0] == 0x6e, reply[2] == 2, reply[4] == code.rawValue else {
            throw DDCError.badFrame
        }
        // Some IOAVService implementations replace the length with the I²C
        // offset. The length of a Get VCP reply is fixed, so reconstruct it
        // only if the resulting checksum is valid.
        var frame = Array(reply.prefix(11))
        if frame[1] == 0 { frame[1] = 0x88 }
        guard frame[1] == 0x88, frame.reduce(UInt8(0x50), ^) == 0 else { throw DDCError.badFrame }
        // All allow-listed features are set parameters, never momentary commands.
        guard frame[3] == 0, frame[5] == 0 else { throw DDCError.unsupported }
        let max = UInt16(frame[6]) << 8 | UInt16(frame[7])
        let value = UInt16(frame[8]) << 8 | UInt16(frame[9])
        let reading = Reading(current: value, maximum: max)
        switch code {
        case .mute:
            guard [1, 2].contains(value & 0xff) else { throw DDCError.unsupported }
        case .power:
            guard (1...4).contains(value) else { throw DDCError.unsupported }
        case .input:
            guard (1...255).contains(value) else { throw DDCError.unsupported }
        default: _ = try reading.normalized()
        }
        return reading
    }

    static func capabilityFragment(_ reply: [UInt8], offset: UInt16) throws -> [UInt8] {
        guard reply.count >= 6, reply[0] == 0x6e, reply[1] >= 0x83, reply[1] <= 0xa3, reply[2] == 0xe3,
            reply[3] == UInt8(offset >> 8), reply[4] == UInt8(truncatingIfNeeded: offset)
        else {
            throw DDCError.badFrame
        }
        let end = Int(reply[1] & 0x7f) + 2
        guard end < reply.count, reply[...end].reduce(UInt8(0x50), ^) == 0 else { throw DDCError.badFrame }
        return Array(reply[5..<end])
    }

    static func inputCodes(in capabilities: String) -> [UInt16] {
        options(for: .input, in: capabilities)
    }

    static func options(for code: VCP, in capabilities: String) -> [UInt16] {
        // Only accept a code(...) list nested immediately inside vcp(...).
        let token = String(code.hex.dropFirst(2)).lowercased()

        let lowercase = capabilities.lowercased()
        guard let begin = lowercase.range(of: #"vcp\s*\("#, options: .regularExpression) else { return [] }
        var depth = 1
        var top = ""
        for character in lowercase[begin.upperBound...] {
            if character == "(" {
                depth += 1
                if depth == 2 {
                    let feature = top.split(whereSeparator: { $0.isWhitespace }).last
                    top = feature.map(String.init) == token ? "(" : ""
                }
            } else if character == ")" {
                depth -= 1
                if depth == 0 { break }
                if depth == 1, top.hasPrefix("(") {
                    var codes: [UInt16] = []
                    for item in top.dropFirst().split(whereSeparator: { $0.isWhitespace }) {
                        guard item.count == 2, let value = UInt16(item, radix: 16), value != 0 else { return [] }
                        if !codes.contains(value) { codes.append(value) }
                    }
                    return codes
                }
                top = ""
            } else if depth == 1 || (depth == 2 && top.hasPrefix("(")) {
                top.append(character)
            }
        }
        return []
    }
}
