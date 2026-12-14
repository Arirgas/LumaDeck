import LumaLanguage
import CoreImage
import XCTest
@testable import LightKit

/// All frames are synthetic. No SCStream, NSWindow or display controller is constructed.
final class LiveImageTests: XCTestCase {
    let extent = CGRect(x: 0, y: 0, width: 80, height: 48)
    private lazy var context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private var frame: CIImage {
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(
            to: CGRect(x: 0, y: 0, width: 40, height: 48))
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: extent)
        return red.composited(over: blue)
    }
    private func render(_ image: CIImage) -> [UInt8] {
        let row = Int(extent.width) * 4
        var rgba = [UInt8](repeating: 0, count: row * Int(extent.height))
        context.render(
            image, toBitmap: &rgba, rowBytes: row, bounds: extent, format: .RGBA8, colorSpace: LiveImage.sRGB)
        return rgba
    }
    func testStyleTitlesPreserveExistingPresetValues() throws {
        let saved = Data(#""Рельеф""#.utf8)
        let style = try JSONDecoder().decode(LiveStyle.self, from: saved)
        XCTAssertEqual(style, .relief)
        XCTAssertEqual(style.title, L10n.text("Рельеф", "Emboss"))
        XCTAssertEqual(try JSONEncoder().encode(style), saved)
        XCTAssertEqual(Set(LiveStyle.allCases.map(\.title)).count, LiveStyle.allCases.count)
        for value in LiveStyle.allCases {
            XCTAssertEqual(value.title == value.rawValue, !L10n.isEnglish)
        }
    }

    func testStyleLibraryProducesOpaqueBoundedFrames() {
        for style in LiveStyle.allCases {
            var image = LiveImage()
            image.style = style
            let output = image.render(frame)
            XCTAssertEqual(output.extent, extent, style.rawValue)
            let samples = render(output)
            XCTAssertGreaterThan(samples[3], 240, style.rawValue)
            XCTAssertGreaterThan(samples[4 * 40 * 12 + 3], 240, style.rawValue)
        }
    }
    func testMirroringRegionsAndBlend() {
        var image = LiveImage()
        let input = render(frame)
        XCTAssertEqual(render(image.render(frame)), input)
        image.mirrorX = true
        let reversed = render(image.render(frame))
        XCTAssertEqual(reversed[2], 255)
        XCTAssertEqual(reversed[4 * 70], 255)
        image.width = 0.5
        let left = render(image.render(frame))
        XCTAssertEqual(left[2], 255)
        XCTAssertEqual(left[4 * 70 + 2], 255)
        image.mix = 0
        XCTAssertEqual(render(image.render(frame)), input)
        image.top = 1
        image.height = 0.5
        image.left = 1
        XCTAssertEqual(image.region(in: extent), CGRect(x: 40, y: 0, width: 40, height: 24))
    }
    func testCubeColorOrderAndGeometry() throws {
        let cube = try DisplayLUT(
            name: "test",
            source: """
                LUT_3D_SIZE 2
                0 0 0
                0 1 0
                1 0 0
                1 1 0
                0 0 1
                0 1 1
                1 0 1
                1 1 1
                """)
        var image = LiveImage()
        image.cube = LiveCube(cube)
        let swapped = render(image.render(frame))
        XCTAssertEqual(swapped[0], 0)
        XCTAssertEqual(swapped[1], 255)
        XCTAssertEqual(swapped[4 * 70 + 2], 255)
        image.angle = 27
        image.offsetY = 0.1
        image.trapezoidX = -0.15
        image.trapezoidY = 0.17
        image.sharpness = 0.6
        image.definition = 0.7
        image.highlight = 0.5
        image.vibrance = 0.7
        image.gamma = 1.4
        image.hue = 90
        image.strip = true
        let transformed = render(image.render(frame))
        XCTAssertNotEqual(transformed, swapped)
        XCTAssertEqual(transformed[3], 255)
    }
    func testEDRDoesNotExceedHeadroom() {
        var image = LiveImage()
        image.edr = 2
        let output = image.render(frame, headroom: 1.35)
        var sample = [Float](repeating: 0, count: 4)
        context.render(
            output, toBitmap: &sample, rowBytes: 16, bounds: CGRect(x: 4, y: 4, width: 1, height: 1), format: .RGBAf,
            colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        XCTAssertEqual(sample[0], 1.35, accuracy: 0.01)
    }
}

extension LiveImageTests {
    /// Match the exact pixel-buffer-to-drawable path with a four-pixel-wide
    /// synthetic frame and a private in-memory texture. No visible surface.
    func testMetalOutputOrientation() throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let queue = try XCTUnwrap(gpu.makeCommandQueue())
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let renderer = CIContext(mtlCommandQueue: queue)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 4, height: 4, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderWrite, .shaderRead]
        let texture = try XCTUnwrap(gpu.makeTexture(descriptor: descriptor))
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil, 4, 4, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let cv = try XCTUnwrap(buffer)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(cv, []), kCVReturnSuccess)
        let ptr = try XCTUnwrap(CVPixelBufferGetBaseAddress(cv))
        for y in 0..<4 {
            let row = ptr.advanced(by: y * CVPixelBufferGetBytesPerRow(cv)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<4 {
                row[x * 4 + 0] = y > 1 ? 255 : 0
                row[x * 4 + 1] = 0
                row[x * 4 + 2] = y > 1 ? 0 : 255
                row[x * 4 + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(cv, [])
        let output = LiveImage.forMetal(LiveImage().render(CIImage(cvPixelBuffer: cv)))
        renderer.render(output, to: texture, commandBuffer: command, bounds: output.extent, colorSpace: LiveImage.sRGB)
        command.commit()
        command.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: 64)
        texture.getBytes(&bytes, bytesPerRow: 16, from: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0)
        XCTAssertEqual(Array(bytes.prefix(4)), [255, 0, 0, 255])
        XCTAssertEqual(Array(bytes.suffix(4)), [0, 0, 255, 255])
    }
}
