import LumaLanguage
import CoreGraphics
import Foundation
import simd

enum GradeError: LocalizedError {
    case invalidCube, invalidProfile, unavailable, changed, restore, failed
    var errorDescription: String? {
        switch self {
        case .invalidCube:
            return L10n.text(
                "Нужен файл .cube в UTF-8 до 24 МБ с одной таблицей 3D от 2 до 65 узлов на ось.",
                "Choose a UTF-8 .cube file up to 24 MB containing one 3D LUT with 2 to 65 points per axis.")
        case .invalidProfile:
            return L10n.text(
                "ColorSync не подтвердил преобразование ICC. Экран не изменён.",
                "ColorSync couldn’t verify the ICC transform. The display is unchanged.")
        case .unavailable:
            return L10n.text(
                "Не удалось определить исходный профиль. Изменения не применены.",
                "Couldn’t identify the original profile. No changes were applied.")
        case .changed:
            return L10n.text(
                "Профиль сменился вне LumaDeck. Текущий выбор сохранён.",
                "The profile changed outside LumaDeck. Your current selection was kept.")
        case .restore:
            return L10n.text(
                "Не удалось вернуть профиль. Выберите прежний профиль в настройках монитора.",
                "Couldn’t restore the profile. Select your previous profile in Displays settings.")
        case .failed:
            return L10n.text(
                "macOS не приняла профиль для этого дисплея.", "macOS rejected this profile for the selected display.")
        }
    }
}

/// A .cube samples R fastest. ICC CLUT records vary B fastest instead.
struct DisplayLUT: Sendable {
    typealias RGB = SIMD3<Double>
    let name: String
    let dimension: Int
    let samples: [RGB]
    let low: RGB
    let high: RGB

    init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 24 * 1024 * 1024
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit,
            let source = String(data: data, encoding: .utf8)
        else { throw GradeError.invalidCube }
        try self.init(name: url.lastPathComponent, source: source)
    }

    init(name: String, source: String) throws {
        var dimension = 0
        var entries = [RGB]()
        var low = RGB.zero, high = RGB(repeating: 1)
        func vector(_ fields: [Substring]) throws -> RGB {
            guard fields.count == 3, let r = Double(fields[0]), let g = Double(fields[1]), let b = Double(fields[2]),
                r.isFinite && g.isFinite && b.isFinite, max(abs(r), abs(g), abs(b)) <= 65536
            else { throw GradeError.invalidCube }
            return RGB(r, g, b)
        }
        let lines = source.drop(while: { $0 == "\u{FEFF}" }).lazy.split(whereSeparator: \.isNewline)
        for line in lines {
            let keys = source[line.startIndex..<line.endIndex].prefix(while: { $0 != "#" }).split(
                maxSplits: 4, whereSeparator: \.isWhitespace)
            guard let first = keys.first else { continue }
            switch first {
            case "TITLE": continue
            case "LUT_3D_SIZE":
                guard keys.count == 2, dimension == 0, let count = Int(keys[1]), (2...65).contains(count)
                else { throw GradeError.invalidCube }
                dimension = count
                entries.reserveCapacity(count * count * count)
            case "DOMAIN_MIN": low = try vector(Array(keys.dropFirst()))
            case "DOMAIN_MAX": high = try vector(Array(keys.dropFirst()))
            case "LUT_3D_INPUT_RANGE":
                guard keys.count == 3, let a = Double(keys[1]), let b = Double(keys[2]),
                    a.isFinite, b.isFinite, abs(a) <= 65536, abs(b) <= 65536
                else { throw GradeError.invalidCube }
                low = RGB(repeating: a)
                high = RGB(repeating: b)
            default:
                guard entries.count < dimension * dimension * dimension else { throw GradeError.invalidCube }
                entries.append(try vector(Array(keys)))
            }
        }
        guard dimension > 0, entries.count == dimension * dimension * dimension, (high - low).min() > 0.0000001
        else { throw GradeError.invalidCube }
        self.name = name
        self.dimension = dimension
        self.samples = entries
        self.low = low
        self.high = high
    }

    func color(_ rgb: RGB) -> RGB {
        let position = simd_clamp((rgb - low) / (high - low), .zero, RGB(repeating: 1)) * Double(dimension - 1)
        let a = SIMD3<Int>(position), b = simd_min(a &+ 1, SIMD3<Int>(repeating: dimension - 1))
        let delta = position - RGB(a)
        func get(_ x: Int, _ y: Int, _ z: Int) -> RGB {
            samples[x + dimension * (y + dimension * z)]
        }
        func slice(_ z: Int) -> RGB {
            let top = simd_mix(get(a.x, a.y, z), get(b.x, a.y, z), RGB(repeating: delta.x))
            let bottom = simd_mix(get(a.x, b.y, z), get(b.x, b.y, z), RGB(repeating: delta.x))
            return simd_mix(top, bottom, RGB(repeating: delta.y))
        }
        return simd_mix(slice(a.z), slice(b.z), RGB(repeating: delta.z))
    }
}

struct DesktopGrade: Sendable {
    typealias RGB = SIMD3<Double>
    var cube: DisplayLUT?
    var saturation = 1.0
    var hue = 0.0
    var shadows = 0.0
    var highlights = 0.0
    var intensity = 1.0
    var p3 = false

    var isNeutral: Bool {
        intensity == 0 || (cube == nil && saturation == 1 && hue == 0 && shadows == 0 && highlights == 0)
    }

    func transform(_ source: RGB) -> RGB {
        let input = cube?.color(source) ?? source
        let luminance = simd_dot(input, RGB(0.2126, 0.7152, 0.0722))
        let gray = RGB(repeating: luminance)
        let angle = hue * Double.pi / 180
        let axis = RGB(repeating: 1 / sqrt(3))
        let chroma = input - gray
        let rotated =
            chroma * cos(angle) + simd_cross(axis, chroma) * sin(angle)
            + axis * (simd_dot(axis, chroma) * (1 - cos(angle)))
        let y = min(1, max(0, luminance))
        let lift = ((1 - y) * shadows + y * highlights) * y * (1 - y)
        let graded = simd_clamp(gray + rotated * saturation + lift, .zero, RGB(repeating: 1))
        return source + (graded - source) * intensity
    }
}
