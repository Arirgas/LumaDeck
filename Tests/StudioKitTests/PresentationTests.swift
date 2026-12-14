import CoreGraphics
import Foundation
import XCTest

@testable import StudioKit

final class PresentationTests: XCTestCase {
    let a = DisplayKey(identity: "A", label: "ТВ")
    let b = DisplayKey(identity: "B", label: "Монитор")
    let c = DisplayKey(identity: "C", label: "Проектор")

    func setup(_ rule: LinkRule = .present, _ mode: LinkPresentation = .stream) -> VirtualConfiguration {
        let link = DisplayLink(display: a, rule: rule, presentation: mode, matchAspect: false, alternatives: [b, c])
        var config = VirtualConfiguration(
            width: 1920, height: 1080, refresh: 60, retina: true, hdr: false, name: "Рабочий")
        config.options = VirtualOptions(link: link)
        return config
    }

    func testPrioritySkipsAbsentOrAmbiguousDisplays() throws {
        let link = try XCTUnwrap(setup().options?.link)
        let first = LinkTarget(id: 11, key: a, size: CGSize(width: 4000, height: 3000))
        let second = LinkTarget(id: 12, key: b, size: CGSize(width: 1600, height: 900))
        let third = LinkTarget(id: 13, key: c, size: CGSize(width: 1600, height: 900))
        XCTAssertEqual(link.target(in: [third, second, first])?.id, 11)
        XCTAssertEqual(link.target(in: [third, second])?.id, 12)
        XCTAssertEqual(link.target(in: [first, first, second])?.id, 12)
        XCTAssertNil(link.target(in: [first, first]))
        XCTAssertNil(link.target(in: []))
    }

    func testPresenceEdgesUseTheWholeGroup() {
        var state = AssociationState()
        let normal = setup()
        let inverse = setup(.absent, .desktop)
        let entries = [normal, inverse]
        _ = state.update(["M"], entries: entries)
        let arrived = state.update(["M", "B"], entries: entries)
        XCTAssertEqual(arrived.connect, [normal])
        XCTAssertEqual(arrived.disconnect, [inverse.id])
        for displaySet: Set<String> in [["M", "B", "A"], ["M", "A"], ["M", "C"]] {
            let swap = state.update(displaySet, entries: entries)
            XCTAssertTrue(swap.connect.isEmpty)
            XCTAssertTrue(swap.disconnect.isEmpty)
        }
        let gone = state.update(["M"], entries: entries)
        XCTAssertEqual(gone.connect, [inverse])
        XCTAssertEqual(gone.disconnect, [normal.id])
    }

    func testOlderLinkDefinitionsRemainReadable() throws {
        let old = DisplayLink(display: a, rule: .present, presentation: .mirror, matchAspect: true)
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("alternatives"))
        let decoded = try JSONDecoder().decode(DisplayLink.self, from: data)
        XCTAssertEqual(decoded.ordered, [a])
        XCTAssertNil(decoded.video)
        XCTAssertNil(decoded.protectMirror)
    }

    func testInvalidDisplayListAndVideoParametersAreRejected() throws {
        var duplicate = setup()
        duplicate.options?.link?.alternatives = [a]
        XCTAssertThrowsError(try duplicate.modes())
        var badRate = setup()
        badRate.options?.link?.video = LinkedVideo(fps: 201)
        XCTAssertThrowsError(try badRate.modes())
        var inverse = setup(.absent, .desktop)
        inverse.options?.link?.orientationOnly = true
        XCTAssertThrowsError(try inverse.modes())
        let restored = VirtualCatalog.decode(try JSONEncoder().encode([badRate, duplicate, inverse]))
        XCTAssertTrue(restored.isEmpty)
    }

    func testLinkedOrientationCanPreserveAspectWhileRotatingModes() throws {
        var config = setup()
        config.options?.link?.orientationOnly = true
        config.options?.sizes = [VirtualSize(width: 1366, height: 768)]
        let rotated = try config.modes(matching: CGSize(width: 1200, height: 1600))
        XCTAssertEqual(rotated.map(\.width), [1080, 768])
        XCTAssertEqual(rotated.map(\.height), [1920, 1366])
        XCTAssertEqual(try config.modes(matching: CGSize(width: 1024, height: 1024)).first?.width, 1920)
        XCTAssertEqual(VirtualCatalog.decode(try JSONEncoder().encode([config])), [config])
    }

    func testProtectedMirrorDoesNotReopenOnACancelledPreview() {
        var route = PresentationRoute(destination: 11)
        XCTAssertFalse(route.change(to: 11, mirrored: true, protect: true))
        XCTAssertTrue(route.change(to: 11, mirrored: false, protect: true))
        XCTAssertFalse(route.change(to: 11, mirrored: false, protect: true))
        XCTAssertFalse(route.change(to: 11, mirrored: true, protect: true))
        XCTAssertTrue(route.change(to: 11, mirrored: false, protect: true))
        XCTAssertTrue(route.change(to: 12, mirrored: false, protect: true))
        XCTAssertFalse(route.change(to: 12, mirrored: false, protect: true))
    }

    func testVideoPresentationOnlyChangesOnADifferentTarget() {
        var route = PresentationRoute(destination: 11)
        XCTAssertFalse(route.change(to: 11, mirrored: false, protect: false))
        XCTAssertTrue(route.change(to: 12, mirrored: false, protect: false))
        XCTAssertFalse(route.change(to: 12, mirrored: false, protect: false))
        XCTAssertFalse(route.change(to: nil, mirrored: false, protect: false))
        XCTAssertTrue(route.change(to: 12, mirrored: false, protect: false))
    }

    func testRecoveryIsLimitedPerStream() {
        var limiter = RecoveryWindow()
        let now = Date(), id = UUID()
        XCTAssertTrue(limiter.allow(id, now: now))
        XCTAssertFalse(limiter.allow(id, now: now.addingTimeInterval(6.99)))
        XCTAssertTrue(limiter.allow(UUID(), now: now.addingTimeInterval(6.99)))
        XCTAssertTrue(limiter.allow(id, now: now.addingTimeInterval(7)))
    }

    func testLinkedVideoCopiesEffectsOnlyAndNeverSilentlyDropsAMissingMask() throws {
        var effects = VideoEffects()
        effects.mask = FrameMargins(top: 0.1, left: 0.1)
        effects.mirrored = true
        let preset = StreamPreset(
            name: "Подготовка", kind: .display, sourceKey: "OTHER", destinationKey: "ANOTHER", position: nil,
            style: PanelStyle(), fps: 10, cursor: true, hdr: false, effects: effects)
        let video = LinkedVideo(fps: 120, quality: .native, cursor: false, hdr: true, effectPreset: preset.id)
        let id = UUID()
        func request(_ presets: [StreamPreset], occupied: Set<CGDirectDisplayID> = [], hdr: Bool = true) throws
            -> CaptureRequest
        {
            try video.request(
                source: 100, destination: 200, occupied: occupied, presets: presets, configurationID: id,
                supportsHDR: hdr)
        }
        let retained = try request([preset])
        XCTAssertEqual(retained.sourceID, 100)
        XCTAssertEqual(retained.targetID, 200)
        XCTAssertEqual(retained.linkID, id)
        XCTAssertNil(retained.presetID)
        XCTAssertEqual(retained.fps, 120)
        XCTAssertTrue(retained.hdr)
        XCTAssertFalse(retained.cursor)
        XCTAssertTrue(retained.effects.mirrored)
        XCTAssertEqual(retained.effects.mask, effects.mask)
        XCTAssertThrowsError(try request([]))
        XCTAssertThrowsError(try request([preset], occupied: [200]))
        XCTAssertThrowsError(try request([preset], hdr: false))
    }

    func testDraggingAnInteractiveCropRespectsRotationExistingCropAndLetterbox() throws {
        let source = CGSize(width: 400, height: 200)
        var effects = VideoEffects()
        let square = PointerGeometry(source: source, viewport: CGSize(width: 400, height: 400), effects: effects)
        let box = CGRect(x: 100, y: 150, width: 200, height: 100)
        XCTAssertEqual(square.selectedMargins(box), FrameMargins(top: 0.25, bottom: 0.25, left: 0.25, right: 0.25))
        XCTAssertNil(square.selectedMargins(CGRect(x: 0, y: 0, width: 400, height: 400)))
        XCTAssertNil(square.selectedMargins(CGRect(x: 5, y: 120, width: 1, height: 1)))
        effects.turn = .right
        let right = PointerGeometry(source: source, viewport: CGSize(width: 200, height: 400), effects: effects)
        XCTAssertEqual(
            right.selectedMargins(CGRect(x: 50, y: 0, width: 150, height: 200)), FrameMargins(bottom: 0.25, right: 0.5))
        effects.turn = .none
        effects.crop = FrameMargins(left: 0.5)
        let cropped = PointerGeometry(source: source, viewport: CGSize(width: 200, height: 200), effects: effects)
        XCTAssertEqual(
            cropped.selectedMargins(CGRect(x: 0, y: 100, width: 100, height: 100)),
            FrameMargins(top: 0.5, left: 0.5, right: 0.25))
    }

    func testStreamActionsPreserveMasksAndClampOpposingEdges() throws {
        var fx = VideoEffects()
        fx.mask = FrameMargins(top: 0.15)
        for action in [StreamAction.cropLeft, .cropRight, .cropTop, .cropBottom] {
            fx = try XCTUnwrap(action.applying(to: fx))
        }
        XCTAssertEqual(fx.crop, FrameMargins(top: 0.01, bottom: 0.01, left: 0.01, right: 0.01))
        for _ in 0..<120 { fx = try XCTUnwrap(StreamAction.cropLeft.applying(to: fx)) }
        XCTAssertEqual(fx.crop.left + fx.crop.right, 0.98, accuracy: 0.0001)
        fx = try XCTUnwrap(StreamAction.resetCrop.applying(to: fx))
        XCTAssertEqual(fx.crop, FrameMargins())
        XCTAssertEqual(fx.mask.top, 0.15)
        for _ in 0..<4 { fx = try XCTUnwrap(StreamAction.turn.applying(to: fx)) }
        XCTAssertEqual(fx.turn, .none)
        XCTAssertEqual(StreamAction.flipX.applying(to: fx)?.mirrored, true)
        XCTAssertEqual(StreamAction.flipY.applying(to: fx)?.flipVertical, true)
        XCTAssertNil(StreamAction(rawValue: "launch"))
        XCTAssertNil(StreamAction.pause.applying(to: fx))
        XCTAssertNil(StreamAction.fullScreen.applying(to: fx))
    }
}
