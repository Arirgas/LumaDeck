import CoreImage
import LumaLanguage
import XCTest
@testable import StudioKit

final class StudioKitTests: XCTestCase {
    func testLogicalDimensionsAndLocalizedRate() throws {
        let mode = try VirtualMode(width: "1920", height: "1080", refresh: "59,94", retina: true)
        XCTAssertEqual(mode.pixelSize, L10n.isEnglish ? "3840 × 2160 px" : "3840 × 2160 пикс.")
        XCTAssertEqual(mode.refresh, 59.94)
        XCTAssertNoThrow(try VirtualMode(width: "4320", height: "8192", refresh: "24", retina: false))
        XCTAssertNoThrow(try VirtualMode(width: "320", height: "320", refresh: "240", retina: true))
    }

    func testVirtualModeLimitsBeforeRegistration() {
        for value in ["-10", "", "1", "319", "4097", "327680000000000000000"] {
            XCTAssertThrowsError(try VirtualMode(width: value, height: "1080", refresh: "60", retina: true))
        }
        for hz in ["nan", "∞", "-10", "20", "241", "1e400"] {
            XCTAssertThrowsError(try VirtualMode(width: "1200", height: "800", refresh: hz, retina: false))
        }
        XCTAssertThrowsError(try VirtualMode(width: "4096", height: "4096", refresh: "30", retina: true))
    }

    func testVideoSizeKeepsAspectAndLimitsCapture() throws {
        let pip = try VideoSize(source: CGSize(width: 2160, height: 3840), pixelScale: 2, fullScreen: false)
        XCTAssertEqual(pip.width, 1080)
        XCTAssertEqual(pip.height, 1920)
        let full = try VideoSize(source: CGSize(width: 3840, height: 2160), pixelScale: 2, fullScreen: true)
        XCTAssertEqual(full.width, 3840)
        XCTAssertEqual(full.height, 2160)
        let small = try VideoSize(source: CGSize(width: 600, height: 400), pixelScale: 1, fullScreen: true)
        XCTAssertEqual(small.width, 600)
        XCTAssertEqual(small.height, 400)
        XCTAssertThrowsError(try VideoSize(source: .zero, pixelScale: 1, fullScreen: true))
    }

    private let cube = """
        # sRGB
        TITLE "Identity"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.0 0 0
        DOMAIN_MAX 1 1 1
        0 0 0
        1 0 0 # red
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """

    func testCubeDecodingAndChannelOrder() throws {
        let lut = try CubeLUT(name: "identity.cube", source: "\u{FEFF}" + cube)
        XCTAssertEqual(lut.dimension, 2)
        XCTAssertEqual(lut.data.count, 8 * 4 * MemoryLayout<Float>.size)
        let values = lut.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(Array(values.prefix(12)), [0, 0, 0, 1, 1, 0, 0, 1, 0, 1, 0, 1])
        XCTAssertEqual(Array(values.suffix(4)), [1, 1, 1, 1])
    }

    func testMalformedAndUnsupportedCubeFiles() {
        let broken = [
            "", "LUT_3D_SIZE 2", "LUT_3D_SIZE 123456789", "LUT_1D_SIZE 2\n0 0 0\n1 1 1",
            cube + "\n1 1 1", cube + "\nLUT_3D_SIZE 2",
            cube.replacingOccurrences(of: "1 0 1", with: "1 NaN 1"),
            cube.replacingOccurrences(of: "DOMAIN_MAX 1 1 1", with: "DOMAIN_MAX 255 255 255"),
        ]
        for source in broken { XCTAssertThrowsError(try CubeLUT(name: "x", source: source)) }
    }

    func testLiveEffectStackOnSyntheticPixels() throws {
        let left = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let right = CIImage(color: .green).cropped(to: CGRect(x: 8, y: 0, width: 8, height: 8))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var effects = VideoEffects()
        effects.mirrored = true
        effects.lut = try CubeLUT(name: "identity.cube", source: cube)
        effects.sharpen = 0.25
        let image = effects.apply(to: left.composited(over: right), colorSpace: space)
        XCTAssertEqual(image.extent.size, CGSize(width: 16, height: 8))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 3, y: 3, width: 1, height: 1),
            format: .RGBA8, colorSpace: space)
        XCTAssertLessThan(pixel[0], 5)
        XCTAssertGreaterThan(pixel[1], 250)
        XCTAssertEqual(pixel[3], 255)
        effects.turn = .right
        let rotated = effects.apply(to: image, colorSpace: space)
        XCTAssertEqual(rotated.extent.size, CGSize(width: 8, height: 16))
    }
}
