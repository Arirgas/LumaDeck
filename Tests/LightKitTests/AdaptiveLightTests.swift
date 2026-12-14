import Foundation
import XCTest
@testable import LightKit

/// No windows, permission prompts, live captures, defaults writes or hardware.
final class AdaptiveLightTests: XCTestCase {
    func testScreenshotHandoffAndImmediateOptOut() {
        var detection = ScreenshotDetection()
        detection.update(enabled: false, active: true, now: 1)
        XCTAssertFalse(detection.paused)
        detection.update(enabled: true, active: true, now: 2)
        XCTAssertTrue(detection.paused)
        detection.update(enabled: true, active: false, now: 2.1)
        XCTAssertTrue(detection.paused)
        detection.update(enabled: true, active: true, now: 2.2)
        detection.update(enabled: true, active: false, now: 2.4)
        XCTAssertTrue(detection.paused)
        detection.update(enabled: true, active: false, now: 2.6)
        XCTAssertFalse(detection.paused)
        detection.update(enabled: true, active: true, now: 3)
        detection.update(enabled: false, active: true, now: 3.01)
        XCTAssertFalse(detection.paused)
    }

    func testLuxDimmingAndMissingSensor() {
        let curve = RoomCurve(maximumDimming: 0.6, daytimeLux: 100)
        XCTAssertEqual(curve.dimming(lux: 0), 0.6)
        XCTAssertGreaterThan(curve.dimming(lux: 15), curve.dimming(lux: 30))
        XCTAssertEqual(curve.dimming(lux: 100), 0)
        XCTAssertEqual(curve.dimming(lux: 500), 0)
        XCTAssertEqual(curve.dimming(lux: nil), 0)
        XCTAssertEqual(curve.dimming(lux: .nan), 0)
        XCTAssertEqual(RoomCurve.combined(0.5, 0.6), 0.8, accuracy: 1e-8)
        XCTAssertEqual(RoomCurve.combined(0.9, 0.8), 0.94)
    }

    func testHDRTransitionOnlyRestoresOwnedSettingsOnce() {
        var hold = HDRColorHold()
        var values: [String: NSNumber] = ["tone": true, "night": true, "nightMode": 2]
        var changes = [String]()
        let apply: (String, Bool) -> Bool = { key, state in
            changes.append(key + (state ? "+" : "-"))
            return true
        }
        XCTAssertTrue(hold.change(true, values: values, apply: apply))
        XCTAssertTrue(hold.change(true, values: values, apply: apply))
        XCTAssertEqual(changes, ["tone-", "night-"])
        values["night"] = false
        values["tone"] = false
        hold.release("tone")
        XCTAssertTrue(hold.change(false, values: values, apply: apply))
        XCTAssertTrue(hold.change(false, values: values, apply: apply))
        XCTAssertEqual(changes, ["tone-", "night-", "night+"])
    }

    func testHDRExternalOverrideAndFailedWritesAreNotReplayed() {
        var hold = HDRColorHold()
        XCTAssertFalse(hold.change(true, values: ["night": true, "tone": true]) { key, _ in key != "night" })
        XCTAssertEqual(hold.owned, ["tone"])
        XCTAssertTrue(
            hold.change(false, values: ["night": false, "tone": true]) { _, _ in
                XCTFail("Unowned write"); return false
            })
        XCTAssertTrue(hold.owned.isEmpty)
    }

    func testWhiteReferenceUsesEightIncreasingLinearValues() {
        let sequence = ReferenceSteps.steps(1.7)
        XCTAssertEqual(sequence.count, 8)
        XCTAssertTrue(zip(sequence, sequence.dropFirst()).allSatisfy(<))
        XCTAssertEqual(sequence[7], 1.7, accuracy: 1e-8)
        XCTAssertEqual(ReferenceSteps.steps(.infinity)[7], 1, accuracy: 1e-8)
        XCTAssertEqual(ReferenceSteps.steps(5)[7], 2, accuracy: 1e-8)
    }

    func testPortablePresetIncludesCheckedLUTAndNoTestStrip() throws {
        var image = LiveImage()
        image.angle = 45
        image.mirrorX = true
        image.style = .book
        image.strip = true
        let tiny = "LUT_3D_SIZE 2\n" + String(repeating: "0 1 0\n", count: 8)
        image.cube = try LiveCube(DisplayLUT(name: "green.cube", source: tiny))
        let encoded = try JSONEncoder().encode(LivePreset(image))
        let restored = try LivePreset.decode(encoded)
        XCTAssertTrue(restored.mirrorX)
        XCTAssertEqual(restored.angle, 45)
        XCTAssertEqual(restored.style, .book)
        XCTAssertFalse(restored.strip)
        XCTAssertEqual(restored.cube?.data, image.cube?.data)
        let damaged = String(decoding: encoded, as: UTF8.self).replacingOccurrences(
            of: "\"size\":2", with: "\"size\":65")
        XCTAssertThrowsError(try LivePreset.decode(Data(damaged.utf8)))
        image.scale = 55
        XCTAssertThrowsError(try LivePreset.decode(JSONEncoder().encode(LivePreset(image))))
    }
}
