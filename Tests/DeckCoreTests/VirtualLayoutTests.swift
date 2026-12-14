import XCTest
@testable import DeckCore

final class VirtualLayoutTests: XCTestCase {
    let mode = Mode(size: .init(1920, 1080, 3840, 2160), hz: 120, systemID: 136)
    let frames = [
        "tv": CGRect(x: 0, y: 0, width: 1920, height: 1080), "built": CGRect(x: -1512, y: 0, width: 1512, height: 982),
    ]
    var before: [Mapping] {
        [
            Mapping(key: "tv", mode: mode, origin: Position(.zero)),
            Mapping(
                key: "built", mode: Mode(size: .init(1512, 982, 3024, 1964), hz: 120, systemID: 54),
                origin: Position(frames["built"]!.origin)),
        ]
    }
    func testUnexpectedMacBookMirrorIsSeparated() throws {
        let plan = try VirtualLayout.adding(key: "v", mode: mode, to: before, bounds: frames)
        var accidental = plan
        accidental[1].mirror = "v"
        accidental[1].mode = mode
        XCTAssertTrue(VirtualLayout.needsRepair(previous: before, now: accidental, virtual: "v"))
        XCTAssertFalse(VirtualLayout.needsRepair(previous: before, now: plan, virtual: "v"))
        XCTAssertEqual(plan[1].mode, before[1].mode)
        XCTAssertEqual(plan[2].origin.point, CGPoint(x: 1920, y: 0))
    }
    func testOnlyRequestedDestinationIsMirrored() throws {
        let plan = try VirtualLayout.adding(key: "v", mode: mode, to: before, bounds: frames, mirroring: "tv")
        XCTAssertEqual(plan.map(\.mirror), ["v", nil, nil])
        XCTAssertNil(plan[0].mode)
        XCTAssertEqual(plan.last?.origin.point, .zero)
        XCTAssertEqual(plan[1].origin, before[1].origin)
    }
    func testMissingAndAmbiguousKeysAreRejected() {
        XCTAssertThrowsError(
            try VirtualLayout.adding(key: "v", mode: mode, to: before, bounds: frames, mirroring: "disconnected"))
        XCTAssertThrowsError(try VirtualLayout.adding(key: "tv", mode: mode, to: before, bounds: frames))
        XCTAssertThrowsError(try VirtualLayout.adding(key: "v", mode: mode, to: before + before, bounds: frames))
    }
}
