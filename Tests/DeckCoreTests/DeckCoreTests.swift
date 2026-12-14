import LumaLanguage
import XCTest
@testable import DeckCore

final class DeckCoreTests: XCTestCase {
    let retina = PixelSize(1512, 982, 3024, 1964)
    let low = PixelSize(1512, 982, 1512, 982)
    let smaller = PixelSize(1352, 878, 2704, 1756)
    let origin = Position(.zero)

    func testModeSelectionRespectsRetinaAndRefresh() throws {
        let target = Mode(size: retina, hz: 59.939987, systemID: 0)
        let fast = Mode(size: retina, hz: 120, systemID: 1)
        let preferred = Mode(size: smaller, hz: 59.94, systemID: 2)
        let other = Mode(size: low, hz: 59.94, systemID: 3)
        let choices = [other, fast, target, preferred]
        XCTAssertEqual(Mode.best(in: choices, for: retina, preferred: preferred), target)
        XCTAssertEqual(Mode.best(in: choices, for: retina, preferred: nil), fast)
        XCTAssertEqual(Mode.best(in: choices, for: low, preferred: target), other)
        XCTAssertNil(Mode.best(in: [], for: low, preferred: preferred))
    }

    func testEquivalentAfterIDReassignment() {
        let original = Mode(size: retina, hz: 59.939987, systemID: 3)
        let new = Mode(size: retina, hz: 59.94, systemID: 6)
        XCTAssertTrue(original.equivalent(to: new))
        XCTAssertNotEqual(original.id, new.id)
        XCTAssertFalse(original.equivalent(to: .init(size: low, hz: 59.94, systemID: 3)))
        XCTAssertFalse(original.equivalent(to: .init(size: retina, hz: 60, systemID: 3)))
        XCTAssertEqual(Mode(size: retina, hz: 0, systemID: 0).frequency, L10n.text("Авто", "Auto"))
    }

    func testDistinguishSizes() {
        XCTAssertTrue(retina.isHiDPI)
        XCTAssertFalse(low.isHiDPI)
        XCTAssertEqual([retina, low, smaller].sorted(), [smaller, low, retina])
        XCTAssertEqual(Set([retina, low, smaller, low]).count, 3)
    }

    func testMovingPrimaryPreservesSignedOffsets() {
        let other = Position(CGPoint(x: -1999.8, y: 49.9))
        XCTAssertEqual(origin.relative(to: other).point, CGPoint(x: 2000, y: -50))
        XCTAssertEqual(other.relative(to: other), origin)
    }

    func testRejectsUnavailableScreensAndMirrorCycles() throws {
        var a = Mapping(key: "a", mode: nil, origin: origin)
        let b = Mapping(key: "b", mode: nil, origin: origin, mirror: "a")
        let c = Mapping(key: "c", mode: nil, origin: origin, mirror: "b")
        let live: Set<String> = ["a", "b", "c"]
        XCTAssertNoThrow(try Mapping.validate([a, b], available: live))
        XCTAssertThrowsError(try Mapping.validate([a, a], available: live))
        XCTAssertThrowsError(try Mapping.validate([a, b, c], available: live))
        XCTAssertThrowsError(try Mapping.validate([a, b], available: ["a"]))
        XCTAssertThrowsError(try Mapping.validate([], available: live))
        a.mirror = "b"
        XCTAssertThrowsError(try Mapping.validate([a, b], available: live))
    }

    func testRestorableProfileData() throws {
        let map = [
            Mapping(key: "abc", mode: Mode(size: retina, hz: 120, systemID: 0), origin: origin),
            Mapping(key: "def", mode: nil, origin: origin, mirror: "abc"),
        ]
        let data = try JSONEncoder().encode(map)
        XCTAssertEqual(try JSONDecoder().decode([Mapping].self, from: data), map)
    }
}
