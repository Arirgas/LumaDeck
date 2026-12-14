import XCTest
@testable import DeviceKit
final class DeviceKitTests: XCTestCase {
    func testCECFrames() {
        XCTAssertEqual(RemoteButton.check.frames(receiver: false), [[0]])
        XCTAssertEqual(RemoteButton.louder.frames(receiver: false), [[0, 0x44, 0x41], [0, 0x45]])
        XCTAssertEqual(RemoteButton.quieter.frames(receiver: true), [[5, 0x44, 0x42], [5, 0x45]])
        XCTAssertEqual(RemoteButton.hdmi3.frames(receiver: false), [[15, 0x86, 0x30, 0]])
        XCTAssertEqual(RemoteButton.wake.frames(receiver: true), [[0, 4]])
        for key in RemoteButton.allCases {
            XCTAssertTrue(key.frames(receiver: false).allSatisfy { (1...16).contains($0.count) })
        }
    }
    func testDisabledHDMIIsNotSuccess() {
        XCTAssertNoThrow(try CEC.validate(0))
        for error: Int32 in -10...(-1) { XCTAssertThrowsError(try CEC.validate(error)) }
    }
}

final class LinkReportTests: XCTestCase {
    func testIndependentCapabilityAndActivation() {
        let report = LinkStatus(bytes: [0x14, 0x1e, 0x84, 1, 1, 7, 0, 0, 0])
        XCTAssertEqual(report.revision, "1.4")
        XCTAssertEqual(report.lanes, 4)
        XCTAssertEqual(report.gigabitsPerLane, 8.1)
        XCTAssertEqual(report.dscEnabled, true)
        XCTAssertEqual(report.cecSupported, true)
        XCTAssertEqual(report.cecEnabled, false)
        XCTAssertNil(report.cecAddress)
    }
    func testNoFabricatedState() {
        let report = LinkStatus(bytes: [0xff, 0xff, 0xff, 0xff])
        XCTAssertNil(report.revision)
        XCTAssertNil(report.lanes)
        XCTAssertNil(report.dscEnabled)
        XCTAssertNil(report.cecAddress)
        XCTAssertEqual(LinkStatus(bytes: [0, 0, 0, 0, 0, 1, 1, 0, 8]).cecAddress, 11)
    }
}
