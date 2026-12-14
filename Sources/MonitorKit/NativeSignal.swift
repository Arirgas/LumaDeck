import LumaLanguage
import AppKit
import IOKit
import MonitorBridge

struct SignalColor: Hashable {
    let encoding: Int
    let bits: Int
    let range: Int
    let eotf: Int

    private static let names = [0: "RGB", 1: "YCbCr 4:2:0", 2: "YCbCr 4:2:2", 3: "YCbCr 4:4:4"]
    private static let gamma = [0: "SDR", 1: "HDR", 2: "PQ", 3: "HLG"]

    init?(encoding: Int, bits: Int, range: Int, eotf: Int) {
        guard Self.names[encoding] != nil, [6, 8, 10, 12, 16].contains(bits),
            (0...1).contains(range), Self.gamma[eotf] != nil
        else { return nil }
        self.encoding = encoding
        self.bits = bits
        self.range = range
        self.eotf = eotf
    }

    var description: String {
        let levels = range == 0 ? L10n.text("полный", "full range") : L10n.text("ограниченный", "limited range")
        return L10n.text(
            "\(Self.names[encoding] ?? "—") · \(bits) бит · \(levels)",
            "\(Self.names[encoding] ?? "—") · \(bits)-bit · \(levels)")
    }

    var transfer: String { Self.gamma[eotf] ?? "—" }
}

struct LinkMode: Hashable, Identifiable {
    let id: UInt64
    let color: SignalColor
    var description: String { color.description + " · " + (color.eotf == 2 ? "HDR10" : color.transfer) }

    init?(_ record: [String: Any]) {
        guard let key = record["key"] as? UInt64, key != 0,
            let name = record["format"] as? String, let transfer = record["transfer"] as? String,
            let bits = record["depth"] as? Int, [8, 10, 12].contains(bits)
        else { return nil }
        let spec: (Int, Int, Int)
        switch (transfer, name) {
        case ("SDR", "RGBFullRange"): spec = (0, 0, 0)
        case ("SDR", "RGBLimitedRange"): spec = (0, 1, 0)
        case ("SDR", "YCbCr420LimitedRange"): spec = (1, 1, 0)
        case ("SDR", "YCbCr422LimitedRange"): spec = (2, 1, 0)
        case ("SDR", "YCbCr444LimitedRange"): spec = (3, 1, 0)
        case ("HDR10", "HDR10_RGBFullRange"): spec = (0, 0, 2)
        case ("HDR10", "HDR10_RGBLimitedRange"): spec = (0, 1, 2)
        case ("HDR10", "HDR10_420LimitedRange"): spec = (1, 1, 2)
        case ("HDR10", "HDR10_422LimitedRange"): spec = (2, 1, 2)
        case ("HDR10", "HDR10_444LimitedRange"): spec = (3, 1, 2)
        default: return nil
        }
        guard let parsed = SignalColor(encoding: spec.0, bits: bits, range: spec.1, eotf: spec.2),
            parsed.eotf == 0 || bits >= 10
        else { return nil }
        id = key
        color = parsed
    }
}

struct LinkInventory {
    let uuid: String
    let seed: UInt32
    let vrr: Bool
    let current: LinkMode
    let choices: [LinkMode]

    init?(data: [String: Any], driver: SignalInfo, expectedName: String, mirrored: Bool) {
        guard let name = data["product"] as? String, !expectedName.isEmpty, name == expectedName,
            let key = data["uuid"] as? String, UUID(uuidString: key) != nil,
            let generation = data["seed"] as? UInt32, let variable = data["vrr"] as? Bool,
            let width = data["width"] as? Int, width == driver.width,
            let height = data["height"] as? Int, height == driver.height,
            let rate = data["hz"] as? Double, abs(rate - driver.hz) <= 0.01,
            let record = data["current"] as? [String: Any], let active = LinkMode(record),
            let entries = data["choices"] as? [[String: Any]]
        else { return nil }
        if let hdr = data["skyHDR"] as? Int, hdr >= 0, hdr != (active.color.eotf == 2 ? 1 : 0) {
            // A stale QuartzCore currentMode must never become a rollback target.
            return nil
        }
        uuid = key
        seed = generation
        vrr = variable
        current = active
        let parsed = entries.compactMap(LinkMode.init)
        let keyed = Dictionary(grouping: parsed, by: \.id)
        let grouped = Dictionary(grouping: parsed, by: \.color)
        let safe = parsed.filter { mode in
            keyed[mode.id]?.count == 1 && grouped[mode.color]?.count == 1 && driver.colors.contains(mode.color)
        }
        guard !mirrored, driver.physicalTiming, data["setter"] as? Bool == true, safe.contains(active) else {
            choices = []
            return
        }
        choices = safe.sorted { $0.description.localizedStandardCompare($1.description) == .orderedAscending }
    }

    static func read(_ device: OverrideDevice, driver: SignalInfo, list: Bool = true) -> Self? {
        guard !device.builtin,
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == device.id
            }), let data = LDMCopyLinkModes(device.id, list) as? [String: Any]
        else { return nil }
        return Self(
            data: data, driver: driver, expectedName: screen.localizedName,
            mirrored: CGDisplayIsInMirrorSet(device.id) != 0)
    }
}

enum FrameSetting: String, CaseIterable {
    case dither = "enableDither"
    case uniformity = "uniformity2D"

    var title: String {
        switch self {
        case .dither: return L10n.text("Временной дизеринг GPU", "GPU Temporal Dithering")
        case .uniformity: return L10n.text("Коррекция равномерности панели", "Panel Uniformity Correction")
        }
    }

    func read(_ node: io_service_t) -> Bool? {
        guard let value = IORegistryEntryCreateCFProperty(node, rawValue as CFString, nil, 0)?.takeRetainedValue(),
            CFGetTypeID(value) == CFBooleanGetTypeID()
        else { return nil }
        return value as? Bool
    }
}

struct SignalInfo {
    let width: Int
    let height: Int
    let hz: Double
    let physicalTiming: Bool
    let colors: Set<SignalColor>
    let formats: [String]
    let timingID: Int?
    let registryID: UInt64
    var settings: [FrameSetting: Bool] = [:]
    var link: LinkInventory?
    var detached: DetachedSignal?
    var timings: [PreferredTiming] = []

    init?(timing: [String: Any], registryID: UInt64 = 0) {
        guard let h = timing["HorizontalAttributes"] as? [String: Any],
            let v = timing["VerticalAttributes"] as? [String: Any],
            let w = h["Active"] as? Int, let y = v["Active"] as? Int,
            w > 0, w <= 32768, y > 0, y <= 32768,
            let sync = v["SyncRate"] as? Int, sync > 0, sync <= 65536 * 2000,
            let modes = timing["ColorModes"] as? [[String: Any]]
        else { return nil }
        width = w
        height = y
        hz = Double(sync) / 65536
        self.registryID = registryID
        timingID = timing["ID"] as? Int
        physicalTiming =
            timing["IsVirtual"] as? Bool == false && timing["IsInterlaced"] as? Bool == false
            && timing["UnsafeColorElementIDs"] is [Int]
        let unsafe = Set(timing["UnsafeColorElementIDs"] as? [Int] ?? [])
        var unique = Set<SignalColor>()
        for mode in modes {
            guard let id = mode["ID"] as? Int, !unsafe.contains(id), mode["IsVirtual"] as? Bool == false,
                let encoding = mode["PixelEncoding"] as? Int,
                let depth = mode["Depth"] as? Int,
                let range = mode["DynamicRange"] as? Int,
                let eotf = mode["EOTF"] as? Int,
                let color = SignalColor(encoding: encoding, bits: depth, range: range, eotf: eotf)
            else { continue }
            unique.insert(color)
        }
        colors = unique
        formats = Dictionary(grouping: unique, by: \.description).map {
            $0.key + " · " + $0.value.map(\.transfer).sorted().joined(separator: ", ")
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func onDriver<T>(_ display: OverrideDevice, work: (io_service_t, UInt64) throws -> T) throws -> T {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &iterator) == 0
        else { throw DDCError.noChannel }
        defer { IOObjectRelease(iterator) }
        var results: [io_service_t] = []
        defer { results.forEach { IOObjectRelease($0) } }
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
            guard IOObjectRetain(node) == 0 else { throw DDCError.offline }
            results.append(node)
        }
        guard let node = results.first, results.count == 1 else { throw DDCError.noChannel }
        var registry: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(node, &registry) == 0, registry != 0 else { throw DDCError.offline }
        return try work(node, registry)
    }

    static func read(for display: OverrideDevice) -> Self? {
        try? onDriver(display) { node, registry in
            func property(_ key: String) -> AnyObject? {
                IORegistryEntryCreateCFProperty(node, key as CFString, nil, 0)?.takeRetainedValue()
            }
            guard let active = property("DPTimingModeId") as? Int,
                let timings = property("TimingElements") as? [[String: Any]],
                let timing = timings.first(where: { $0["ID"] as? Int == active }),
                var info = SignalInfo(timing: timing, registryID: registry)
            else { throw DDCError.noChannel }
            for setting in FrameSetting.allCases where display.builtin || setting == .dither {
                info.settings[setting] = setting.read(node)
            }
            if !display.builtin {
                var known = Set<[UInt8]>()
                info.timings = timings.compactMap(PreferredTiming.init).filter { known.insert($0.id).inserted }
                    .sorted { ($0.width, $0.height, $0.rate) < ($1.width, $1.height, $1.rate) }
            }
            info.link = LinkInventory.read(display, driver: info)
            return info
        }
    }

    func matches(_ other: Self) -> Bool {
        guard registryID != 0, registryID == other.registryID, timingID != nil, timingID == other.timingID,
            width == other.width, height == other.height, hz == other.hz,
            link?.uuid == other.link?.uuid, link?.vrr == other.link?.vrr
        else { return false }
        return true
    }

    func write(_ setting: FrameSetting, value: Bool, device: OverrideDevice) throws {
        guard let previous = settings[setting], previous != value, device.builtin || setting == .dither else {
            throw DDCError.unsupported
        }
        try Self.onDriver(device) { node, registry in
            try device.requireCurrent()
            guard registry == registryID, setting.read(node) == previous else { throw DDCError.offline }
            let result = IORegistryEntrySetCFProperty(
                node, setting.rawValue as CFString, value ? kCFBooleanTrue : kCFBooleanFalse)
            guard result == 0 else {
                throw OverrideError(
                    String(
                        format: L10n.text(
                            "Драйвер отклонил запрос (0x%08X).", "The driver rejected the request (0x%08X)."), result))
            }
        }
    }
}

extension SignalInfo {
    func report() throws -> String {
        func details(_ format: SignalColor) -> [String: Any] {
            return [
                "encoding": ["RGB", "YCbCr420", "YCbCr422", "YCbCr444"][format.encoding],
                "bits": format.bits, "range": format.range == 0 ? "full" : "limited",
                "transfer": format.eotf == 2 ? "HDR10" : format.transfer,
            ]
        }
        var result: [String: Any] = [
            "width": width, "height": height, "refreshHz": hz,
            "driverFormats": formats, "options": link?.choices.map { details($0.color) } ?? [],
        ]
        if let link {
            result["current"] = details(link.current.color)
            result["vrr"] = link.vrr
        } else if let detached {
            result["current"] = details(detached.current)
            result["vrr"] = detached.variable
            result["detectedOptions"] = detached.detected.map(details)
            result["readOnly"] = true
            result["source"] = "native-link"
            result["notice"] = DetachedSignal.notice
        }
        if let value = settings[.dither] { result["dither"] = value }
        if let value = settings[.uniformity] { result["uniformity"] = value }
        return String(
            decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
    }
}

extension MonitorControl {
    /// Read-only, with no EDID serial number, UUID, registry path or opaque mode identifiers.
    @MainActor public static func signalReport(_ id: CGDirectDisplayID) throws -> String {
        let device = try OverrideDevice(id)
        try device.requireCurrent()
        guard var info = SignalInfo.read(for: device) else {
            throw OverrideError(
                L10n.text("Драйвер не передал данные о сигнале.", "The driver didn’t report any signal information."))
        }
        if !device.builtin, info.link == nil, let bytes = DetachedSignal.request(id) {
            try device.requireCurrent()
            if let fresh = SignalInfo.read(for: device) {
                info = fresh
                if fresh.link == nil { info.detached = DetachedSignal(bytes, driver: fresh, hdr: LDMSystemHDR(id)) }
            }
        }
        return try info.report()
    }
}
