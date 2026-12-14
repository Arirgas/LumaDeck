import XCTest
@testable import DeckCore

final class ModeMatchingTests: XCTestCase {
    let source = PixelSize(1600, 900, 3200, 1800)
    let target = PixelSize(2400, 1350, 4800, 2700)

    func testPhysicalScalingIgnoresDistortionAndLowDensity() {
        let sizes = [PixelSize(2390, 1200, 4780, 2400), PixelSize(2390, 1344, 2390, 1344), target, source]
        XCTAssertEqual(
            ModeMatching.similarSize(to: source, widthMM: 400, current: source, peerWidthMM: 598, among: sizes), target)
    }
    func testUnknownWidthIsNotAValidMeasurement() {
        for width in [0, -1, .nan, .infinity] {
            XCTAssertNil(
                ModeMatching.similarSize(to: source, widthMM: width, current: target, peerWidthMM: 400, among: [target])
            )
        }
    }
    func testChangingModeIdentifiersAreNotDrift() {
        let a = Mapping(key: "screen", mode: Mode(size: source, hz: 120, systemID: 1), origin: Position(.zero))
        var b = a
        b.mode = Mode(size: source, hz: 120, systemID: 2)
        XCTAssertTrue(ModeMatching.sameLayout([a], [b]))
        b.mode = Mode(size: source, hz: 60, systemID: 1)
        XCTAssertFalse(ModeMatching.sameLayout([a], [b]))
        XCTAssertFalse(ModeMatching.sameLayout([a, a], [b, b]))
    }
}
