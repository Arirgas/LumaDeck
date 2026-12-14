import Foundation
import LumaLanguage

enum StudioFormat {
    static let locale = Locale(identifier: L10n.isEnglish ? "en_US" : "ru_RU")

    static func rate(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...6)).locale(locale))
    }

    /// Keep all significant digits when editing an existing list of modes.
    static func editable(_ value: Double) -> String {
        if value.rounded() == value { return rate(value) }
        return String(value).replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }
}

// Existing presets use the original Russian raw values as persistent identifiers.
// Keep those stable and localize only the text presented in menus and controls.
extension CaptureKind {
    var localizedTitle: String {
        switch self {
        case .display: return L10n.text(rawValue, "Display")
        case .window: return L10n.text(rawValue, "Window")
        case .group: return L10n.text(rawValue, "Window Group")
        case .apps: return L10n.text(rawValue, "Apps")
        }
    }
}

extension LinkRule {
    var localizedTitle: String {
        switch self {
        case .manual: return L10n.text(rawValue, "Manually")
        case .present: return L10n.text(rawValue, "When Connected")
        case .absent: return L10n.text(rawValue, "When Disconnected")
        }
    }
}

extension LinkPresentation {
    var localizedTitle: String {
        switch self {
        case .desktop: return L10n.text(rawValue, "Extend")
        case .mirror: return L10n.text(rawValue, "Mirror")
        case .stream: return L10n.text(rawValue, "Stream")
        }
    }
}

extension VideoFit {
    var localizedTitle: String {
        switch self {
        case .fit: return L10n.text(rawValue, "Fit")
        case .fill: return L10n.text(rawValue, "Fill")
        case .stretch: return L10n.text(rawValue, "Stretch")
        }
    }
}

extension PiPLevel {
    var localizedTitle: String {
        switch self {
        case .standard: return L10n.text(rawValue, "Normal")
        case .floating: return L10n.text(rawValue, "Always on Top")
        case .foreground: return L10n.text(rawValue, "Above Menu Bar")
        }
    }
}

extension PointerHighlight {
    var localizedTitle: String {
        switch self {
        case .off: return L10n.text(rawValue, "Off")
        case .accent: return L10n.text(rawValue, "System Accent")
        case .blue: return L10n.text(rawValue, "Blue")
        case .red: return L10n.text(rawValue, "Red")
        case .green: return L10n.text(rawValue, "Green")
        case .yellow: return L10n.text(rawValue, "Yellow")
        case .purple: return L10n.text(rawValue, "Purple")
        }
    }
}

extension PointerMode {
    var localizedTitle: String {
        switch self {
        case .disabled: return L10n.text(rawValue, "Off")
        case .jump: return L10n.text(rawValue, "⌘-Click to Move Pointer")
        case .relay: return L10n.text(rawValue, "Forward Clicks, Drags, and Scrolling")
        case .exclude: return L10n.text(rawValue, "Keep Pointer Off Destination Display")
        case .through: return L10n.text(rawValue, "Click Through Window")
        }
    }
}

extension VideoFilter {
    var localizedTitle: String {
        switch self {
        case .brightness: return L10n.text(rawValue, "Brightness")
        case .highlights: return L10n.text(rawValue, "Highlights")
        case .shadows: return L10n.text(rawValue, "Shadows")
        case .vibrance: return L10n.text(rawValue, "Vibrance")
        case .sepia: return L10n.text(rawValue, "Sepia")
        case .posterize: return L10n.text(rawValue, "Posterize")
        case .vignette: return L10n.text(rawValue, "Vignette")
        case .pixel: return L10n.text(rawValue, "Pixelate")
        case .crystal: return L10n.text(rawValue, "Crystallize")
        case .hexagon: return L10n.text(rawValue, "Hexagonal Pixelate")
        case .pointillize: return L10n.text(rawValue, "Pointillize")
        case .edges: return L10n.text(rawValue, "Edges")
        case .stencil: return L10n.text(rawValue, "Edge Work")
        case .cmyk: return L10n.text(rawValue, "CMYK Halftone")
        case .dots: return L10n.text(rawValue, "Dot Screen")
        case .hatch: return L10n.text(rawValue, "Hatched Screen")
        case .lines: return L10n.text(rawValue, "Line Screen")
        case .noise: return L10n.text(rawValue, "Noise Reduction")
        case .blur: return L10n.text(rawValue, "Gaussian Blur")
        case .motion: return L10n.text(rawValue, "Motion Blur")
        case .unsharp: return L10n.text(rawValue, "Unsharp Mask")
        case .bloom: return L10n.text(rawValue, "Bloom")
        case .gloom: return L10n.text(rawValue, "Gloom")
        case .invert: return L10n.text(rawValue, "Invert Colors")
        case .mono: return L10n.text(rawValue, "Mono")
        case .thermal: return L10n.text(rawValue, "Thermal")
        case .xray: return L10n.text(rawValue, "X-Ray")
        case .median: return L10n.text(rawValue, "Median")
        case .comic: return L10n.text(rawValue, "Comic Effect")
        case .noir: return L10n.text(rawValue, "Noir")
        case .chrome: return L10n.text(rawValue, "Chrome")
        case .instant: return L10n.text(rawValue, "Instant")
        case .fade: return L10n.text(rawValue, "Fade")
        case .transfer: return L10n.text(rawValue, "Transfer")
        case .process: return L10n.text(rawValue, "Process")
        }
    }
}

extension VideoBlend {
    var localizedTitle: String {
        switch self {
        case .off: return L10n.text(rawValue, "None")
        case .original: return L10n.text(rawValue, "Original Image")
        case .multiply: return L10n.text(rawValue, "Multiply")
        case .screen: return L10n.text(rawValue, "Screen")
        case .overlay: return L10n.text(rawValue, "Overlay")
        case .difference: return L10n.text(rawValue, "Difference")
        case .exclusion: return L10n.text(rawValue, "Exclusion")
        case .hard: return L10n.text(rawValue, "Hard Light")
        case .soft: return L10n.text(rawValue, "Soft Light")
        case .hue: return L10n.text(rawValue, "Hue")
        case .color: return L10n.text(rawValue, "Color")
        case .saturation: return L10n.text(rawValue, "Saturation")
        case .luminosity: return L10n.text(rawValue, "Luminosity")
        case .darken: return L10n.text(rawValue, "Darken")
        case .lighten: return L10n.text(rawValue, "Lighten")
        }
    }
}
