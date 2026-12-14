import CoreImage
import LumaLanguage

/// Fractional trims are measured in the user's top-left coordinate system.
/// Return a pixel-aligned rectangle in Core Image's bottom-left coordinates.
struct FrameMargins: Equatable, Codable {
    var top = 0.0
    var bottom = 0.0
    var left = 0.0
    var right = 0.0

    func visible(in bounds: CGRect) -> CGRect {
        func pixels(_ fraction: Double, length: CGFloat) -> CGFloat {
            guard fraction.isFinite, length >= 1 else { return 0 }
            return min(length - 1, (length * max(0, fraction)).rounded())
        }
        let x = pixels(left, length: bounds.width)
        let y = pixels(bottom, length: bounds.height)
        let w = max(1, bounds.width - x - pixels(right, length: bounds.width))
        let h = max(1, bounds.height - y - pixels(top, length: bounds.height))
        return CGRect(x: bounds.minX + x, y: bounds.minY + y, width: w, height: h)
    }

    func cropped(_ image: CIImage) -> CIImage {
        guard self != .init() else { return image }
        let region = visible(in: image.extent)
        return image.cropped(to: region).transformed(
            by: CGAffineTransform(translationX: -region.minX, y: -region.minY))
    }

    func masked(_ image: CIImage) -> CIImage {
        guard self != .init() else { return image }
        let black = CIImage(color: .black).cropped(to: image.extent)
        return image.cropped(to: visible(in: image.extent)).composited(over: black)
    }
}

enum FrameGrid: Int, CaseIterable, Codable {
    case none = 0, thirds = 3, fifths = 5, tenths = 10

    var title: String { self == .none ? L10n.text("Нет", "Off") : "\(rawValue) × \(rawValue)" }

    /// Build a small number of unscaled, one-pixel guides in output space.
    func overlay(on image: CIImage, rect: CGRect) -> CIImage {
        guard self != .none, !rect.isEmpty else { return image }
        let color = CIImage(color: CIColor(red: 0.16, green: 0.92, blue: 1, alpha: 0.85))
        var result = image
        for line in 1..<rawValue {
            let ratio = CGFloat(line) / CGFloat(rawValue)
            let x = (rect.minX + ratio * rect.width).rounded(.down)
            let y = (rect.minY + ratio * rect.height).rounded(.down)
            let horizontal = CGRect(x: rect.minX, y: y, width: rect.width, height: 1)
            let vertical = CGRect(x: x, y: rect.minY, width: 1, height: rect.height)
            result = color.cropped(to: horizontal).composited(over: result)
            result = color.cropped(to: vertical).composited(over: result)
        }
        return result
    }
}
