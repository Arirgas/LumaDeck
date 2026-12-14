import LumaLanguage
import CoreImage
import Foundation

/// Encoded sRGB values. Core Image expects RGBA floats with red changing fastest.
/// The file's input domain is mapped with CIColorMatrix ahead of the cube.
struct LiveCube: Sendable, Codable {
    let name: String
    let size: Int
    let data: Data
    let slope: SIMD3<Double>
    let offset: SIMD3<Double>

    init(_ cube: DisplayLUT) {
        name = cube.name
        size = cube.dimension
        let rgba = cube.samples.map { p in
            SIMD4<Float>(Float(min(1, max(0, p.x))), Float(min(1, max(0, p.y))), Float(min(1, max(0, p.z))), 1)
        }
        data = rgba.withUnsafeBytes { Data($0) }
        slope = SIMD3<Double>(repeating: 1) / (cube.high - cube.low)
        offset = -cube.low * slope
    }

    func apply(_ image: CIImage) -> CIImage {
        var input = image.matchedFromWorkingSpace(to: LiveImage.sRGB) ?? image
        if slope != SIMD3<Double>(repeating: 1) || offset != .zero {
            input = input.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: slope.x, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: slope.y, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: slope.z, w: 0),
                    "inputBiasVector": CIVector(x: offset.x, y: offset.y, z: offset.z, w: 0),
                ])
        }
        let applied = input.applyingFilter(
            "CIColorCube",
            parameters: [
                "inputCubeDimension": size, "inputCubeData": data,
            ])
        return applied.matchedToWorkingSpace(from: LiveImage.sRGB) ?? applied
    }
}

enum LiveStyle: String, CaseIterable, Sendable, Codable {
    case plain = "Без стилизации", relief = "Рельеф", edges = "Контуры", edgeWork = "Гравюра"
    case sketch = "Эскиз", comic = "Комикс", mono = "Монохром", noir = "Нуар", sepia = "Сепия"
    case invert = "Инверсия", book = "Бумага", poster = "Постеризация", vignette = "Виньетка"
    case pixel = "Мозаика", crystal = "Кристаллы", hex = "Шестиугольники", point = "Пуантилизм"
    case cmyk = "Растр CMYK", dot = "Точки", hatch = "Штриховка", line = "Линии"
    case bloom = "Свечение", gloom = "Дымка", blur = "Размытие", pinch = "Сжатие", bump = "Линза"

    // Presets store the original raw values. Localize only the label.
    var title: String {
        guard L10n.isEnglish else { return rawValue }
        switch self {
        case .plain: return "None"
        case .relief: return "Emboss"
        case .edges: return "Edges"
        case .edgeWork: return "Engraving"
        case .sketch: return "Sketch"
        case .comic: return "Comic"
        case .mono: return "Monochrome"
        case .noir: return "Noir"
        case .sepia: return "Sepia"
        case .invert: return "Invert"
        case .book: return "Paper"
        case .poster: return "Posterize"
        case .vignette: return "Vignette"
        case .pixel: return "Pixelate"
        case .crystal: return "Crystallize"
        case .hex: return "Hexagons"
        case .point: return "Pointillism"
        case .cmyk: return "CMYK Halftone"
        case .dot: return "Dots"
        case .hatch: return "Hatching"
        case .line: return "Lines"
        case .bloom: return "Bloom"
        case .gloom: return "Haze"
        case .blur: return "Blur"
        case .pinch: return "Pinch"
        case .bump: return "Lens"
        }
    }

    func apply(_ frame: CIImage, strength: Double) -> CIImage {
        let bounds = frame.extent
        let center = CIVector(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) * 0.48
        let s = max(0, min(1, strength))
        let scale = 2 + 28 * s
        func filter(_ name: String, _ parameters: [String: Any] = [:]) -> CIImage {
            frame.clampedToExtent().applyingFilter(name, parameters: parameters).cropped(to: bounds)
        }
        func screen(_ name: String) -> CIImage {
            filter(name, ["inputCenter": center, "inputWidth": scale, "inputAngle": .pi / 4.0, "inputSharpness": 0.75])
        }
        switch self {
        case .plain: return frame
        case .relief:
            let weights: [CGFloat] = [-2, -1, 0, -1, 0, 1, 0, 1, 2].map { $0 * (0.25 + 2 * s) }
            return filter(
                "CIConvolutionRGB3X3",
                ["inputWeights": CIVector(values: weights, count: weights.count), "inputBias": 0.5]
            )
            .applyingFilter("CIColorControls", parameters: ["inputSaturation": 0])
        case .edges: return filter("CIEdges", ["inputIntensity": 1 + 9 * s])
        case .edgeWork:
            return filter("CIEdgeWork", ["inputRadius": 1 + 10 * s])
                .composited(over: CIImage(color: .white)).cropped(to: bounds)
        case .sketch:
            return filter("CILineOverlay", ["inputEdgeIntensity": 0.25 + 4 * s])
                .composited(over: CIImage(color: .white)).cropped(to: bounds)
        case .comic: return filter("CIComicEffect")
        case .mono: return filter("CIPhotoEffectMono")
        case .noir: return filter("CIPhotoEffectNoir")
        case .sepia: return filter("CISepiaTone", ["inputIntensity": s])
        case .invert: return filter("CIColorInvert")
        case .book:
            return filter("CIColorControls", ["inputSaturation": 0, "inputContrast": 1.25])
                .applyingFilter("CIColorPosterize", parameters: ["inputLevels": 2 + (s * 14).rounded()])
        case .poster: return filter("CIColorPosterize", ["inputLevels": 2 + (s * 28).rounded()])
        case .vignette: return filter("CIVignette", ["inputIntensity": 3 * s, "inputRadius": 1])
        case .pixel: return filter("CIPixellate", ["inputCenter": center, "inputScale": scale])
        case .crystal: return filter("CICrystallize", ["inputCenter": center, "inputRadius": scale])
        case .hex: return filter("CIHexagonalPixellate", ["inputCenter": center, "inputScale": scale])
        case .point: return filter("CIPointillize", ["inputCenter": center, "inputRadius": scale])
        case .cmyk: return screen("CICMYKHalftone")
        case .dot: return screen("CIDotScreen")
        case .hatch: return screen("CIHatchedScreen")
        case .line: return screen("CILineScreen")
        case .bloom: return filter("CIBloom", ["inputIntensity": s, "inputRadius": scale])
        case .gloom: return filter("CIGloom", ["inputIntensity": s, "inputRadius": scale])
        case .blur: return filter("CIGaussianBlur", ["inputRadius": 16 * s])
        case .pinch:
            return filter("CIPinchDistortion", ["inputCenter": center, "inputRadius": radius, "inputScale": s])
        case .bump: return filter("CIBumpDistortion", ["inputCenter": center, "inputRadius": radius, "inputScale": s])
        }
    }
}

struct LiveImage: Sendable, Codable {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    var style = LiveStyle.plain
    var strength = 0.5
    var mix = 1.0
    var sharpness = 0.0
    var definition = 0.0
    var saturation = 1.0
    var vibrance = 0.0
    var hue = 0.0
    var shadow = 0.0
    var highlight = 1.0
    var contrast = 1.0
    var gamma = 1.0
    var exposure = 0.0
    var mirrorX = false
    var mirrorY = false
    var angle = 0.0
    var scale = 1.0
    var aspect = 1.0
    var offsetX = 0.0
    var offsetY = 0.0
    var trapezoidX = 0.0
    var trapezoidY = 0.0
    var width = 1.0
    var height = 1.0
    var left = 0.0
    var top = 0.0
    var cube: LiveCube?
    var edr = 1.0
    var strip = false

    var transformed: Bool {
        mirrorX || mirrorY || scale != 1 || aspect != 1 || angle != 0 || offsetX != 0 || offsetY != 0 || trapezoidX != 0
            || trapezoidY != 0
    }

    /// Metal stores row zero at the top. Do this once, after compositing all
    /// Core Image effects and AppKit cutouts in lower-left coordinates.
    static func forMetal(_ frame: CIImage) -> CIImage {
        frame.transformed(
            by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: frame.extent.minY + frame.extent.maxY))
    }

    func geometry(in rect: CGRect) -> CGAffineTransform {
        CGAffineTransform(translationX: rect.midX + offsetX * rect.width, y: rect.midY - offsetY * rect.height)
            .rotated(by: -angle * .pi / 180)
            .scaledBy(x: scale * aspect * (mirrorX ? -1 : 1), y: scale * (mirrorY ? -1 : 1))
            .translatedBy(x: -rect.midX, y: -rect.midY)
    }

    func region(in rect: CGRect) -> CGRect {
        let w = min(1, max(0.05, width)), h = min(1, max(0.05, height))
        return CGRect(
            x: rect.minX + min(max(0, left), 1 - w) * rect.width,
            y: rect.minY + (1 - h - min(max(0, top), 1 - h)) * rect.height,
            width: w * rect.width, height: h * rect.height
        ).integral.intersection(rect)
    }

    /// The frame is opaque and in the linear-sRGB working space. Every transform
    /// ends in the original bounds to keep the stream and drawable dimensions fixed.
    func render(_ source: CIImage, headroom: Double = 1) -> CIImage {
        let rect = source.extent
        var output = source
        if sharpness > 0 {
            output = output.clampedToExtent()
                .applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": sharpness]).cropped(to: rect)
        }
        if definition > 0 {
            output = output.clampedToExtent().applyingFilter(
                "CIUnsharpMask",
                parameters: [
                    "inputRadius": 2.5, "inputIntensity": definition,
                ]
            ).cropped(to: rect)
        }
        if exposure != 0 { output = output.applyingFilter("CIExposureAdjust", parameters: ["inputEV": exposure]) }
        if gamma != 1 { output = output.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / gamma]) }
        if saturation != 1 || contrast != 1 {
            output = output.applyingFilter(
                "CIColorControls", parameters: ["inputSaturation": saturation, "inputContrast": contrast])
        }
        if hue != 0 { output = output.applyingFilter("CIHueAdjust", parameters: ["inputAngle": hue * .pi / 180]) }
        if vibrance != 0 { output = output.applyingFilter("CIVibrance", parameters: ["inputAmount": vibrance]) }
        if shadow != 0 || highlight != 1 {
            output = output.clampedToExtent().applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    "inputShadowAmount": shadow, "inputHighlightAmount": highlight,
                ]
            ).cropped(to: rect)
        }
        output = style.apply(output, strength: strength)
        if let cube { output = cube.apply(output) }
        if transformed {
            if trapezoidX != 0 || trapezoidY != 0 {
                let x = trapezoidX * rect.width, y = trapezoidY * rect.height
                output = output.applyingFilter(
                    "CIPerspectiveTransform",
                    parameters: [
                        "inputTopLeft": CIVector(x: rect.minX + max(0, x), y: rect.maxY + min(0, y)),
                        "inputTopRight": CIVector(x: rect.maxX - max(0, x), y: rect.maxY - max(0, y)),
                        "inputBottomLeft": CIVector(x: rect.minX - min(0, x), y: rect.minY - min(0, y)),
                        "inputBottomRight": CIVector(x: rect.maxX + min(0, x), y: rect.minY + max(0, y)),
                    ])
            }
            output = output.transformed(by: geometry(in: rect)).composited(over: CIImage(color: .black)).cropped(
                to: rect)
        }
        let gain = min(edr, max(1, headroom))
        if gain > 1 { output = output.applyingFilter("CIExposureAdjust", parameters: ["inputEV": log2(gain)]) }
        if mix < 1 {
            output = source.applyingFilter(
                "CIDissolveTransition",
                parameters: [
                    "inputTargetImage": output, "inputTime": max(0, mix),
                ])
        }
        let area = region(in: rect)
        if area != rect {
            output = output.cropped(to: area).composited(over: source)
        }
        if strip {
            let step = (rect.width * 0.1).rounded()
            let y = rect.minY + (rect.height * 0.08).rounded()
            for index in 0..<8 {
                let part = CGRect(
                    x: rect.midX + CGFloat(index - 4) * step, y: y, width: step, height: rect.height * 0.1
                ).integral
                let white = CGFloat(gain) * (0.86 + CGFloat(index) * 0.02)
                let tile = CIImage(color: CIColor(red: white, green: white, blue: white)).cropped(to: part)
                output = tile.composited(over: output)
            }
        }
        return output.cropped(to: rect)
    }
}
