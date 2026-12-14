import XCTest
@testable import DeckCore

final class GroupMatchTests: XCTestCase {
    func testDeltaAndRange() {
        XCTAssertEqual(ValueLink.delta.matched(from: 40, to: 50, range: 0...100, current: 120, limits: 0...200), 140)
        XCTAssertEqual(
            ValueLink.delta.matched(from: 40, to: 50, range: 0...100, current: 120, limits: 0...200, normalized: false),
            130)
        XCTAssertEqual(ValueLink.level.matched(from: 40, to: 50, range: 0...100, current: 120, limits: 10...210), 110)
        XCTAssertEqual(ValueLink.delta.matched(from: 40, to: 70, range: 0...100, current: 180, limits: 0...200), 200)
        XCTAssertEqual(ValueLink.separate.matched(from: 40, to: 70, range: 0...100, current: 120, limits: 0...200), 120)
    }
    func testRolesAndHardwareDefault() {
        var plan = SyncPlan()
        plan.sources = ["tv"]; plan.receivers = ["desk"]
        XCTAssertFalse(plan.receives("tv", from: "desk")); XCTAssertTrue(plan.receives("desk", from: "tv"))
        XCTAssertFalse(plan.receives("other", from: "tv"))
        XCTAssertEqual(plan.behavior("brightness", hardware: true), .separate)
        XCTAssertEqual(plan.behavior("contrast"), .level)
    }
    func testToleranceChecksBothDimensionsAndConflict() {
        let size = PixelSize(1600, 900, 3200, 1800)
        let a = Mode(size: size, hz: 120, systemID: 1)
        let b = Mode(size: size, hz: 60, systemID: 2)
        XCTAssertEqual(ModeMatching.consensus([a, a]), a)
        XCTAssertNil(ModeMatching.consensus([a, b]))
        XCTAssertTrue(
            ModeMatching.accepts(
                candidate: size, reference: size, referenceMM: CGSize(width: 400, height: 225),
                peerMM: CGSize(width: 400, height: 225), tolerance: 0))
        XCTAssertFalse(
            ModeMatching.accepts(
                candidate: size, reference: size, referenceMM: CGSize(width: 400, height: 225),
                peerMM: CGSize(width: 400, height: 280), tolerance: 10))
    }
}

extension GroupMatchTests {
    func testConnectionsAreScopedToOneGroupAndDoNotSwapModes() {
        var plan = SyncPlan()
        plan.monitorModes = true
        plan.matchOnConnect = true
        XCTAssertFalse(plan.sendsMode(from: "a", to: "b", existing: ["a", "b"], changed: []))
        XCTAssertTrue(plan.sendsMode(from: "a", to: "b", existing: ["a"], changed: []))
        XCTAssertFalse(plan.sendsMode(from: "b", to: "a", existing: ["a"], changed: []))
        XCTAssertFalse(plan.sendsMode(from: "a", to: "b", existing: [], changed: []))
        plan.sources = ["b"]
        plan.receivers = ["a"]
        XCTAssertTrue(plan.sendsMode(from: "b", to: "a", existing: ["a"], changed: []))
        XCTAssertFalse(plan.sendsMode(from: "a", to: "b", existing: ["a"], changed: []))
        plan.matchOnConnect = false
        XCTAssertFalse(plan.sendsMode(from: "b", to: "a", existing: ["a"], changed: []))
        XCTAssertTrue(plan.sendsMode(from: "b", to: "a", existing: ["a", "b"], changed: ["b"]))
        XCTAssertFalse(plan.sendsMode(from: "b", to: "a", existing: ["a", "b"], changed: ["b", "a"]))
        plan.monitorModes = false
        XCTAssertFalse(plan.sendsMode(from: "b", to: "a", existing: ["a", "b"], changed: ["b"]))
    }
    func testUnsupportedProposalIsAConflict() {
        let a = Mode(size: .init(1280, 720, 2560, 1440), hz: 60, systemID: 1)
        XCTAssertNil(ModeMatching.unanimousMode([a, nil]))
        XCTAssertNil(ModeMatching.unanimousMode([]))
        XCTAssertEqual(ModeMatching.unanimousMode([a, .init(size: a.size, hz: 60, systemID: 2)]), a)
    }
    func testFilterRateAndProtectionBeforeMatchingScale() {
        let mm = CGSize(width: 400, height: 225)
        let nearest = Mode(size: .init(1600, 900, 3200, 1800), hz: 60, systemID: 1)
        let second = Mode(size: .init(1536, 864, 3072, 1728), hz: 120, systemID: 2)
        let source = Mode(size: nearest.size, hz: 120, systemID: 3)
        func match(_ rate: Bool, _ tolerance: Double, _ locked: Int? = nil) -> Mode? {
            ModeMatching.groupMode(
                to: source, referenceMM: mm, current: nearest, peerMM: mm, among: [nearest, second], resolution: false,
                scale: true, frequency: rate, tolerance: tolerance, protectedRate: locked)
        }
        XCTAssertEqual(match(true, 5), second)
        XCTAssertNil(match(true, 3))
        XCTAssertNil(match(true, 10, 6000))
        XCTAssertEqual(match(false, 5, 12000), second)
        XCTAssertEqual(match(false, 5), nearest)
        XCTAssertNil(
            ModeMatching.groupMode(
                to: source, referenceMM: mm, current: nearest, peerMM: mm, among: [nearest, second], resolution: false,
                scale: false, frequency: false, tolerance: 10))
    }
    func testInvalidRangesAndSettingsAreBounded() {
        var plan = SyncPlan()
        plan.tolerance = Double.greatestFiniteMagnitude
        XCTAssertEqual(plan.scaleTolerance, 50)
        plan.tolerance = .nan
        XCTAssertEqual(plan.scaleTolerance, 10)
        plan.controls["ddc.mute"] = .delta
        XCTAssertEqual(plan.behavior("ddc.mute", hardware: true), .separate)
        XCTAssertEqual(ValueLink.delta.matched(from: 4, to: 50, range: 4...4, current: 80, limits: 0...100), 80)
        XCTAssertEqual(ValueLink.delta.matched(from: 40, to: 110, range: 0...100, current: 10, limits: 0...100), 70)
        XCTAssertEqual(
            ValueLink.delta.matched(from: 40, to: 50, range: 0...Double.infinity, current: 50, limits: 0...100), 50)
    }
}
