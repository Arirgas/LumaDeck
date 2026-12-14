import LumaLanguage
import Foundation

enum EDIDEditor {
    struct Constraints: Equatable {
        var rgbOnly = false
        var eightBit = false
        var hideHDR = false
        var fixedRange = false
        var name = ""
    }

    static func hex(_ data: Data) -> String {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 16).map { start in
            bytes[start..<min(start + 16, bytes.count)].map { String(format: "%02X", $0) }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    static func parse(_ text: String) throws -> Data {
        guard text.utf8.count <= 8192 else {
            throw OverrideError(L10n.text("Слишком длинная строка EDID.", "The EDID string is too long."))
        }
        let digits = text.filter { !$0.isWhitespace }
        guard !digits.isEmpty, digits.count <= 2048, digits.count % 256 == 0,
            digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else {
            throw OverrideError(
                L10n.text(
                    "Введите от 1 до 8 полных блоков по 128 байт в шестнадцатеричном виде.",
                    "Enter 1 to 8 complete 128-byte blocks in hexadecimal."))
        }
        var result = Data()
        var i = digits.startIndex
        while i < digits.endIndex {
            let end = digits.index(i, offsetBy: 2)
            guard let byte = UInt8(digits[i..<end], radix: 16) else { throw DDCError.invalidEDID }
            result.append(byte)
            i = end
        }
        return result
    }

    static func checksums(_ data: Data) throws -> Data {
        guard (128...1024).contains(data.count), data.count.isMultiple(of: 128) else { throw DDCError.invalidEDID }
        var bytes = [UInt8](data)
        for start in stride(from: 0, to: bytes.count, by: 128) {
            bytes[start + 127] = 0 &- bytes[start..<(start + 127)].reduce(UInt8(0), &+)
        }
        return Data(bytes)
    }

    static func validate(_ data: Data, original: Data? = nil) throws {
        guard let parsed = EDID(data: data), data.count <= 1024, parsed.validBase && parsed.validExtensions else {
            throw OverrideError(
                L10n.text(
                    "Проверьте заголовок, число блоков и контрольные суммы EDID.",
                    "Check the EDID header, block count, and checksums."))
        }
        let bytes = [UInt8](data)
        guard bytes[18] == 1, (3...4).contains(bytes[19]), bytes[20] & 0x80 != 0, parsed.id.vendor > 0 else {
            throw OverrideError(
                L10n.text(
                    "Поддерживаются цифровые дисплеи с EDID 1.3 или 1.4.",
                    "Digital displays with EDID 1.3 or 1.4 are supported."))
        }
        if let original {
            guard let baseline = EDID(data: original), baseline.validBase, baseline.validExtensions,
                baseline.id == parsed.id, baseline.serialLabel == parsed.serialLabel,
                Array(original.prefix(18)) == Array(bytes.prefix(18))
            else {
                throw OverrideError(
                    L10n.text(
                        "Производитель, модель, серийный номер и дата должны совпадать с исходным EDID.",
                        "The manufacturer, model, serial number, and date must match the original EDID."))
            }
        }
        for start in stride(from: 128, to: bytes.count, by: 128) where bytes[start] == 2 {
            _ = try collection(Array(bytes[start..<(start + 128)]))
        }
    }

    private static func collection(_ cta: [UInt8]) throws -> [[UInt8]] {
        let end = Int(cta[2])
        guard end != 0 else { return [] }
        guard (4...127).contains(end) else {
            throw OverrideError(L10n.text("Некорректное смещение в блоке CTA.", "The CTA block offset is invalid."))
        }
        var result: [[UInt8]] = []
        var i = 4
        while i < end {
            let next = i + 1 + Int(cta[i] & 31)
            guard next <= end else {
                throw OverrideError(
                    L10n.text(
                        "Блок CTA выходит за границу таблицы.", "The CTA block extends past the end of the table."))
            }
            result.append(Array(cta[i..<next]))
            i = next
        }
        return result
    }

    static func vics(in data: Data) throws -> Set<Int> {
        try validate(data)
        let bytes = Array(data)
        var codes = Set<Int>()
        for offset in stride(from: 128, to: bytes.count, by: 128) where bytes[offset] == 2 && bytes[offset + 1] >= 3 {
            for block in try collection(Array(bytes[offset..<offset + 128])) where block[0] >> 5 == 2 {
                for value in block.dropFirst() where (1...127).contains(value) || (129...192).contains(value) {
                    codes.insert(Int(value & 127))
                }
            }
        }
        return codes
    }

    static func edited(_ source: Data, constraints: Constraints) throws -> Data {
        try validate(source)
        var b = [UInt8](source)
        if !constraints.name.isEmpty {
            let label = Array(constraints.name.utf8)
            guard label.count <= 13, label.allSatisfy({ (32...126).contains($0) }),
                let i = stride(from: 54, to: 126, by: 18).first(where: {
                    b[$0] == 0 && b[$0 + 1] == 0 && b[$0 + 3] == 0xfc
                })
            else {
                throw OverrideError(
                    L10n.text(
                        "Для имени нужен существующий дескриптор названия и до 13 символов ASCII.",
                        "The EDID must already contain a name descriptor. Use up to 13 ASCII characters."))
            }
            let padded = label + [10] + [UInt8](repeating: 32, count: 13)
            b.replaceSubrange((i + 5)..<(i + 18), with: padded.prefix(13))
        }
        if b[19] >= 4 {
            if constraints.rgbOnly { b[24] &= ~0x18 }
            if constraints.eightBit && (b[20] & 0x70) > 0x20 { b[20] = (b[20] & 0x8f) | 0x20 }
        }
        for start in stride(from: 128, to: b.count, by: 128) where b[start] == 2 && b[start + 1] >= 3 {
            var cta = Array(b[start..<(start + 128)])
            if constraints.rgbOnly { cta[3] &= ~0x30 }
            let oldEnd = Int(cta[2])
            if oldEnd != 0 {
                var collectionBytes = [UInt8]()
                for var item in try collection(cta) {
                    let tag = item[0] >> 5
                    if tag == 7, item.count > 1 {
                        if constraints.rgbOnly, [14, 15].contains(item[1]) { continue }
                        if constraints.hideHDR, [6, 7].contains(item[1]) { continue }
                        // VCDB QY and QS describe selectable ranges. Clearing
                        // them leaves the default quantization of each timing.
                        if constraints.fixedRange, item[1] == 0, item.count > 2 { item[2] &= 0x3f }
                    }
                    if tag == 3, item.count >= 7, Array(item[1...3]) == [0x03, 0x0c, 0x00] {
                        if constraints.eightBit { item[6] &= ~0x78 }
                        if constraints.rgbOnly { item[6] &= ~0x08 }
                    }
                    if tag == 3, item.count >= 8, Array(item[1...3]) == [0xd8, 0x5d, 0xc4],
                        constraints.eightBit || constraints.rgbOnly
                    {
                        item[7] &= ~0x07
                    }
                    collectionBytes += item
                }
                let newEnd = 4 + collectionBytes.count
                cta[2] = UInt8(newEnd)
                let timings = Array(cta[oldEnd..<127])
                cta =
                    Array(cta.prefix(4)) + collectionBytes + timings + [UInt8](repeating: 0, count: oldEnd - newEnd + 1)
            }
            b.replaceSubrange(start..<(start + 128), with: cta)
        }
        let data = try checksums(Data(b))
        try validate(data, original: source)
        return data
    }
}
