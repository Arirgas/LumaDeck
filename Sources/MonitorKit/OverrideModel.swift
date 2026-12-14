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
                "Подключено несколько совпадающих дисплеев. Для настройки оставьте один экземпляр модели.")
        }
    }

    func checkPhysical(_ edid: EDID?) throws {
        try requireCurrent(modelWide: true)
        guard builtin || (edid?.validBase == true && edid?.id.matches(hardware) == true) else {
            throw OverrideError("Нужен встроенный экран или физический монитор с однозначным EDID.")
        }
    }
}

struct SignalInfo {
    let width: Int
    let height: Int
    let hz: Double
    let formats: [String]

    private static let names = [0: "RGB", 1: "YCbCr 4:2:0", 2: "YCbCr 4:2:2", 3: "YCbCr 4:4:4"]
    private static let gamma = [0: "SDR", 1: "HDR", 2: "PQ", 3: "HLG"]

    init?(timing: [String: Any]) {
        guard let h = timing["HorizontalAttributes"] as? [String: Any],
            let v = timing["VerticalAttributes"] as? [String: Any],
            let w = h["Active"] as? Int, let y = v["Active"] as? Int,
            w > 0, w <= 32768, y > 0, y <= 32768,
            let sync = v["SyncRate"] as? Int,
            let modes = timing["ColorModes"] as? [[String: Any]]
        else { return nil }
        width = w
        height = y
        hz = Double(sync) / 65536
        let unsafe = Set(timing["UnsafeColorElementIDs"] as? [Int] ?? [])
        var groups: [String: Set<String>] = [:]
        for mode in modes {
            guard let id = mode["ID"] as? Int, !unsafe.contains(id), mode["IsVirtual"] as? Bool != true,
                let encoding = mode["PixelEncoding"] as? Int, let format = Self.names[encoding],
                let depth = mode["Depth"] as? Int,
                let range = mode["DynamicRange"] as? Int,
                let eotf = mode["EOTF"] as? Int, let transfer = Self.gamma[eotf]
            else { continue }
            let levels = [0: "полный", 1: "ограниченный"][range] ?? "неизвестный"
            groups["\(format) · \(depth) бит · \(levels)", default: []].insert(transfer)
        }
        formats = groups.map { $0.key + " · " + $0.value.sorted().joined(separator: ", ") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func read(for display: OverrideDevice) -> Self? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &iterator) == 0
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var results: [Self] = []
        while true {
            let node = IOIteratorNext(iterator)
            guard node != 0 else { break }
            defer { IOObjectRelease(node) }
            func property(_ key: String) -> AnyObject? {
                IORegistryEntryCreateCFProperty(node, key as CFString, nil, 0)?.takeRetainedValue()
            }
            let external = property("external") as? Bool ?? false
            guard external != display.builtin else { continue }
            if external {
                guard let attributes = property("DisplayAttributes") as? [String: Any],
                    let product = attributes["ProductAttributes"] as? [String: Any],
                    let vendor = product["LegacyManufacturerID"] as? UInt32,
                    let model = product["ProductID"] as? UInt32,
                    display.hardware.matches(
                        MonitorID(
                            vendor: vendor, model: model,
                            serial: product["SerialNumber"] as? UInt32 ?? 0))
                else { continue }
            }
            guard let active = property("DPTimingModeId") as? Int,
                let timings = property("TimingElements") as? [[String: Any]],
                let timing = timings.first(where: { $0["ID"] as? Int == active }),
                let info = SignalInfo(timing: timing)
            else { continue }
            results.append(info)
        }
        return results.count == 1 ? results.first : nil
    }
}

struct NativeScale: Hashable, Identifiable {
    let width: Int
    let height: Int
    var id: String { "\(width) × \(height)" }

    init(_ width: Int, _ height: Int) throws {
        guard (320...4096).contains(width), (240...4096).contains(height), width * height <= 8192 * 4320 / 4 else {
            throw OverrideError("Размер вне диапазона. Укажите 320–4096 × 240–4096 точек, до 8,84 Мп.")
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
            throw OverrideError("Проверьте диапазон и шаг. Можно добавить до 128 размеров.")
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
            throw OverrideError("Существующий файл конфигурации нельзя безопасно объединить.")
        }
        return try Data(contentsOf: URL(fileURLWithPath: target))
    }

    func document(scales: [NativeScale], name: String, existing: Data? = nil) throws -> Data {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.vendor > 0, model.model > 0, !scales.isEmpty || !label.isEmpty,
            scales.count <= 128, label.count <= 64,
            label.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw OverrideError("Добавьте до 128 размеров или задайте название длиной до 64 символов.")
        }
        var fields: [String: Any] = ["DisplayVendorID": model.vendor, "DisplayProductID": model.model]
        if let existing {
            guard
                let source = try PropertyListSerialization.propertyList(from: existing, format: nil) as? [String: Any],
                source["DisplayVendorID"] as? UInt32 == model.vendor,
                source["DisplayProductID"] as? UInt32 == model.model,
                source["scale-resolutions"] == nil || source["scale-resolutions"] is [Data]
            else {
                throw OverrideError("У существующего профиля другая модель или неподдерживаемый формат.")
            }
            fields = source
        }
        var entries = fields["scale-resolutions"] as? [Data] ?? []
        for size in scales where !entries.contains(size.entry) { entries.append(size.entry) }
        if !entries.isEmpty { fields["scale-resolutions"] = entries }
        if !label.isEmpty { fields["DisplayProductName"] = label }
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
        guard data.count <= 32768 else { throw OverrideError("Файл слишком большой. Сократите число режимов.") }
        return data
    }
}
