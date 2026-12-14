import XCTest
@testable import LightKit

final class PanelControlsTests: XCTestCase {
    func testCombinedOutputUsesFloorAndNeverObscuresTheScreen() {
        let middle = CombinedBrightness(level: 0.3, minimum: 0.6)
        XCTAssertEqual(middle.hardware, 0.6)
        XCTAssertEqual(middle.opacity, 0.5, accuracy: 0.0001)
        XCTAssertEqual(CombinedBrightness(level: 0.3, minimum: 0.6, extra: 0.4).opacity, 0.7, accuracy: 0.0001)
        XCTAssertEqual(CombinedBrightness(level: 0.9, minimum: 0.6).opacity, 0)
        XCTAssertEqual(CombinedBrightness(level: 0, minimum: 1).opacity, 0.94)
        XCTAssertEqual(CombinedBrightness(level: .nan, minimum: .nan).hardware, 1)
    }
    func testApplePanelCannotBecomeAnExternalTarget() {
        let builtIn = PanelIdentity(builtin: true, vendor: 1552, model: 1, serial: 123)
        let props: [String: Any] = ["LegacyManufacturerID": UInt32(1552), "ProductID": UInt64(62892014646337)]
        XCTAssertTrue(builtIn.matches(external: false, integratedBacklight: true, product: props))
        XCTAssertFalse(builtIn.matches(external: true, integratedBacklight: true, product: props))
        XCTAssertFalse(builtIn.matches(external: false, integratedBacklight: false, product: props))
        let hdmi = PanelIdentity(builtin: false, vendor: 8355, model: 49, serial: 321)
        var product: [String: Any] = [
            "LegacyManufacturerID": UInt32(8355), "ProductID": UInt32(49), "SerialNumber": UInt32(321),
        ]
        XCTAssertTrue(hdmi.matches(external: true, integratedBacklight: false, product: product))
        product["SerialNumber"] = UInt32(123)
        XCTAssertFalse(hdmi.matches(external: true, integratedBacklight: false, product: product))
    }
    func testDirectRangeRequiresVerifiedLimitsAndExistingHeadroom() {
        func panel(_ cap: Double?, _ limit: Double? = 1600) -> PanelSnapshot {
            PanelSnapshot(registryID: 1, dithering: true, level: 200, cap: cap, physicalLimit: limit)
        }
        XCTAssertNil(panel(600).extendedRange(sdr: 600, hdr: 1600))
        XCTAssertNil(panel(nil).extendedRange(sdr: 600, hdr: 1600))
        XCTAssertNil(panel(1000, nil).extendedRange(sdr: 600, hdr: 1600))
        XCTAssertNil(panel(1200, 1000).extendedRange(sdr: 600, hdr: 1600))
        XCTAssertNil(panel(1000).extendedRange(sdr: 600, hdr: 2000))
        XCTAssertEqual(panel(850).extendedRange(sdr: 600, hdr: 1600), 600...850)
        XCTAssertEqual(panel(1600).extendedRange(sdr: 600, hdr: 1600), 600...1000)
    }
    func testRestoreRequiresBothNodeAndValue() {
        let lease = PanelLease(registryID: 5, original: true, applied: false)
        XCTAssertTrue(lease.owns(false, node: 5))
        XCTAssertFalse(lease.owns(true, node: 5))
        XCTAssertFalse(lease.owns(nil, node: 5))
        XCTAssertFalse(lease.owns(false, node: 6))
    }
}

extension PanelControlsTests {
    func testChannelGammaSurvivesProfilesWithoutChangingOtherChannels() throws {
        let baseline = RGBTransferTable(red: [0, 0.5, 1], green: [0, 0.5, 1], blue: [0, 0.5, 1])
        let oldData = try JSONEncoder().encode(LightSettings())
        XCTAssertFalse(String(decoding: oldData, as: UTF8.self).contains("channelGamma"))
        var state = try JSONDecoder().decode(LightSettings.self, from: oldData)
        state.blueGamma = 1.4
        let restored = try JSONDecoder().decode(LightSettings.self, from: JSONEncoder().encode(state))
        let result = baseline.adjusted(restored, headroom: 1)
        XCTAssertEqual(result.green, baseline.green)
        XCTAssertEqual(result.red, baseline.red)
        XCTAssertGreaterThan(result.blue[1], baseline.blue[1])
        XCTAssertEqual(restored.clearingColor().blueGamma, 1)
    }
}
