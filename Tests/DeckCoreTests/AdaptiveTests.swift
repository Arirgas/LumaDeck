import XCTest
@testable import DeckCore

final class AdaptiveTests: XCTestCase {
    let a = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let b = CGRect(x: -1512, y: 98, width: 1512, height: 982)
    func testRealSizesRemainAligned() throws {
        let r = Placement(target: "b", base: "a", side: .leading)
        var plan = try AdaptivePlan.positions(["a": a, "b": b], rules: [r], primary: "a")
        XCTAssertEqual(plan["b"]?.point, CGPoint(x: -1512, y: 49))
        plan = try AdaptivePlan.positions(
            ["a": CGRect(x: 0, y: 0, width: 3840, height: 2160), "b": b], rules: [r], primary: "b")
        XCTAssertEqual(plan["a"]?.point, CGPoint(x: 1512, y: -589))
    }
    func testChainOrientationAndMissingDevice() throws {
        let base = Placement(target: "b", base: "a", side: .leading)
        var custom = Placement(target: "b", base: "a", side: .bottom)
        custom.orientation = .portrait
        custom.edge = 1; custom.anchor = 1
        let child = Placement(target: "c", base: "b", side: .leading)
        let plan = try AdaptivePlan.positions(
            ["a": a, "b": CGRect(x: 0, y: 0, width: 700, height: 1280), "c": b], rules: [base, custom, child],
            primary: "a")
        XCTAssertEqual(plan["b"]?.point, CGPoint(x: 1220, y: 1080))
        XCTAssertEqual(plan["c"]?.point, CGPoint(x: -292, y: 1229))
        XCTAssertEqual(try AdaptivePlan.positions(["a": a], rules: [child], primary: "a").count, 1)
    }
    func testRejectCycleOverlapAndCornerOnly() {
        var x = Placement(target: "a", base: "b", side: .top)
        let y = Placement(target: "b", base: "a", side: .bottom)
        XCTAssertThrowsError(try AdaptivePlan.positions(["a": a, "b": b], rules: [x, y], primary: "a"))
        XCTAssertThrowsError(try AdaptivePlan.positions(["a": a, "b": b, "c": a], rules: [], primary: "a"))
        x.edge = 0; x.anchor = 1
        XCTAssertThrowsError(try AdaptivePlan.positions(["a": a, "b": b], rules: [x], primary: "a"))
    }
}
extension AdaptiveTests {
    func testModePairingRespectsRefreshAndRetina() {
        let hd = PixelSize(1920, 1080, 3840, 2160)
        let src = Mode(size: hd, hz: 120, systemID: 99)
        let old = Mode(size: PixelSize(1280, 720, 2560, 1440), hz: 60, systemID: 1)
        let a = Mode(size: hd, hz: 60, systemID: 2)
        let b = Mode(size: hd, hz: 120, systemID: 3)
        let c = Mode(size: PixelSize(1920, 1080, 1920, 1080), hz: 120, systemID: 4)
        func match(_ choices: [Mode], _ rate: Bool) -> Mode? {
            ModeMatching.synchronized(
                to: src, widthMM: 600, current: old, peerWidthMM: 400, among: choices, resolution: true, scale: true,
                frequency: rate)
        }
        XCTAssertEqual(match([c, old, a, b], true), b)
        XCTAssertEqual(match([c, old, a, b], false), a)
        XCTAssertNil(match([old, c, a], true))
        XCTAssertNil(match([old, c], false))
    }
}
extension AdaptiveTests {
    func testIndependentProtection() {
        let a = Mode(size: .init(1920, 1080, 3840, 2160), hz: 120, systemID: 1)
        let b = Mode(size: a.size, hz: 60, systemID: 2)
        let c = Mode(size: .init(1280, 720, 2560, 1440), hz: 60, systemID: 3)
        XCTAssertEqual(ModeMatching.protectedMode(b, size: nil, rate: 12000, choices: [a, b, c]), a)
        XCTAssertEqual(ModeMatching.protectedMode(c, size: a.size, rate: nil, choices: [a, b, c]), b)
        XCTAssertNil(ModeMatching.protectedMode(c, size: nil, rate: 12000, choices: [a, b, c]))
        XCTAssertNil(ModeMatching.protectedMode(b, size: nil, rate: 5994, choices: [a, b, c]))
    }
}
