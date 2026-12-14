import LumaLanguage
import AppKit
import ColorSync
import CryptoKit
import IOKit

struct OverrideError: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct OverrideDevice: Equatable {
    let id: CGDirectDisplayID
    let uuid: String
    let hardware: MonitorID
    let builtin: Bool

    init(_ display: CGDirectDisplayID) throws {
        guard CGDisplayIsOnline(display) != 0, CGDisplayIsActive(display) != 0,
            let value = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue()
        else { throw DDCError.offline }
        id = display
        uuid = CFUUIDCreateString(nil, value) as String
        builtin = CGDisplayIsBuiltin(display) != 0
        hardware = MonitorID(display)
        guard hardware.vendor > 0, hardware.model > 0 else { throw DDCError.noChannel }
    }

    func requireCurrent(modelWide: Bool = false) throws {
        guard try OverrideDevice(id) == self else { throw DDCError.offline }
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { throw DDCError.offline }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { throw DDCError.offline }
        let matches = ids.prefix(Int(count)).filter {
            let other = MonitorID($0)
            return modelWide
                ? (hardware.vendor == other.vendor && hardware.model == other.model) : hardware.matches(other)
        }
        guard matches.count == 1, matches.first == id else {
            throw OverrideError(
                L10n.text(
                    "Подключено несколько совпадающих дисплеев. Для настройки оставьте один экземпляр модели.",
                    "Multiple displays of the same model are connected. Connect only one to configure it."))
        }
    }

    func checkPhysical(_ edid: EDID?) throws {
        try requireCurrent(modelWide: true)
        guard builtin || (edid?.validBase == true && edid?.id.matches(hardware) == true) else {
            throw OverrideError(
                L10n.text(
                    "Нужен встроенный экран или физический монитор с однозначным EDID.",
                    "Use a built-in display or a physical monitor that can be uniquely identified by its EDID."))
        }
    }
}

struct NativeScale: Hashable, Identifiable {
    let width: Int
    let height: Int
    var id: String { "\(width) × \(height)" }

    init(_ width: Int, _ height: Int) throws {
        guard (320...4096).contains(width), (240...4096).contains(height), width * height <= 8192 * 4320 / 4 else {
            throw OverrideError(
                L10n.text(
                    "Размер вне диапазона. Укажите 320–4096 × 240–4096 точек, до 8,84 Мп.",
                    "Set the width to 320–4096 points and the height to 240–4096 points, up to 8.84 megapixels."))
        }
        self.width = width
        self.height = height
    }

    var entry: Data {
        // scale-resolutions stores the physical backing size, then the
        // HiDPI bit. Each field is a 32-bit big-endian unsigned integer.
        var data = Data()
        for value in [2 * width, 2 * height, 1] {
            withUnsafeBytes(of: UInt32(value).bigEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func ladder(from start: Int, through end: Int, step: Int, panel: (Int, Int)) throws -> [Self] {
        guard (320...4096).contains(start), (start...4096).contains(end), (1...2048).contains(step),
            (end - start) / step < 128, panel.0 > 0, panel.1 > 0, panel.0 <= 32768, panel.1 <= 32768
        else {
            throw OverrideError(
                L10n.text(
                    "Проверьте диапазон и шаг. Можно добавить до 128 размеров.",
                    "Check the range and step size. You can add up to 128 sizes."))
        }
        return try stride(from: start, through: end, by: step).map { width in
            let height = Int((Double(width) * Double(panel.1) / Double(panel.0)).rounded())
            return try NativeScale(width, height)
        }
    }
}

struct NativeOverride {
    let model: MonitorID
    var vendorDirectory: String { "DisplayVendorID-" + String(model.vendor, radix: 16) }
    var filename: String { "DisplayProductID-" + String(model.model, radix: 16) }
    var target: String { "/Library/Displays/Contents/Resources/Overrides/\(vendorDirectory)/\(filename)" }
    var backup: String { "/Library/Application Support/LumaDeck/Overrides/\(vendorDirectory)-\(filename)" }
    var installed: Bool { FileManager.default.fileExists(atPath: backup + "/receipt") }

    static func digest(_ data: Data?) -> String {
        guard let data else { return "-" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func read() throws -> Data? {
        guard FileManager.default.fileExists(atPath: target) else { return nil }
        let fields = try FileManager.default.attributesOfItem(atPath: target)
        guard fields[.type] as? FileAttributeType == .typeRegular, let size = fields[.size] as? Int, size <= 65536
        else {
            throw OverrideError(
                L10n.text(
                    "Существующий файл конфигурации нельзя безопасно объединить.",
                    "The existing configuration file can’t be merged safely."))
        }
        return try Data(contentsOf: URL(fileURLWithPath: target))
    }

    func document(scales: [NativeScale], name: String, existing: Data? = nil) throws -> Data {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.vendor > 0, model.model > 0, !scales.isEmpty || !label.isEmpty,
            scales.count <= 128, label.count <= 64,
            label.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw OverrideError(
                L10n.text(
                    "Добавьте до 128 размеров или задайте название длиной до 64 символов.",
                    "Add up to 128 sizes or enter a name of up to 64 characters."))
        }
        var fields: [String: Any] = ["DisplayVendorID": model.vendor, "DisplayProductID": model.model]
        if let existing {
            guard
                let source = try PropertyListSerialization.propertyList(from: existing, format: nil) as? [String: Any],
                source["DisplayVendorID"] as? UInt32 == model.vendor,
                source["DisplayProductID"] as? UInt32 == model.model,
                source["scale-resolutions"] == nil || source["scale-resolutions"] is [Data]
            else {
                throw OverrideError(
                    L10n.text(
                        "У существующего профиля другая модель или неподдерживаемый формат.",
                        "The existing profile is for a different model or uses an unsupported format."))
            }
            fields = source
        }
        var entries = fields["scale-resolutions"] as? [Data] ?? []
        for size in scales where !entries.contains(size.entry) { entries.append(size.entry) }
        if !entries.isEmpty { fields["scale-resolutions"] = entries }
        if !label.isEmpty { fields["DisplayProductName"] = label }
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
        guard data.count <= 32768 else {
            throw OverrideError(
                L10n.text(
                    "Файл слишком большой. Сократите число режимов.",
                    "The file is too large. Remove some modes and try again."))
        }
        return data
    }
}
