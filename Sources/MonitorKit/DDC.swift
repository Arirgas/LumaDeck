import Foundation

enum DDCError: LocalizedError, Equatable {
    case offline, internalPanel, noChannel, ambiguous, invalidEDID, noReply, unsupported, badFrame, invalidValue,
        unconfirmed

    var errorDescription: String? {
        switch self {
        case .offline: return "Дисплей отключён. Повторите поиск после подключения."
        case .internalPanel: return "Для встроенного экрана DDC/CI не требуется."
        case .noChannel:
            return
                "Не удалось связать этот дисплей с каналом DDC/CI. Проверьте подключение и поддержку DDC/CI на мониторе."
        case .ambiguous:
            return
                "Есть несколько одинаковых мониторов без уникальных идентификаторов. Подключите нужный монитор отдельно."
        case .invalidEDID: return "Контрольная сумма базового блока EDID неверна. Управление отключено."
        case .noReply: return "Монитор не ответил. Включите DDC/CI в его меню и проверьте кабель или переходник."
        case .unsupported: return "Монитор не поддерживает эту команду."
        case .badFrame: return "Не удалось проверить ответ монитора."
        case .invalidValue: return "Значение вне допустимого диапазона."
        case .unconfirmed: return "Монитор не подтвердил изменение. Обновите показания."
        }
    }
}

enum VCP: UInt8, CaseIterable {
    case brightness = 0x10
    case contrast = 0x12
    case volume = 0x62
    case mute = 0x8d
    case input = 0x60

    var label: String {
        switch self {
        case .brightness: return "Яркость"
        case .contrast: return "Контрастность"
        case .volume: return "Громкость"
        case .mute: return "Без звука"
        case .input: return "Видеовход"
        }
    }

    static func inputName(_ code: UInt16) -> String {
        switch code {
        case 0x01, 0x02: return "VGA \(code)"
        case 0x03, 0x04: return "DVI \(code - 2)"
        case 0x0f, 0x10: return "DisplayPort \(code - 14)"
        case 0x11, 0x12: return "HDMI \(code - 16)"
        default: return String(format: "Вход 0x%02X", code)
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
        guard frame[3] == 0 else { throw DDCError.unsupported }
        let max = UInt16(frame[6]) << 8 | UInt16(frame[7])
        let value = UInt16(frame[8]) << 8 | UInt16(frame[9])
        let reading = Reading(current: value, maximum: max)
        switch code {
        case .brightness, .contrast, .volume: _ = try reading.normalized()
        case .mute:
            guard [1, 2].contains(value & 0xff) else { throw DDCError.unsupported }
        case .input:
            guard (1...255).contains(value) else { throw DDCError.unsupported }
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
        // Only accept a 60(...) list nested immediately inside vcp(...).
        let lowercase = capabilities.lowercased()
        guard let begin = lowercase.range(of: #"vcp\s*\("#, options: .regularExpression) else { return [] }
        var depth = 1
        var top = ""
        for character in lowercase[begin.upperBound...] {
            if character == "(" {
                depth += 1
                if depth == 2 {
                    let feature = top.split(whereSeparator: { $0.isWhitespace }).last
                    top = feature == "60" ? "(" : ""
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
