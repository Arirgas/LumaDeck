import LumaLanguage
import AppKit
import DisplayBridge

public struct DisplayError: LocalizedError {
    public var errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

public struct Position: Codable, Equatable, Sendable {
    public var x: Int32
    public var y: Int32
    public init(_ point: CGPoint) {
        func coordinate(_ value: CGFloat) -> Int32 {
            guard value.isFinite else { return 0 }
            return Int32(min(CGFloat(Int32.max), max(CGFloat(Int32.min), value.rounded())))
        }
        x = coordinate(point.x)
        y = coordinate(point.y)
    }
    public var point: CGPoint { CGPoint(x: Int(x), y: Int(y)) }
    public func relative(to base: Self) -> Self {
        .init(CGPoint(x: Int(x) - Int(base.x), y: Int(y) - Int(base.y)))
    }
}

public struct Mapping: Codable, Equatable {
    public let key: String
    public var mode: Mode?
    public var origin: Position
    public var mirror: String?
    public init(key: String, mode: Mode?, origin: Position, mirror: String? = nil) {
        self.key = key
        self.mode = mode
        self.origin = origin
        self.mirror = mirror
    }

    public static func snapshot(_ screens: [Screen]) -> [Mapping] {
        screens.filter(\.inUse).map { screen in
            Mapping(
                key: screen.key, mode: screen.current, origin: Position(screen.bounds.origin),
                mirror: screens.first { $0.id == screen.mirroredBy }?.key)
        }
    }

    public static func validate(_ items: [Mapping], available: Set<String>) throws {
        let keys = Set(items.map(\.key))
        guard keys.count == items.count, !items.isEmpty, keys.isSubset(of: available) else {
            throw DisplayError(
                L10n.text(
                    "Часть дисплеев недоступна или их идентификаторы совпадают.",
                    "Some displays are unavailable or have duplicate identifiers."))
        }
        let sources = Set(items.filter { $0.mirror == nil }.map(\.key))
        guard !sources.isEmpty, items.compactMap(\.mirror).allSatisfy(sources.contains) else {
            throw DisplayError(
                L10n.text("Для повтора выберите независимый экран.", "Select a display that isn’t already mirrored."))
        }
    }
}

public enum Changes {
    private static func check(_ error: CGError) throws {
        guard error == .success else {
            throw DisplayError(
                L10n.text(
                    "macOS отклонила изменение (код \(error.rawValue)). Проверьте подключения и выйдите из полноэкранного режима.",
                    "macOS declined the change (code \(error.rawValue)). Check your connections and exit full screen.")
            )
        }
    }
    public static var canEnable: Bool { LDCanEnable() }

    private static func commit(preview: Bool, _ work: (CGDisplayConfigRef) throws -> Void) throws {
        var config: CGDisplayConfigRef?
        try check(CGBeginDisplayConfiguration(&config))
        guard let config else {
            throw DisplayError(
                L10n.text("Не удалось начать настройку дисплеев.", "Couldn’t start configuring the displays."))
        }
        do { try work(config) } catch {
            CGCancelDisplayConfiguration(config)
            throw error
        }
        try check(CGCompleteDisplayConfiguration(config, preview ? .forAppOnly : .forSession))
    }

    public static func enable(_ display: CGDirectDisplayID, enabled: Bool, preview: Bool) throws {
        guard enabled || CGDisplayIsMain(display) == 0 else {
            throw DisplayError(
                L10n.text("Сначала выберите другой главный экран.", "Choose another main display first."))
        }
        try commit(preview: preview) { try check(LDEnable($0, display, enabled)) }
    }

    public static func apply(
        _ map: [Mapping], screens: [Screen], preview: Bool,
        arrange: Bool = true
    ) throws {
        let changed = Set(map.map(\.key))
        let eligible = screens.filter { $0.inUse && changed.contains($0.key) }
        let keys = Set(eligible.map(\.key))
        try Mapping.validate(map, available: keys)
        guard eligible.count == keys.count else {
            throw DisplayError(
                L10n.text("Неоднозначные идентификаторы дисплеев.", "The display identifiers aren’t unique."))
        }
        let byKey = Dictionary(uniqueKeysWithValues: eligible.map { ($0.key, $0) })
        try commit(preview: preview) { config in
            for item in map {
                guard let target = byKey[item.key], target.isCurrent else {
                    throw DisplayError(L10n.text("Дисплей был отключён.", "The display was disconnected."))
                }
                let id = target.id
                if arrange {
                    let source = item.mirror.flatMap { byKey[$0]?.id } ?? kCGNullDirectDisplay
                    if source != CGDisplayMirrorsDisplay(id) || source != 0 {
                        try check(CGConfigureDisplayMirrorOfDisplay(config, id, source))
                    }
                }
                if item.mirror != nil { continue }
                if let mode = item.mode {
                    // Quartz may omit the current (e.g. mirrored) mode from
                    // the advertised desktop list. It can still be retained.
                    var modes = Screen.rawModes(id)
                    if let current = CGDisplayCopyDisplayMode(id) { modes.append(current) }
                    guard
                        let raw = modes.first(where: { Mode($0) == mode })
                            ?? modes.first(where: { Mode($0).equivalent(to: mode) })
                    else {
                        throw DisplayError(
                            L10n.text(
                                "Режим \(mode.size.detail) · \(mode.frequency) больше недоступен.",
                                "The \(mode.size.detail) · \(mode.frequency) mode is no longer available."))
                    }
                    try check(CGConfigureDisplayWithDisplayMode(config, id, raw, nil))
                }
                if arrange {
                    try check(CGConfigureDisplayOrigin(config, id, item.origin.x, item.origin.y))
                }
            }
        }
    }

    public static func rotate(_ id: UInt32, to degrees: Int) throws {
        if !LDRotate(id, Int32(degrees)) {
            throw DisplayError(
                L10n.text("Поворот недоступен на этом дисплее.", "This display doesn’t support rotation."))
        }
    }
    public static func preset(_ id: UInt32, index: Int) throws {
        if !LDSetPreset(id, Int32(index)) {
            throw DisplayError(L10n.text("Не удалось выбрать пресет Apple.", "Couldn’t select the Apple preset."))
        }
    }
    public static func hdr(_ id: UInt32, enabled: Bool) throws {
        if !LDSetHDR(id, enabled) {
            throw DisplayError(L10n.text("Переключение HDR недоступно.", "HDR switching is unavailable."))
        }
    }
    public static func profile(_ id: UInt32, url: URL?) throws {
        if !LDSetICC(id, url) {
            throw DisplayError(
                L10n.text(
                    "ColorSync отклонила профиль. Используйте профиль RGB для монитора.",
                    "ColorSync rejected the profile. Choose an RGB display profile."))
        }
    }
}
