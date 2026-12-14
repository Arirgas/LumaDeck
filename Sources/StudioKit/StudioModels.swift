import Foundation
import CoreGraphics
import LumaLanguage

struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct VirtualMode: Equatable {
    let width: Int
    let height: Int
    let refresh: Double
    let retina: Bool

    init(width: String, height: String, refresh: String, retina: Bool) throws {
        let scale = retina ? 2 : 1
        let limit = 8192 / scale
        guard let w = Int(width), let h = Int(height),
            (320...limit).contains(w), (320...limit).contains(h)
        else {
            throw StudioError(
                L10n.text(
                    "Укажите размеры от 320 до \(limit) точек по каждой стороне.",
                    "Enter a width and height between 320 and \(limit) points."))
        }
        guard w * h * scale * scale <= 8192 * 4320 else {
            throw StudioError(
                L10n.text(
                    "Превышен лимит в 35,4 Мп. Уменьшите одну из сторон.",
                    "This resolution exceeds the 35.4-megapixel limit. Reduce the width or height."))
        }
        guard let hz = Double(refresh.replacingOccurrences(of: ",", with: ".")),
            (24...240).contains(hz)
        else {
            throw StudioError(
                L10n.text("Укажите частоту от 24 до 240 Гц.", "Enter a refresh rate between 24 and 240 Hz."))
        }
        self.width = w
        self.height = h
        self.refresh = hz
        self.retina = retina
    }

    var description: String {
        "\(width) × \(height) · \(StudioFormat.rate(refresh)) " + L10n.text("Гц", "Hz") + (retina ? " · HiDPI" : "")
    }
    var pixelSize: String {
        let scale = retina ? 2 : 1
        return "\(width * scale) × \(height * scale) " + L10n.text("пикс.", "px")
    }
}

enum CaptureDetail: Int, CaseIterable, Codable, Sendable {
    case automatic = 0, compact = 1280, hd = 1920, qhd = 2560, ultra = 3840, native = 8192
    var description: String {
        switch self {
        case .automatic: return L10n.text("Авто", "Automatic")
        case .native: return L10n.text("Исходный размер (до 8K)", "Native (up to 8K)")
        default: return L10n.text("До \(rawValue) пикс.", "Up to \(rawValue) px")
        }
    }
}

struct VideoSize: Equatable {
    let width: Int
    let height: Int

    init(source: CGSize, pixelScale: CGFloat, fullScreen: Bool, detail: CaptureDetail = .automatic) throws {
        let w = source.width * pixelScale, h = source.height * pixelScale
        guard w.isFinite, h.isFinite, w >= 1, h >= 1 else {
            throw StudioError(
                L10n.text("У источника нет доступного изображения.", "The source has no image to display."))
        }
        let maxEdge: CGFloat = detail == .automatic ? (fullScreen ? 3840 : 1920) : CGFloat(detail.rawValue)
        let scale = min(1, maxEdge / max(w, h), sqrt((8192 * 4320) / w / h))
        width = max(2, Int((w * scale / 2).rounded()) * 2)
        height = max(2, Int((h * scale / 2).rounded()) * 2)
    }
}

/// .cube uses red-fastest RGB triplets. CIColorCubeWithColorSpace accepts
/// the same ordering, with an additional opaque alpha channel per sample.
struct CubeLUT: Sendable, Codable {
    let name: String
    let dimension: Int
    let data: Data

    init(url: URL) throws {
        let maxBytes = 24 * 1024 * 1024
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: maxBytes + 1),
            bytes.count <= maxBytes, let source = String(data: bytes, encoding: .utf8)
        else {
            throw StudioError(
                L10n.text(
                    "Нужен файл .cube в UTF-8 размером до 24 МБ.", "Choose a UTF-8 .cube file no larger than 24 MiB."))
        }
        try self.init(name: url.lastPathComponent, source: source)
    }

    init(name: String, source: String) throws {
        var size = 0
        var rgba = [Float]()
        var expected = 0
        let invalid = StudioError(
            L10n.text(
                "Неверный 3D LUT. Нужен файл .cube с одной таблицей от 2 до 65 узлов на ось.",
                "Invalid 3D LUT. Choose a .cube file with a single table and 2 to 65 samples per axis."))
        let content = source.drop(while: { $0 == "\u{FEFF}" })
        for raw in content.lazy.split(whereSeparator: \.isNewline) {
            let line = content[raw.startIndex..<raw.endIndex].prefix { $0 != "#" }
            let items = line.split(maxSplits: 4, whereSeparator: \.isWhitespace)
            guard let keyword = items.first else { continue }
            switch keyword {
            case "TITLE":
                continue
            case "LUT_3D_SIZE":
                guard size == 0, items.count == 2, let n = Int(items[1]), (2...65).contains(n) else {
                    throw invalid
                }
                size = n
                expected = 4 * n * n * n
                rgba.reserveCapacity(expected)
            case "DOMAIN_MIN", "DOMAIN_MAX", "LUT_3D_INPUT_RANGE":
                let fields: [Float] =
                    keyword == "LUT_3D_INPUT_RANGE"
                    ? [0, 1]
                    : Array(repeating: keyword == "DOMAIN_MIN" ? 0 : 1, count: 3)
                guard items.count == fields.count + 1,
                    items.dropFirst().compactMap({ Float($0) }) == fields
                else {
                    throw StudioError(
                        L10n.text(
                            "Поддерживается только стандартный диапазон входных значений от 0 до 1.",
                            "Only the standard input range from 0 to 1 is supported."))
                }
            default:
                guard items.count == 3, rgba.count < expected else { throw invalid }
                for item in items {
                    guard let value = Float(item), value.isFinite else { throw invalid }
                    rgba.append(value)
                }
                rgba.append(1)
            }
        }
        guard size > 0, rgba.count == expected else { throw invalid }
        self.name = name
        self.dimension = size
        self.data = rgba.withUnsafeBytes { Data($0) }
    }
}
