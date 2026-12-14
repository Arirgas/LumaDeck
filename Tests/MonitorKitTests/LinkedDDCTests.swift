import XCTest
@testable import MonitorKit

final class LinkedDDCTests: XCTestCase {
    private func change(_ code: VCP, _ old: UInt16, _ target: UInt16, _ max: UInt16 = 100) throws -> MonitorChange {
        var current = old
        return try MonitorChange(code, value: target) { transform in
            try code.update(
                read: { Reading(current: current, maximum: max) }, value: transform, inputs: { [] },
                write: { current = $0 })
        }
    }

    func testUsesPreWriteReadingAndRequiresARealChange() throws {
        let update = try change(.brightness, 38, 43)
        XCTAssertEqual(update.linkedLevels?.before, 38)
        XCTAssertEqual(update.linkedLevels?.after, 43)
        XCTAssertEqual(update.linkedLevels?.maximum, 100)
        XCTAssertNil(try change(.volume, 43, 43).linkedLevels)
        XCTAssertThrowsError(try change(.volume, 43, 101))
    }

    func testMuteDoesNotTransferBlankingOrTriggerOnIdenticalValue() throws {
        let update = try change(.mute, 0x0102, 1, 0)
        XCTAssertEqual(update.actual?.current, 0x0101)
        XCTAssertEqual(update.linkedLevels?.before, 2)
        XCTAssertEqual(update.linkedLevels?.after, 1)
        XCTAssertNil(try change(.mute, 0x0202, 2, 0).linkedLevels)
    }

    func testListExcludesInputPowerAndCustomCodes() throws {
        let list = MonitorControl.linkedControls.map(\.name)
        XCTAssertEqual(Set(list).count, list.count)
        XCTAssertEqual(Set(list), Set(VCP.allCases.filter { $0.continuous || $0 == .mute }.map(\.name)))
        XCTAssertNil(try change(.input, 0x11, 0x12).linkedLevels)
    }

    func testChangedScaleDuringWriteIsNotPropagated() throws {
        let update = try MonitorChange(.volume, value: 24) { transform in
            _ = try transform(.init(current: 12, maximum: 100))
            return .init(current: 24, maximum: 50)
        }
        XCTAssertNil(update.linkedLevels)
    }
}
