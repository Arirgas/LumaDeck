import CoreImage

enum VideoFilter: String, CaseIterable, Codable {
    case brightness = "Яркость", highlights = "Светлые области", shadows = "Тени"
    case vibrance = "Красочность", sepia = "Сепия", posterize = "Постеризация"
    case vignette = "Виньетка", pixel = "Мозаика", crystal = "Кристаллы", hexagon = "Соты"
    case pointillize = "Пуантилизм", edges = "Контуры", stencil = "Трафарет"
    case cmyk = "Растр CMYK", dots = "Точечный растр", hatch = "Штриховка", lines = "Линии"
    case noise = "Шумоподавление", blur = "Размытие", motion = "Движение", unsharp = "Контурная резкость"
    case bloom = "Свечение", gloom = "Тёмное свечение"
    case invert = "Инверсия", mono = "Монохром", thermal = "Тепловизор", xray = "Рентген"
    case median = "Медианный фильтр", comic = "Комикс", noir = "Нуар", chrome = "Хром"
    case instant = "Моментальный снимок", fade = "Выцветание", transfer = "Перенос", process = "Проявка"

    var adjustable: Bool {
        switch self {
        case .invert, .mono, .thermal, .xray, .median, .comic, .noir, .chrome, .instant, .fade, .transfer, .process:
            return false
        default: return true
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .brightness, .vibrance: return -1...1
        default: return 0...1
        }
    }

    func apply(_ value: Double, to image: CIImage) -> CIImage {
        let parameter: (String, String?, Double)
        switch self {
        case .brightness: parameter = ("CIColorControls", kCIInputBrightnessKey, value)
        case .highlights: parameter = ("CIHighlightShadowAdjust", "inputHighlightAmount", 1 - value)
        case .shadows: parameter = ("CIHighlightShadowAdjust", "inputShadowAmount", value)
        case .vibrance: parameter = ("CIVibrance", "inputAmount", value)
        case .sepia: parameter = ("CISepiaTone", kCIInputIntensityKey, value)
        case .posterize: parameter = ("CIColorPosterize", "inputLevels", max(2, 64 - value * 62))
        case .vignette: parameter = ("CIVignette", kCIInputIntensityKey, value * 2)
        case .pixel: parameter = ("CIPixellate", kCIInputScaleKey, max(1, value * 100))
        case .crystal: parameter = ("CICrystallize", kCIInputRadiusKey, max(1, value * 50))
        case .hexagon: parameter = ("CIHexagonalPixellate", kCIInputScaleKey, max(1, value * 100))
        case .pointillize: parameter = ("CIPointillize", kCIInputRadiusKey, max(1, value * 50))
        case .edges: parameter = ("CIEdges", kCIInputIntensityKey, value * 20)
        case .stencil: parameter = ("CIEdgeWork", kCIInputRadiusKey, value * 10)
        case .cmyk: parameter = ("CICMYKHalftone", kCIInputWidthKey, max(1, value * 64))
        case .dots: parameter = ("CIDotScreen", kCIInputWidthKey, max(1, value * 64))
        case .hatch: parameter = ("CIHatchedScreen", kCIInputWidthKey, max(1, value * 64))
        case .lines: parameter = ("CILineScreen", kCIInputWidthKey, max(1, value * 64))
        case .noise: parameter = ("CINoiseReduction", "inputNoiseLevel", value * 0.1)
        case .blur: parameter = ("CIGaussianBlur", kCIInputRadiusKey, value * 64)
        case .motion: parameter = ("CIMotionBlur", kCIInputRadiusKey, value * 64)
        case .unsharp: parameter = ("CIUnsharpMask", kCIInputRadiusKey, value * 25)
        case .bloom: parameter = ("CIBloom", kCIInputIntensityKey, value * 2)
        case .gloom: parameter = ("CIGloom", kCIInputIntensityKey, value * 2)
        case .invert: parameter = ("CIColorInvert", nil, 0)
        case .mono: parameter = ("CIPhotoEffectMono", nil, 0)
        case .thermal: parameter = ("CIThermal", nil, 0)
        case .xray: parameter = ("CIXRay", nil, 0)
        case .median: parameter = ("CIMedianFilter", nil, 0)
        case .comic: parameter = ("CIComicEffect", nil, 0)
        case .noir: parameter = ("CIPhotoEffectNoir", nil, 0)
        case .chrome: parameter = ("CIPhotoEffectChrome", nil, 0)
        case .instant: parameter = ("CIPhotoEffectInstant", nil, 0)
        case .fade: parameter = ("CIPhotoEffectFade", nil, 0)
        case .transfer: parameter = ("CIPhotoEffectTransfer", nil, 0)
        case .process: parameter = ("CIPhotoEffectProcess", nil, 0)
        }
        guard let filter = CIFilter(name: parameter.0) else { return image }
        if let key = parameter.1 {
            guard filter.inputKeys.contains(key) else { return image }
            filter.setValue(parameter.2, forKey: key)
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }
}

struct FilterStep: Codable, Identifiable {
    let id: UUID
    let filter: VideoFilter
    var intensity: Double
    var enabled: Bool

    init(_ filter: VideoFilter) {
        id = UUID()
        self.filter = filter
        intensity = 0.25
        enabled = true
    }
}

enum VideoBlend: String, CaseIterable, Codable {
    case off = "Без наложения", original = "Исходное изображение"
    case multiply = "Умножение", screen = "Экран", overlay = "Перекрытие", difference = "Разница"
    case exclusion = "Исключение", hard = "Жёсткий свет", soft = "Мягкий свет", hue = "Оттенок"
    case color = "Цвет", saturation = "Насыщенность", luminosity = "Светимость"
    case darken = "Затемнение", lighten = "Осветление"

    func applied(to image: CIImage, original: CIImage, intensity: Double) -> CIImage {
        let name: String
        switch self {
        case .off: return image
        case .original: name = ""
        case .multiply: name = "CIMultiplyBlendMode"
        case .screen: name = "CIScreenBlendMode"
        case .overlay: name = "CIOverlayBlendMode"
        case .difference: name = "CIDifferenceBlendMode"
        case .exclusion: name = "CIExclusionBlendMode"
        case .hard: name = "CIHardLightBlendMode"
        case .soft: name = "CISoftLightBlendMode"
        case .hue: name = "CIHueBlendMode"
        case .color: name = "CIColorBlendMode"
        case .saturation: name = "CISaturationBlendMode"
        case .luminosity: name = "CILuminosityBlendMode"
        case .darken: name = "CIDarkenBlendMode"
        case .lighten: name = "CILightenBlendMode"
        }
        let mixed =
            self == .original
            ? original : image.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: original])
        return image.applyingFilter(
            "CIDissolveTransition", parameters: [kCIInputTargetImageKey: mixed, kCIInputTimeKey: intensity]
        )
        .cropped(to: image.extent)
    }
}
