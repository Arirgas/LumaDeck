import CoreImage
import ScreenCaptureKit
import XCTest
@testable import StudioKit

final class AdvancedStudioTests: XCTestCase {
    private func configured(_ name: String, width: Int = 1920) -> VirtualConfiguration {
        VirtualConfiguration(width: width, height: 1080, refresh: 59.94, retina: true, hdr: true, name: name)
    }

    func testStoredConfigurationRetainsIdentityAndOnlyExplicitAutostart() throws {
        var first = configured("  Монтаж ")
        XCTAssertFalse(first.autoConnect)
        XCTAssertEqual(first.name, "Монтаж")
        first.autoConnect = true
        let saved = [first, configured("Телесуфлёр")]
        let restored = VirtualCatalog.decode(try JSONEncoder().encode(saved))
        XCTAssertEqual(restored, saved)
        XCTAssertEqual(restored.filter(\.autoConnect), [first])
        XCTAssertEqual(restored.first?.serial, first.serial)
        XCTAssertNotEqual(first.serial, 0)
    }

    func testCatalogRejectsInvalidModesConflictsAndUntrustedEntries() throws {
        let first = configured("Рабочий")
        let invalid = configured("Слишком большой", width: 9999)
        let updated = try VirtualCatalog.replacing(first, in: [])
        XCTAssertThrowsError(try VirtualCatalog.replacing(configured("рабочий"), in: updated))
        XCTAssertThrowsError(try VirtualCatalog.replacing(configured(""), in: updated))
        XCTAssertThrowsError(try VirtualCatalog.replacing(configured("раз\nдва"), in: updated))
        XCTAssertThrowsError(try VirtualCatalog.replacing(invalid, in: updated))
        let encoded = try JSONEncoder().encode([invalid, first, first])
        XCTAssertEqual(VirtualCatalog.decode(encoded), [first])
        XCTAssertTrue(VirtualCatalog.decode(Data([0xff])).isEmpty)
        var changed = first
        changed.autoConnect = true
        XCTAssertEqual(try VirtualCatalog.replacing(changed, in: updated), [changed])
    }

    private func request(
        kind: CaptureKind = .display, target: UInt32 = 0, hdr: Bool = false,
        fps: Int = 60
    ) throws -> CaptureRequest {
        try CaptureRequest(
            kind: kind, display: 11, target: target, occupied: [12], fps: fps,
            cursor: true, hdr: hdr, effects: VideoEffects())
    }

    func testIndependentRequestsExcludeSelfMirroringAndBusyDestination() throws {
        XCTAssertThrowsError(try request(target: 11))
        XCTAssertThrowsError(try request(target: 12))
        XCTAssertThrowsError(try request(fps: -1))
        XCTAssertThrowsError(try request(fps: 201))
        let first = try request()
        let second = try request()
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(second.sourceID, 11)
        let group = try request(kind: .group, target: 11)
        XCTAssertNil(group.sourceID)
        XCTAssertTrue(group.kind.pickerModes.contains(.multipleWindows))
        XCTAssertFalse(group.kind.pickerModes.contains(.singleDisplay))
        XCTAssertTrue(CaptureKind.apps.pickerModes.contains(.multipleApplications))
        XCTAssertEqual(try request(kind: .window).kind.pickerModes, [.singleWindow])
    }

    func testStreamConfigurationHasNoAudioAndPreservesHDRPreset() throws {
        // Only configuration objects. No stream, recorder, picker or display is created.
        let size = try VideoSize(source: CGSize(width: 1280, height: 720), pixelScale: 1, fullScreen: true)
        XCTAssertEqual(try request(fps: 0).streamConfiguration(size: size).minimumFrameInterval, .zero)
        let sdr = try request(fps: 120).streamConfiguration(size: size)
        XCTAssertEqual(sdr.width, 1280)
        XCTAssertEqual(sdr.minimumFrameInterval.timescale, 120)
        XCTAssertFalse(sdr.capturesAudio)
        XCTAssertEqual(sdr.colorSpaceName, CGColorSpace.sRGB)
        XCTAssertEqual(sdr.pixelFormat, kCVPixelFormatType_32BGRA)
        if #available(macOS 15, *) {
            let hdr = try request(hdr: true).streamConfiguration(size: size)
            let preset = SCStreamConfiguration(preset: .captureHDRStreamCanonicalDisplay)
            XCTAssertEqual(hdr.captureDynamicRange, preset.captureDynamicRange)
            XCTAssertEqual(hdr.pixelFormat, preset.pixelFormat)
            XCTAssertEqual(hdr.colorSpaceName, preset.colorSpaceName)
            XCTAssertFalse(hdr.capturesAudio)
            XCTAssertFalse(hdr.captureMicrophone)
        }
    }

    func testGeometryPanCropStretchAndVerticalOrigin() {
        let source = CGRect(x: 0, y: 0, width: 200, height: 100)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        var effects = VideoEffects()
        let fit = effects.transform(source: source, bounds: bounds)
        XCTAssertEqual(source.applying(fit), CGRect(x: 0, y: 25, width: 100, height: 50))
        XCTAssertEqual(CGPoint(x: 0, y: 100).applying(fit), CGPoint(x: 0, y: 25))
        effects.fit = .fill
        effects.panX = 1
        XCTAssertEqual(
            source.applying(effects.transform(source: source, bounds: bounds)),
            CGRect(x: -100, y: 0, width: 200, height: 100))
        effects.fit = .stretch
        XCTAssertEqual(source.applying(effects.transform(source: source, bounds: bounds)), bounds)
        effects.zoom = 2
        effects.panY = -1
        XCTAssertEqual(
            source.applying(effects.transform(source: source, bounds: bounds)),
            CGRect(x: -100, y: 0, width: 200, height: 200))
    }

    func testCropAndMaskAreIndependentAndPixelAligned() throws {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 80)
        let crop = FrameMargins(top: 0.25, bottom: 0.125, left: 0.2, right: 0.1)
        XCTAssertEqual(crop.visible(in: rect), CGRect(x: 20, y: 10, width: 70, height: 50))
        let tiny = FrameMargins(top: 1, bottom: 1, left: 1, right: 1)
        XCTAssertEqual(tiny.visible(in: rect).size, CGSize(width: 1, height: 1))
        let source = CIImage(color: .red).cropped(to: rect)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var fx = VideoEffects()
        fx.crop = crop
        fx.mask = FrameMargins(top: 0.2, left: 0.5)
        fx.sharpen = 0.5
        let image = fx.apply(to: source, colorSpace: space)
        XCTAssertEqual(image.extent, CGRect(x: 0, y: 0, width: 70, height: 50))
        XCTAssertEqual(pixel(image, 15, 25), [0, 0, 0, 255])
        XCTAssertEqual(pixel(image, 60, 45), [0, 0, 0, 255])
        XCTAssertEqual(pixel(image, 60, 25), [255, 0, 0, 255])
    }

    private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> [UInt8] {
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var sample = [UInt8](repeating: 0, count: 4)
        context.render(
            image, toBitmap: &sample, rowBytes: 4,
            bounds: CGRect(x: x, y: y, width: 1, height: 1),
            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return sample
    }

    func testGridAndNearestNeighborOnSyntheticImage() {
        let left = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let right = CIImage(color: .green).cropped(to: CGRect(x: 1, y: 0, width: 1, height: 1))
        let source = left.composited(over: right)
        let bounds = CGRect(x: 0, y: 0, width: 12, height: 6)
        var fx = VideoEffects()
        fx.nearest = true
        let clean = fx.composite(source, in: bounds)
        XCTAssertEqual(pixel(clean, 5, 3), [255, 0, 0, 255])
        XCTAssertEqual(pixel(clean, 6, 3), [0, 255, 0, 255])
        fx.grid = .thirds
        let guided = fx.composite(source, in: bounds)
        XCTAssertGreaterThan(pixel(guided, 4, 3)[2], 100)
        XCTAssertEqual(pixel(guided, 5, 3), [255, 0, 0, 255])
    }

    func testExtendedRangePixelsSurviveTheFilterPipeline() throws {
        let rect = CGRect(x: 0, y: 0, width: 64, height: 32)
        let source = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: rect)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        var effects = VideoEffects()
        effects.flipVertical = true
        effects.exposure = 1
        effects.keystone = 0.3
        effects.gamma = 1.1
        effects.hue = 15
        effects.temperature = 5800
        let rendered = effects.apply(to: source, colorSpace: space)
        let context = CIContext(options: [.useSoftwareRenderer: true, .workingFormat: CIFormat.RGBAh])
        var sample = [Float](repeating: 0, count: 4)
        context.render(
            rendered, toBitmap: &sample, rowBytes: 16,
            bounds: CGRect(x: 32, y: 16, width: 1, height: 1),
            format: .RGBAf, colorSpace: space)
        XCTAssertTrue(sample.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(sample[0], 1)
        XCTAssertGreaterThan(sample[1], 1)
        XCTAssertEqual(sample[3], 1, accuracy: 0.01)
    }
}
