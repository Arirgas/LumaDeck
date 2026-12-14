import CoreGraphics
import Foundation
import simd

private struct ICCWriter {
    var bytes = [UInt8]()
    mutating func label(_ text: String) { bytes.append(contentsOf: text.utf8) }
    mutating func u16(_ n: Int) {
        bytes.append(UInt8(truncatingIfNeeded: n >> 8))
        bytes.append(UInt8(truncatingIfNeeded: n))
    }
    mutating func u32(_ n: Int) { u16(n >> 16); u16(n) }
    mutating func fixed(_ n: Double) { u32(Int((n * 65536).rounded())) }
    mutating func unit(_ n: Double) { u16(Int((min(1, max(0, n)) * 65535).rounded())) }
    mutating func pad() {
        while bytes.count % 4 != 0 { bytes.append(0) }
    }
}

/// ICC.1:2022, section 10.10. A display profile's B2A transform maps D50 XYZ
/// to the physical display. The A2B path describes the ungraded base gamut.
struct ICCGenerator {
    typealias RGB = SIMD3<Double>
    let grade: DesktopGrade
    private var matrix: simd_double3x3 {
        if grade.p3 {
            return simd_double3x3(rows: [
                RGB(0.515102, 0.291965, 0.157153), RGB(0.241182, 0.692236, 0.066581),
                RGB(-0.001049, 0.041882, 0.784378),
            ])
        }
        return simd_double3x3(rows: [
            RGB(0.436075, 0.385065, 0.143080), RGB(0.222505, 0.716879, 0.060617), RGB(0.013932, 0.097105, 0.714173),
        ])
    }

    private func text(_ string: String) -> [UInt8] {
        var w = ICCWriter()
        w.label("mluc"); w.u32(0); w.u32(1); w.u32(12)
        w.label("enUS"); w.u32(string.utf16.count * 2); w.u32(28)
        for word in string.utf16 { w.u16(Int(word)) }
        return w.bytes
    }

    private func whitePoint() -> [UInt8] {
        var w = ICCWriter()
        w.label("XYZ "); w.u32(0)
        for component in [0.9642, 1, 0.8249] { w.fixed(component) }
        return w.bytes
    }

    private func lut(destination: Bool) -> [UInt8] {
        let dimension = destination ? max(33, grade.cube?.dimension ?? 0) : 2
        let base = matrix
        let pcsScale = 65535.0 / 32768.0
        let pre = destination ? base.inverse * pcsScale : matrix_identity_double3x3
        var w = ICCWriter()
        w.bytes.reserveCapacity(dimension * dimension * dimension * 6 + 25000)
        w.label("mft2"); w.u32(0)
        w.bytes.append(contentsOf: [3, 3, UInt8(dimension), 0])
        for row in 0...2 { for col in 0...2 { w.fixed(pre[col][row]) } }
        let count = 4096
        w.u16(count); w.u16(2)
        for _ in 0...2 {
            for i in 0..<count {
                let t = Double(i) / Double(count - 1)
                if destination {
                    w.unit(t <= 0.0031308 ? 12.92 * t : 1.055 * pow(t, 1 / 2.4) - 0.055)
                } else {
                    w.unit(t <= 0.04045 ? t / 12.92 : pow((t + 0.055) / 1.055, 2.4))
                }
            }
        }
        for r in 0..<dimension {
            for g in 0..<dimension {
                for b in 0..<dimension {
                    let source = RGB(Double(r), Double(g), Double(b)) / Double(dimension - 1)
                    let value = destination ? grade.transform(source) : (base * source) / pcsScale
                    w.unit(value.x); w.unit(value.y); w.unit(value.z)
                }
            }
        }
        for _ in 0...2 { w.u16(0); w.u16(65535) }
        return w.bytes
    }

    func data() -> Data {
        let tags: [([String], [UInt8])] = [
            (["desc"], text("LumaDeck · " + (grade.cube?.name ?? "SDR"))),
            (["cprt"], text("LumaDeck")),
            (["wtpt"], whitePoint()),
            (["A2B0", "A2B1", "A2B2"], lut(destination: false)),
            (["B2A0", "B2A1", "B2A2"], lut(destination: true)),
        ]
        let numTags = tags.reduce(0) { $0 + $1.0.count }
        let first = 132 + numTags * 12
        var payload = ICCWriter(), directory = ICCWriter()
        directory.u32(numTags)
        for (names, data) in tags {
            for name in names {
                directory.label(name)
                directory.u32(first + payload.bytes.count)
                directory.u32(data.count)
            }
            payload.bytes.append(contentsOf: data)
            payload.pad()
        }
        var header = ICCWriter()
        header.u32(first + payload.bytes.count)
        header.u32(0); header.u32(0x04300000)
        header.label("mntrRGB XYZ ")
        let date = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: Date())
        for component in [date.year, date.month, date.day, date.hour, date.minute, date.second] {
            header.u16(component ?? 0)
        }
        header.label("acspAPPL")
        for _ in 0..<5 { header.u32(0) }
        header.u32(1)
        for component in [0.9642, 1, 0.8249] { header.fixed(component) }
        header.bytes.append(contentsOf: repeatElement(0, count: 128 - header.bytes.count))
        return Data(header.bytes + directory.bytes + payload.bytes)
    }

    /// Check real ColorSync conversion instead of trusting a tag parser.
    func validatedData() throws -> Data {
        let profile = data()
        guard let space = CGColorSpace(iccData: profile as CFData),
            let source = CGColorSpace(name: grade.p3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB),
            space.model == .rgb
        else { throw GradeError.invalidProfile }
        for vector in [RGB(0.24, 0.48, 0.68), RGB(0.8, 0.35, 0.22), RGB(0.4, 0.7, 0.2), RGB(repeating: 0.5)] {
            let values = [CGFloat(vector.x), CGFloat(vector.y), CGFloat(vector.z), 1]
            guard let sample = CGColor(colorSpace: source, components: values),
                let converted = sample.converted(to: space, intent: .relativeColorimetric, options: nil),
                let color = converted.components, color.count == 4
            else { throw GradeError.invalidProfile }
            let actual = RGB(color[0], color[1], color[2])
            guard simd_length(actual - grade.transform(vector)) < 0.08 else { throw GradeError.invalidProfile }
        }
        return profile
    }
}
