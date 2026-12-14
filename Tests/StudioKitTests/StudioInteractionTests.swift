import CoreImage
import XCTest

@testable import StudioKit

final class StudioInteractionTests: XCTestCase {
    let source = CGSize(width: 200, height: 100)
    let target = CGRect(x: -500, y: 80, width: 200, height: 100)

    func testPointerCoordinatesInLetterboxAndRotatedPreview() throws {
        var fx = VideoEffects()
        let square = CGSize(width: 400, height: 400)
        let preview = PointerGeometry(source: source, viewport: square, effects: fx)
        let origin = CGPoint(x: -450, y: 105)
        XCTAssertEqual(preview.point(CGPoint(x: 100, y: 150), in: target), origin)
        XCTAssertEqual(preview.point(CGPoint(x: 0, y: 100), in: target), target.origin)
        XCTAssertNil(preview.point(CGPoint(x: 100, y: 50), in: target))
        XCTAssertNil(preview.point(CGPoint(x: 100, y: 350), in: target))
        XCTAssertNil(preview.point(CGPoint(x: 400, y: 200), in: target))
        for (turn, x, y) in [(VideoTurn.none, 50, 25), (.left, 25, 150), (.inverted, 150, 75), (.right, 75, 50)] {
            fx.turn = turn
            let viewport = turn.swapsAxes ? CGSize(width: 100, height: 200) : source
            for reflected in [false, true] {
                fx.flipVertical = reflected
                fx.mirrored = reflected
                let flipped = PointerGeometry(source: source, viewport: viewport, effects: fx)
                let point = CGPoint(
                    x: reflected ? Int(viewport.width) - x : x, y: reflected ? Int(viewport.height) - y : y)
                XCTAssertEqual(flipped.point(point, in: target), origin)
            }
        }
    }

    func testPointerRespectsMasksCropZoomAndProjectiveTransform() throws {
        var fx = VideoEffects()
        fx.keystone = 0.5
        var viewport = PointerGeometry(source: source, viewport: source, effects: fx)
        XCTAssertNil(viewport.point(CGPoint(x: 20, y: 10), in: target))
        let center = try XCTUnwrap(viewport.point(CGPoint(x: 100, y: 50), in: target))
        XCTAssertEqual(center.x, -400, accuracy: 0.01)
        XCTAssertEqual(center.y, 80 + 200.0 / 3, accuracy: 0.01)
        fx.keystone = 0
        fx.crop = FrameMargins(top: 0.2, left: 0.2)
        fx.mask = FrameMargins(left: 0.25)
        viewport = PointerGeometry(source: source, viewport: source, effects: fx)
        XCTAssertNil(viewport.point(CGPoint(x: 20, y: 60), in: target))
        XCTAssertEqual(viewport.point(CGPoint(x: 100, y: 50), in: target), CGPoint(x: -380, y: 140))
        fx.mask = FrameMargins()
        fx.zoom = 2
        fx.panX = 1
        viewport = PointerGeometry(source: source, viewport: source, effects: fx)
        XCTAssertEqual(viewport.point(CGPoint(x: 100, y: 50), in: target), CGPoint(x: -340, y: 140))
        // An independently resized source may add a second letterbox.
        let geometry = PointerGeometry(source: source, viewport: source, effects: VideoEffects())
        let tall = CGRect(x: 0, y: 0, width: 50, height: 100)
        XCTAssertNil(geometry.point(CGPoint(x: 10, y: 50), in: tall))
        XCTAssertEqual(geometry.point(CGPoint(x: 100, y: 50), in: tall), CGPoint(x: 25, y: 50))
    }

    func testCursorHighlightRoundTripsWithTheInteractiveProjection() throws {
        for turn in VideoTurn.allCases {
            for keystone in [-0.5, 0, 0.65] {
                var fx = VideoEffects()
                fx.turn = turn
                fx.keystone = keystone
                fx.crop = FrameMargins(top: 0.1, left: 0.15)
                fx.mask = FrameMargins(right: 0.20)
                fx.zoom = 1.1
                fx.mirrored = true
                fx.flipVertical = true
                let view = PointerGeometry(source: source, viewport: CGSize(width: 400, height: 400), effects: fx)
                let sample = CGPoint(x: -410, y: 118)
                let pixel = try XCTUnwrap(view.pixel(for: sample, in: target))
                let restored = try XCTUnwrap(view.point(pixel, in: target))
                XCTAssertEqual(restored.x, sample.x, accuracy: 0.0001)
                XCTAssertEqual(restored.y, sample.y, accuracy: 0.0001)
                XCTAssertNil(view.pixel(for: CGPoint(x: -305, y: 120), in: target))
                XCTAssertNil(view.pixel(for: CGPoint(x: -490, y: 120), in: target))
            }
        }
    }
    func testOnlyExplicitDisplayPresetsStartOnCompleteReconnect() throws {
        let template = StreamPreset(
            name: "A", kind: .display, sourceKey: "source", destinationKey: "dest", position: nil,
            style: PanelStyle(), fps: 60, cursor: true, hdr: false, effects: VideoEffects())
        var active = template
        active.automatic = true
        var state = StreamTrigger()
        let connected = ["source", "dest"]
        XCTAssertTrue(state.update([template], identities: connected).isEmpty)
        XCTAssertTrue(state.update([active], identities: ["source"]).isEmpty)
        XCTAssertTrue(state.update([active], identities: connected + ["source"]).isEmpty)
        XCTAssertEqual(state.update([active], identities: connected), [active.id])
        XCTAssertTrue(state.update([active], identities: connected).isEmpty)
        XCTAssertTrue(state.update([active], identities: []).isEmpty)
        XCTAssertEqual(state.update([active], identities: connected), [active.id])
        let source = CGSize(width: 6000, height: 3000)
        let hi = try VideoSize(source: source, pixelScale: 1, fullScreen: false, detail: .native)
        XCTAssertEqual(hi.width, 6000)
        XCTAssertEqual(hi.height, 3000)
        let small = try VideoSize(source: source, pixelScale: 1, fullScreen: true, detail: .compact)
        XCTAssertEqual(small.width, 1280)
        XCTAssertEqual(small.height, 640)
    }

    func testAllAdditionalFiltersAndBlendsRenderSyntheticPixels() throws {
        let bounds = CGRect(x: 0, y: 0, width: 96, height: 96)
        let original = CIImage(color: CIColor(red: 0.06, green: 0.64, blue: 0.30)).cropped(to: bounds)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        func check(_ image: CIImage, _ name: String) {
            XCTAssertEqual(image.extent, bounds, name)
            var pixel = [Float](repeating: .nan, count: 4)
            context.render(
                image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 45, y: 45, width: 1, height: 1),
                format: .RGBAf, colorSpace: space)
            XCTAssertTrue(pixel.allSatisfy(\.isFinite), name)
        }
        for item in VideoFilter.allCases { check(item.apply(0.35, to: original), item.rawValue) }
        let negative = VideoFilter.invert.apply(0, to: original)
        for blend in VideoBlend.allCases {
            check(blend.applied(to: negative, original: original, intensity: 0.4), blend.rawValue)
        }
    }

    func testStreamTemplatesPersistFiltersAndWindowGeometry() throws {
        let area = CGRect(x: -1000, y: 0, width: 1000, height: 500)
        let relative = RelativeWindowFrame(
            identity: "A", window: CGRect(x: -500, y: 100, width: 750, height: 100), visible: area)
        XCTAssertEqual(
            relative.resolved(on: CGRect(x: 0, y: 0, width: 2000, height: 1000)),
            CGRect(x: 500, y: 200, width: 1500, height: 200))
        var fx = VideoEffects()
        fx.chain = [FilterStep(.vignette), FilterStep(.blur)]
        fx.blend = .multiply
        fx.mirrored = true
        var style = PanelStyle()
        style.snap = true
        func item(_ effects: VideoEffects) -> StreamPreset {
            StreamPreset(
                name: "Сцена", kind: .display, sourceKey: "SOURCE", destinationKey: nil, position: relative,
                style: style, fps: 0, cursor: true, hdr: false, effects: effects)
        }
        let original = item(fx)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try StreamStorage.save([original], to: file)
        let decoded = try XCTUnwrap(StreamStorage.read(from: file).first)
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.position?.identity, "A")
        XCTAssertTrue(decoded.style.snap)
        XCTAssertTrue(decoded.effects.mirrored)
        XCTAssertEqual(decoded.effects.blend, .multiply)
        XCTAssertEqual(decoded.effects.chain.map(\.filter), [.vignette, .blur])
        fx.panX = .nan
        XCTAssertThrowsError(try StreamStorage.save([item(fx)], to: file))
        XCTAssertEqual(StreamStorage.read(from: file).count, 1)
    }

    private func linked(rule: LinkRule = .present, match: Bool = true) -> VirtualConfiguration {
        var config = VirtualConfiguration(
            width: 1920, height: 1080, refresh: 60, retina: true, hdr: false, name: "Test")
        let key = DisplayKey(identity: "A", label: "ТВ")
        config.options = VirtualOptions(
            link: DisplayLink(display: key, rule: rule, presentation: .desktop, matchAspect: match))
        return config
    }

    func testVirtualModesAreDeduplicatedAndFitConnectedAspect() throws {
        var config = linked()
        config.options?.sizes = try VirtualSize.parse("1920x1080; 1280 × 720,1280х720")
        config.options?.rates = try VirtualOptions.rates(from: "60; 59,94; 120 60")
        let list = try config.modes(matching: CGSize(width: 900, height: 1600))
        XCTAssertEqual(list.count, 6)
        XCTAssertEqual(list.first?.width, 1080)
        XCTAssertEqual(list.last?.height, 1280)
        XCTAssertEqual(list.map(\.refresh), [60, 59.94, 120, 60, 59.94, 120])
        let data = try JSONEncoder().encode([config])
        XCTAssertEqual(VirtualCatalog.decode(data), [config])
        XCTAssertThrowsError(try VirtualSize.parse("1280/720"))
        XCTAssertThrowsError(try VirtualOptions.rates(from: "59.94 250"))
        config.options?.sizes = [VirtualSize(width: 4096, height: 1200), VirtualSize(width: 1200, height: 4096)]
        XCTAssertThrowsError(try config.modes())
        config.options?.sizes = []
        config.options?.rates = (61...160).map(Double.init)
        XCTAssertThrowsError(try config.modes())
        XCTAssertThrowsError(try linked(rule: .absent).modes())
    }

    func testAssociationRequiresDistinctEdgesAndLimitsRepeatedCreation() {
        let item = linked(), reverse = linked(rule: .absent, match: false), manual = linked(rule: .manual)
        let entries = [item, reverse, manual]
        var state = AssociationState()
        let now = Date()
        XCTAssertTrue(state.update(["M"], entries: entries, now: now).connect.isEmpty)
        for _ in 0..<3 {
            let detected = state.update(["A", "M"], entries: entries, now: now)
            XCTAssertEqual(detected.connect, [item])
            XCTAssertEqual(detected.disconnect, [reverse.id])
            XCTAssertTrue(state.update(["M", "A"], entries: entries, now: now).connect.isEmpty)
            let gone = state.update(["M"], entries: entries, now: now)
            XCTAssertEqual(gone.connect, [reverse])
            XCTAssertEqual(gone.disconnect, [item.id])
        }
        XCTAssertTrue(state.update(["A", "M"], entries: entries, now: now).connect.isEmpty)
        _ = state.update(["M"], entries: entries, now: now)
        XCTAssertEqual(state.update(["M", "A"], entries: entries, now: now.addingTimeInterval(16)).connect, [item])
    }
}
