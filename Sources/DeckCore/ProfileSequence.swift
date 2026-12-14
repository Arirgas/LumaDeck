import LumaLanguage
import Foundation

/// A missing field leaves that part of the display unchanged. An empty
/// ColorSync path explicitly requests the factory profile.
public struct PanelAppearance: Codable, Equatable, Sendable {
    public var rotation: Int?
    public var preset: String?
    public var hdr: Bool?
    public var icc: String?

    public init(rotation: Int? = nil, preset: String? = nil, hdr: Bool? = nil, icc: String? = nil) {
        self.rotation = rotation; self.preset = preset; self.hdr = hdr; self.icc = icc
    }

    public func matches(_ live: Self) -> Bool {
        (rotation == nil || rotation == live.rotation) && (preset == nil || preset == live.preset)
            && (hdr == nil || hdr == live.hdr) && (icc == nil || icc == live.icc)
    }
}

/// Generate a finite plan, then re-read the display before each step. A
/// mode change can alter HDR and a preset can reset ColorSync. Do not retry
/// conflicting settings indefinitely, even in a protected scene.
public enum ProfileStep: Equatable, Sendable {
    case rotate(String, Int)
    case layout
    case preset(String, String)
    case hdr(String, Bool)
    case color(String, String)

    public static func steps(for entries: [String: PanelAppearance], keys: [String], online: [String]) throws -> [Self]
    {
        let expected = Set(keys)
        guard !keys.isEmpty, expected.count == keys.count, online.count == keys.count, Set(online) == expected,
            Set(entries.keys).isSubset(of: expected)
        else {
            throw DisplayError(
                L10n.text(
                    "Для расширенного профиля нужен тот же комплект дисплеев.",
                    "This advanced profile requires the same set of displays."))
        }
        var rotate = [Self](), presets = [Self](), hdr = [Self](), color = [Self]()
        for key in keys {
            guard let item = entries[key] else { continue }
            if let value = item.rotation {
                guard [0, 90, 180, 270].contains(value) else {
                    throw DisplayError(L10n.text("Неверный угол поворота.", "Invalid rotation angle."))
                }
                rotate.append(.rotate(key, value))
            }
            if let name = item.preset { presets.append(.preset(key, name)) }
            if let flag = item.hdr { hdr.append(.hdr(key, flag)) }
            if let path = item.icc { color.append(.color(key, path)) }
        }
        return rotate + [.layout] + presets + hdr + color
    }
}
