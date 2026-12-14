import LumaLanguage
import AppKit
import ColorSync
import DisplayBridge

public struct PixelSize: Codable, Hashable, Comparable, Sendable {
    public let width: Int
    public let height: Int
    public let pixelsWide: Int
    public let pixelsHigh: Int

    public init(_ width: Int, _ height: Int, _ pixelsWide: Int, _ pixelsHigh: Int) {
        self.width = width
        self.height = height
        self.pixelsWide = pixelsWide
        self.pixelsHigh = pixelsHigh
    }
    public var isHiDPI: Bool { pixelsWide > width && pixelsHigh > height }
    public var label: String { "\(width) × \(height)" }
    public var pixels: String { "\(pixelsWide) × \(pixelsHigh)" }
    public var detail: String { isHiDPI ? "\(label)  HiDPI" : label }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.width, lhs.height, lhs.pixelsWide, lhs.pixelsHigh) < (
            rhs.width, rhs.height, rhs.pixelsWide, rhs.pixelsHigh
        )
    }
}

public struct Mode: Codable, Hashable, Identifiable, Sendable {
    public let size: PixelSize
    public let hundredths: Int
    public let systemID: Int32
    public var id: String { "\(systemID):\(size.detail):\(hundredths)" }
    public var hz: Double { Double(hundredths) / 100 }
    public var frequency: String {
        if hundredths == 0 { return L10n.text("Авто", "Auto") }
        return hz.formatted(.number.precision(.fractionLength(0...2))) + L10n.text(" Гц", " Hz")
    }

    public init(size: PixelSize, hz: Double, systemID: Int32) {
        self.size = size
        self.hundredths = Int((hz * 100).rounded())
        self.systemID = systemID
    }

    init(_ raw: CGDisplayMode) {
        self.init(
            size: .init(raw.width, raw.height, raw.pixelWidth, raw.pixelHeight),
            hz: raw.refreshRate, systemID: raw.ioDisplayModeID)
    }

    public func equivalent(to other: Mode) -> Bool {
        size == other.size && hundredths == other.hundredths
    }

    public static func best(in modes: [Mode], for size: PixelSize, preferred: Mode?) -> Mode? {
        let eligible = modes.filter { $0.size == size }
        if let preferred, let exact = eligible.first(where: { $0.hundredths == preferred.hundredths }) {
            return exact
        }
        return eligible.max { $0.hundredths < $1.hundredths }
    }
}

public struct Screen: Identifiable {
    public let id: CGDirectDisplayID
    public let key: String
    public let name: String
    public let builtin: Bool
    public let main: Bool
    public let active: Bool
    public let mirroredBy: CGDirectDisplayID
    public let bounds: CGRect
    public let current: Mode?
    public let modes: [Mode]
    public let colorName: String
    public let rotation: Int
    public let maxHz: Int
    public let presets: [Int: String]
    public let activePreset: String?
    public let hdr: Int
    public let edr: Double
    public let customICC: String?
    public let canRotate: Bool
    public var sizes: [PixelSize] { Array(Set(modes.map(\.size))).sorted() }
    public var icon: String { builtin ? "laptopcomputer" : "display" }
    public var inUse: Bool { active || mirroredBy != 0 }
    public var isCurrent: Bool {
        CGDisplayIsOnline(id) != 0 && !key.hasPrefix("display-") && Self.key(for: id) == key
    }
    public var symbol: String {
        main
            ? L10n.text("Главный", "Main")
            : (mirroredBy == 0 ? L10n.text("Расширение", "Extended") : L10n.text("Повтор", "Mirrored"))
    }
    public func variants(_ size: PixelSize) -> [Mode] {
        modes.filter { $0.size == size }.sorted { $0.hundredths > $1.hundredths }
    }
    public func mode(for size: PixelSize) -> Mode? { Mode.best(in: modes, for: size, preferred: current) }
    public func resolving(_ mode: Mode) -> Mode? {
        modes.first { $0 == mode } ?? modes.first { $0.equivalent(to: mode) }
    }
    public static func key(for screen: CGDirectDisplayID) -> String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(screen)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return "display-\(screen)"
    }
    static func rawModes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let available = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
        return available.filter { $0.width > 0 && $0.height > 0 && $0.isUsableForDesktopGUI() }
    }

    @MainActor private init(id: CGDirectDisplayID, native: NSScreen?) {
        self.id = id
        key = Self.key(for: id)
        main = CGDisplayIsMain(id) != 0
        builtin = CGDisplayIsBuiltin(id) != 0
        active = CGDisplayIsActive(id) != 0
        mirroredBy = CGDisplayMirrorsDisplay(id)
        bounds = CGDisplayBounds(id)
        name =
            builtin
            ? L10n.text("Встроенный дисплей", "Built-in Display")
            : native?.localizedName ?? L10n.text("Дисплей \(id)", "Display \(id)")
        current = CGDisplayCopyDisplayMode(id).map(Mode.init)
        var unique: [PixelSize: [Int: Mode]] = [:]
        for mode in Self.rawModes(id).map(Mode.init) {
            unique[mode.size, default: [:]][mode.hundredths] = mode
        }
        if let current { unique[current.size, default: [:]][current.hundredths] = current }
        let flattened: [Mode] = unique.values.flatMap { Array($0.values) }
        modes = flattened.sorted { (a: Mode, b: Mode) -> Bool in
            a.size == b.size ? a.hz > b.hz : a.size < b.size
        }
        maxHz = native?.maximumFramesPerSecond ?? Int(modes.map(\.hz).max() ?? 0)
        colorName = native?.colorSpace?.localizedName ?? "—"
        edr = Double(native?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
        rotation = Int(CGDisplayRotation(id))
        canRotate = active && !builtin && LDCanRotate(id)
        presets = active ? (LDPresets(id) as? [Int: String] ?? [:]) : [:]
        activePreset = active ? LDActivePreset(id) : nil
        hdr = active ? Int(LDHDRState(id)) : -1
        customICC = LDCustomICC(id)
    }

    @MainActor public static func all() -> [Screen] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 64)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &n) == .success else { return [] }
        let screens = NSScreen.screens
        return ids.prefix(Int(n)).map { id in
            Screen(
                id: id,
                native: screens.first {
                    $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 == id
                })
        }.sorted { a, b in a.main == b.main ? a.id < b.id : a.main }
    }
}

public struct ICCFile: Identifiable {
    public let url: URL
    public let title: String
    public var id: String { url.path }
    public static func installed() -> [Self] {
        let manager = FileManager.default
        let roots = ["/System/Library", "/Library", NSHomeDirectory() + "/Library"]
        var result: [Self] = []
        for root in roots {
            let folder = URL(fileURLWithPath: root).appendingPathComponent("ColorSync/Profiles")
            guard
                let files = manager.enumerator(
                    at: folder, includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles])
            else { continue }
            for case let url as URL in files where ["icc", "icm"].contains(url.pathExtension.lowercased()) {
                if let title = LDICCName(url) { result.append(.init(url: url, title: title)) }
            }
        }
        return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
