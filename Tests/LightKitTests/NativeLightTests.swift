import LumaLanguage
import Foundation
import XCTest
@testable import LightKit

final class NativeLightTests: XCTestCase {
    private let input = """
        TITLE "Channel permutation"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1
        0 0 0
        0 0 1
        1 0 0
        1 0 1
        0 1 0
        0 1 1
        1 1 0
        1 1 1
        """

    func testBrightnessLabelsUseRoundedUnits() {
        XCTAssertEqual(PanelMeter.brightnessLabel(1.05), L10n.text("1 нит", "1 nit"))
        XCTAssertEqual(PanelMeter.brightnessLabel(4.9), L10n.text("5 нит", "5 nits"))
    }

    func testNativeBrightnessScaleAndLockout() throws {
        let values: [String: NSNumber] = [
            "PresetHostMinSliderBrightness": 2, "PresetHostMaxSliderBrightness": 600,
            "PresetMaxSDRLuminance": 600, "linear": 0.25,
        ]
        let normal = try XCTUnwrap(PanelMeter(values))
        XCTAssertEqual(normal.level, 150)
        XCTAssertEqual(normal.linear(for: 1100), 1)
        XCTAssertEqual(normal.linear(for: 60), 0.1)
        XCTAssertEqual(try XCTUnwrap(normal.linear(for: 0)), 2.0 / 600.0, accuracy: 1e-6)
        XCTAssertNil(normal.linear(for: .nan))
        var locked = values
        locked["PresetHostDisableUserAdjustments"] = true
        XCTAssertNil(PanelMeter(locked))
        XCTAssertNil(PanelMeter([:]))
    }

    func testCubeChannelsAndInterpolation() throws {
        let cube = try DisplayLUT(name: "RGB.cube", source: input)
        let actual = cube.color(.init(0.35, 0.5, 0.8))
        XCTAssertEqual(actual.x, 0.5, accuracy: 1e-7)
        XCTAssertEqual(actual.y, 0.8, accuracy: 1e-7)
        XCTAssertEqual(actual.z, 0.35, accuracy: 1e-7)
        XCTAssertEqual(cube.color(.init(-1, 0, 2)), .init(0, 1, 0))
    }

    func testRejectsMalformedCube() {
        for sample in [
            "LUT_3D_SIZE 100000", input + "\n0 0 0",
            input.replacingOccurrences(of: "DOMAIN_MAX 1 1 1", with: "DOMAIN_MAX 1 0 1"),
            input.replacingOccurrences(of: "0 0 1", with: "0 nan 1"),
        ] {
            XCTAssertThrowsError(try DisplayLUT(name: "invalid.cube", source: sample))
        }
    }

    // Exercise Apple's real ColorSync conversion in memory, without assigning a profile.
    func testICCTransformInBothGamuts() throws {
        let cube = try DisplayLUT(name: "RGB.cube", source: input)
        for p3 in [false, true] {
            let grade = DesktopGrade(cube: cube, saturation: 0.9, hue: 15, shadows: 0.05, intensity: 0.8, p3: p3)
            let data = try ICCGenerator(grade: grade).validatedData()
            XCTAssertEqual(String(decoding: data[12..<24], as: UTF8.self), "mntrRGB XYZ ")
            XCTAssertEqual(String(decoding: data[36..<40], as: UTF8.self), "acsp")
        }
    }

    func testOnlyRestoreProfileIfStillOwned() {
        let directory = URL(fileURLWithPath: "/tmp/example")
        let record = ProfileRecord(identity: "test", slot: "HDMI HD", previous: "", token: UUID())
        XCTAssertEqual(record.decision(current: nil, directory: directory), .unavailable)
        XCTAssertEqual(record.decision(current: "different.icc", directory: directory), .unchanged)
        XCTAssertEqual(record.decision(current: record.file(in: directory).path, directory: directory), .restore)
    }
}
