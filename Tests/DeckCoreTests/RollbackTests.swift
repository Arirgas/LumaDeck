import XCTest
@testable import DeckCore

final class RollbackTests: XCTestCase {
    private func display(_ key: String, x: Int = 0, mirror: String? = nil) -> Mapping {
        Mapping(
            key: key, mode: Mode(size: PixelSize(1000, 800, 2000, 1600), hz: 60, systemID: 1),
            origin: Position(CGPoint(x: x, y: 0)), mirror: mirror)
    }

    func testModeUndoIgnoresUnrelatedDisplaysAndPreservesMirroring() throws {
        let target = display("B", mirror: "A")
        let rollback = try DisplayRollback(
            before: [display("A"), target, display("C")],
            changing: [display("B")], arrange: false)
        let result = try rollback.surviving(online: ["B", "D", "D"])
        XCTAssertEqual(result.map(\.key), ["B"])
        XCTAssertEqual(result.first?.mode, target.mode)
        // The operation is mode-only. No mirror request should be issued.
        XCTAssertNil(result.first?.mirror)
        XCTAssertThrowsError(try rollback.surviving(online: ["A", "C"]))
    }

    func testRejectsUnrecoverableModePreview() {
        var unknown = display("A")
        unknown.mode = nil
        XCTAssertThrowsError(try DisplayRollback(before: [unknown], changing: [display("A")], arrange: false))
        XCTAssertThrowsError(try DisplayRollback(before: [display("B")], changing: [display("A")], arrange: false))
    }

    func testLayoutUndoAfterUnpluggingPrimaryAndMirrorSource() throws {
        let before = [
            display("A"), display("B", x: 1000), display("C", mirror: "A"),
            display("D", x: 2000), display("E", mirror: "D"),
        ]
        let rollback = try DisplayRollback(before: before, changing: before, arrange: true)
        let result = try rollback.surviving(online: ["B", "C", "D", "E", "New"])
        XCTAssertEqual(result.map(\.key), ["B", "C", "D", "E"])
        XCTAssertEqual(result[0].origin.point, .zero)
        XCTAssertNil(result[1].mirror)
        XCTAssertNil(result[1].mode)
        XCTAssertEqual(result[2].origin.x, 1000)
        XCTAssertEqual(result[3].mirror, "D")
    }

    func testAmbiguityNeverSelectsOneOfTwoMonitors() throws {
        let before = [display("A"), display("B", x: 1000)]
        let rollback = try DisplayRollback(before: before, changing: before, arrange: true)
        XCTAssertEqual(try rollback.surviving(online: ["A", "A", "B"]).map(\.key), ["B"])
        XCTAssertThrowsError(try rollback.surviving(online: ["B", "B"]))
        XCTAssertThrowsError(
            try DisplayRollback(
                before: [display("A"), display("A")],
                changing: before, arrange: true))
    }

    func testDelayedWritesRequireStableUniqueIdentity() throws {
        try DisplaySafety.validate(key: "A", current: "A", online: ["A", "B"])
        XCTAssertThrowsError(try DisplaySafety.validate(key: "A", current: "B", online: ["A", "B"]))
        XCTAssertThrowsError(try DisplaySafety.validate(key: "A", current: "A", online: ["A", "A"]))
        XCTAssertThrowsError(try DisplaySafety.validate(key: "A", current: nil, online: []))
        XCTAssertThrowsError(try DisplaySafety.validate(key: "display-1", current: "display-1", online: ["display-1"]))
    }

    func testDisconnectRequiresAnIndependentPhysicalScreen() {
        XCTAssertFalse(DisplaySafety.canDisconnect(1, active: [1, 2], virtual: [2]))
        XCTAssertFalse(DisplaySafety.canDisconnect(1, active: [1], virtual: []))
        XCTAssertFalse(DisplaySafety.canDisconnect(2, active: [1, 2], virtual: [2]))
        XCTAssertTrue(DisplaySafety.canDisconnect(1, active: [1, 2, 3], virtual: [2]))
        XCTAssertTrue(DisplaySafety.canDisconnect(1, active: [3], virtual: [2]))
    }

    func testTemperatureScheduleAndMidnight() {
        XCTAssertNil(TemperatureSchedule.isDay(at: 8, dayStart: 8, eveningStart: 8))
        XCTAssertNil(TemperatureSchedule.isDay(at: 8, dayStart: 24, eveningStart: 20))
        XCTAssertEqual(TemperatureSchedule.isDay(at: 8, dayStart: 8, eveningStart: 20), true)
        XCTAssertEqual(TemperatureSchedule.isDay(at: 20, dayStart: 8, eveningStart: 20), false)
        XCTAssertEqual(TemperatureSchedule.isDay(at: 1, dayStart: 20, eveningStart: 8), true)
        XCTAssertEqual(TemperatureSchedule.isDay(at: 8, dayStart: 20, eveningStart: 8), false)
    }

    func testInvalidDragCoordinatesDoNotTrap() {
        XCTAssertEqual(Position(CGPoint(x: CGFloat.nan, y: CGFloat.infinity)).point, .zero)
        let position = Position(CGPoint(x: 1e30, y: -1e30))
        XCTAssertEqual(position.x, Int32.max)
        XCTAssertEqual(position.y, Int32.min)
    }
}
