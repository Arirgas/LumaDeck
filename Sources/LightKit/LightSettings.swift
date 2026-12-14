import Foundation

/// Relative values for a single display. Temperature is an approximate white point in K.
/// A boost of 1 disables EDR. Brightness is the panel level or a software level.
public struct LightSettings: Codable, Equatable, Sendable {
    public var brightness = 1.0
    public var dimming = 0.0
    public var temperature = 6500.0
    public var tint = 0.0
    public var gamma = 1.0
    public var contrast = 1.0
    public var red = 1.0
    public var green = 1.0
    public var blue = 1.0
    // Optional so profiles saved before channel gamma was added still decode.
    private var channelGamma: SIMD3<Double>?
    private var channels: SIMD3<Double> {
        get { channelGamma ?? SIMD3(repeating: 1) }
        set { channelGamma = newValue == SIMD3(repeating: 1) ? nil : newValue }
    }
    public var redGamma: Double {
        get { channels.x }
        set { channels.x = newValue }
    }
    public var greenGamma: Double {
        get { channels.y }
        set { channels.y = newValue }
    }
    public var blueGamma: Double {
        get { channels.z }
        set { channels.z = newValue }
    }
    public var boost = 1.0

    public init() {}

    func bounded() -> Self {
        func limit(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        var result = self
        result.brightness = limit(brightness, 0...1, 1)
        result.dimming = limit(dimming, 0...0.9, 0)
        result.temperature = limit(temperature, 2500...9000, 6500)
        result.tint = limit(tint, -1...1, 0)
        result.gamma = limit(gamma, 0.6...1.8, 1)
        result.contrast = limit(contrast, 0.6...1.5, 1)
        result.red = limit(red, 0.5...1.25, 1)
        result.green = limit(green, 0.5...1.25, 1)
        result.blue = limit(blue, 0.5...1.25, 1)
        result.redGamma = limit(redGamma, 0.6...1.8, 1)
        result.greenGamma = limit(greenGamma, 0.6...1.8, 1)
        result.blueGamma = limit(blueGamma, 0.6...1.8, 1)
        result.boost = limit(boost, 1...2, 1)
        return result
    }

    var hasColor: Bool {
        temperature != 6500 || tint != 0 || gamma != 1 || contrast != 1 || red != 1 || green != 1 || blue != 1
            || channelGamma != nil
    }

    func clearingColor() -> Self {
        var result = Self()
        result.brightness = brightness
        result.dimming = dimming
        result.boost = boost
        return result
    }

    /// Keep a visible minimum even if a saved setup requests black twice.
    func shadeOpacity(hardware: Bool) -> Double {
        min(0.94, max(0, 1 - (hardware ? 1 : brightness) * (1 - dimming)))
    }

    /// An approximate sRGB white balance, relative to D65. It does not calibrate the panel.
    var gains: SIMD3<Double> {
        let stops: [(Double, SIMD3<Double>)] = [
            (2500, .init(1, 0.625, 0.282)),
            (3500, .init(1, 0.765, 0.553)),
            (4500, .init(1, 0.855, 0.735)),
            (5500, .init(1, 0.935, 0.882)),
            (6500, .init(1, 1, 1)),
            (7500, .init(0.906, 0.938, 1)),
            (9000, .init(0.828, 0.887, 1)),
        ]
        let kelvin = min(9000, max(2500, temperature))
        let upper = stops.firstIndex { $0.0 > kelvin } ?? stops.count - 1
        let a = stops[upper - 1], b = stops[upper]
        let mix = (kelvin - a.0) / (b.0 - a.0)
        let white = a.1 + (b.1 - a.1) * mix
        let magenta = 1 + min(tint, 0) * 0.28
        let greenGain = 1 - max(tint, 0) * 0.28
        return white * SIMD3(red * magenta, green * greenGain, blue * magenta)
    }
}

/// A snapshot of the device's three transfer curves, including the user's calibration.
struct RGBTransferTable: Equatable {
    let red: [Float]
    let green: [Float]
    let blue: [Float]

    var validBaseline: Bool {
        guard red.count >= 2, red.count == green.count, green.count == blue.count else { return false }
        return [red, green, blue].allSatisfy { samples in
            samples.allSatisfy { (0...1).contains($0) } && (samples.last ?? 0) >= 0.25
        }
    }

    func matches(_ other: Self, tolerance: Float = 0.0005) -> Bool {
        func same(_ lhs: [Float], _ rhs: [Float]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { abs($0 - $1) <= tolerance }
        }
        return same(red, other.red) && same(green, other.green) && same(blue, other.blue)
    }

    /// Always start from the captured transfer curve. No compounding across edits.
    func adjusted(_ settings: LightSettings, headroom: Double) -> Self {
        let s = settings.bounded()
        let gain = min(s.boost, headroom.isFinite ? max(1, headroom) : 1)
        let white = s.gains
        guard s.hasColor || gain > 1 else { return self }

        // EDR gain is a request in linear light. Convert to an approximate display-code
        // multiplier. Keep standard SDR tables in [0, 1] even with positive RGB gains.
        let edr = pow(gain, 1 / 2.2)
        let count = gain > 1 ? min(256, red.count) : red.count
        func transfer(_ original: [Float], channel: Double, gamma: Double) -> [Float] {
            (0..<count).map { index in
                let t = Double(index) / Double(count - 1)
                let value = pow(t, 1 / (s.gamma * gamma))
                let centered = (value - 0.5) * s.contrast + 0.5
                let address = min(1, max(0, centered)) * Double(original.count - 1)
                let lower = Int(address)
                let upper = min(original.count - 1, lower + 1)
                let fraction = address - Double(lower)
                let sample = Double(original[lower]) * (1 - fraction) + Double(original[upper]) * fraction
                return Float(min(1, max(0, sample * channel)) * edr)
            }
        }
        return Self(
            red: transfer(red, channel: white.x, gamma: s.redGamma),
            green: transfer(green, channel: white.y, gamma: s.greenGamma),
            blue: transfer(blue, channel: white.z, gamma: s.blueGamma)
        )
    }
}
