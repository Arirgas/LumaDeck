import XCTest
@testable import DeckCore

final class ProfileSequenceTests: XCTestCase {
    let keys = ["TV", "Mac"]
    func testOrderAndFactoryICC() throws {
        let plan = try ProfileStep.steps(
            for: ["TV": .init(rotation: 90, hdr: true, icc: ""), "Mac": .init(preset: "P3")], keys: keys,
            online: keys.reversed())
        XCTAssertEqual(plan, [.rotate("TV", 90), .layout, .preset("Mac", "P3"), .hdr("TV", true), .color("TV", "")])
    }
    func testMissingFieldsAreUnchanged() throws {
        let p = try JSONDecoder().decode(PanelAppearance.self, from: Data("{}".utf8))
        XCTAssertTrue(p.matches(.init(rotation: 90, preset: "Custom", hdr: true, icc: "blue.icc")))
        XCTAssertFalse(PanelAppearance(icc: "").matches(.init(icc: "blue.icc")))
        XCTAssertFalse(PanelAppearance(hdr: false).matches(.init()))
        XCTAssertEqual(try ProfileStep.steps(for: ["TV": p], keys: keys, online: keys), [.layout])
    }
    func testRejectsWrongSetAndInvalidRotation() {
        for online in [["TV"], ["TV", "TV"], keys + ["Extra"], ["TV", "Other"]] {
            XCTAssertThrowsError(try ProfileStep.steps(for: [:], keys: keys, online: online))
        }
        XCTAssertThrowsError(try ProfileStep.steps(for: ["TV": .init(rotation: 44)], keys: keys, online: keys))
        XCTAssertThrowsError(try ProfileStep.steps(for: ["Other": .init()], keys: keys, online: keys))
    }
    func testRoundTrip() throws {
        let item = PanelAppearance(rotation: 0, preset: "P3", hdr: false, icc: "")
        let bytes = try JSONEncoder().encode(item)
        XCTAssertEqual(try JSONDecoder().decode(PanelAppearance.self, from: bytes), item)
        XCTAssertFalse(item.matches(.init(rotation: 0, preset: "P3", hdr: false)))
    }
}
