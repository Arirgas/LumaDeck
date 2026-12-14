import Foundation
import XCTest
@testable import LightKit

/// No test writes to a real screen. The only device here is an in-memory table.
private final class SimulatedDisplay {
    var table: RGBTransferTable
    var writeCount = 0
    var readEnabled = true
    var writeEnabled = true
    var clampToSDR = false

    init(_ initial: RGBTransferTable) { table = initial }

    var access: TableAccess {
        TableAccess(
            read: { self.readEnabled ? self.table : nil },
            write: { value in
                guard self.writeEnabled else { return false }
                self.writeCount += 1
                if self.clampToSDR {
                    self.table = RGBTransferTable(
                        red: value.red.map { min(1, $0) },
                        green: value.green.map { min(1, $0) },
                        blue: value.blue.map { min(1, $0) }
                    )
                } else {
                    self.table = value
                }
                return true
            })
    }
}

final class LightKitTests: XCTestCase {
    private var baseline: RGBTransferTable {
        let samples = (0..<1024).map { Float($0) / 1023 }
        return RGBTransferTable(red: samples, green: samples.map { $0 * 0.96 }, blue: samples.map { $0 * 0.94 })
    }

    func testNeutralAndDimOnlyLeaveCustomCalibrationAlone() throws {
        let device = SimulatedDisplay(baseline)
        var lease = TableSession(access: device.access)
        var s = LightSettings()
        s.brightness = 0.4
        s.dimming = 0.5
        XCTAssertEqual(s.shadeOpacity(hardware: true), 0.5, accuracy: 1e-8)
        XCTAssertEqual(s.shadeOpacity(hardware: false), 0.8, accuracy: 1e-8)
        try lease.update(s, headroom: 2)
        try lease.restore()
        XCTAssertEqual(device.writeCount, 0)
    }

    func testBoundsAndPresetRoundtrip() throws {
        var s = LightSettings()
        s.gamma = .nan
        s.temperature = 0
        s.boost = .infinity
        s.red = 3
        s.brightness = -2
        s.dimming = 2
        let bounded = s.bounded()
        XCTAssertEqual(bounded.gamma, 1)
        XCTAssertEqual(bounded.temperature, 2500)
        XCTAssertEqual(bounded.boost, 1)
        XCTAssertEqual(bounded.red, 1.25)
        XCTAssertEqual(bounded.shadeOpacity(hardware: false), 0.94)
        XCTAssertEqual(try JSONDecoder().decode(LightSettings.self, from: JSONEncoder().encode(bounded)), bounded)
    }

    func testTemperatureAndTone() {
        var s = LightSettings()
        XCTAssertEqual(s.gains, SIMD3(repeating: 1))
        s.temperature = 3500
        XCTAssertLessThan(s.gains.z, s.gains.y)
        XCTAssertLessThan(s.gains.y, s.gains.x)
        s.temperature = 9000
        XCTAssertGreaterThan(s.gains.z, s.gains.x)
        s.temperature = 6500
        s.gamma = 1.4
        s.contrast = 1.05
        s.red = 1.2
        let curve = baseline.adjusted(s, headroom: 4)
        XCTAssertTrue(curve.validBaseline)
        XCTAssertGreaterThan(curve.red[512], baseline.red[512])
        XCTAssertTrue(zip(curve.blue, curve.blue.dropFirst()).allSatisfy { $0 <= $1 })
    }

    func testUpdatesNeverStackAndRestoreCapturedBaseline() throws {
        let device = SimulatedDisplay(baseline)
        var lease = TableSession(access: device.access)
        var s = LightSettings()
        s.temperature = 5100
        try lease.update(s, headroom: 1)
        try lease.update(s, headroom: 1)
        XCTAssertEqual(device.writeCount, 1)
        s.temperature = 3000
        try lease.update(s, headroom: 1)
        XCTAssertEqual(device.table, baseline.adjusted(s, headroom: 1))
        try lease.restore()
        XCTAssertEqual(device.table, baseline)
        try lease.restore()
        XCTAssertEqual(device.writeCount, 3)
    }

    func testCompetingAppKeepsItsOwnTable() throws {
        let device = SimulatedDisplay(baseline)
        var lease = TableSession(access: device.access)
        var s = LightSettings()
        s.tint = 0.6
        try lease.update(s, headroom: 1)
        s.tint = -0.5
        let external = baseline.adjusted(s, headroom: 1)
        device.table = external
        XCTAssertThrowsError(try lease.restore()) { XCTAssertEqual($0 as? TableSession.Failure, .replaced) }
        XCTAssertEqual(device.writeCount, 1)
        XCTAssertEqual(device.table, external)
        XCTAssertNil(lease.original)
    }

    func testUnsupportedTablesAndRecoveryAfterTemporaryFailure() throws {
        let device = SimulatedDisplay(baseline)
        var lease = TableSession(access: device.access)
        var s = LightSettings()
        s.blue = 0.7
        device.readEnabled = false
        XCTAssertThrowsError(try lease.update(s, headroom: 1))
        XCTAssertEqual(device.writeCount, 0)
        device.readEnabled = true
        try lease.update(s, headroom: 1)
        device.writeEnabled = false
        XCTAssertThrowsError(try lease.restore())
        XCTAssertNotNil(lease.original)
        device.writeEnabled = true
        try lease.restore()
        XCTAssertEqual(device.table, baseline)
    }

    func testHeadroomClampingAndDriverRejection() throws {
        let device = SimulatedDisplay(baseline)
        var lease = TableSession(access: device.access)
        var s = LightSettings()
        s.boost = 2
        try lease.update(s, headroom: 1)
        XCTAssertEqual(device.writeCount, 0)
        try lease.update(s, headroom: 1.25)
        XCTAssertEqual(device.table.red.last ?? 0, Float(pow(1.25, 1 / 2.2)), accuracy: 0.001)
        XCTAssertEqual(device.table.red.count, 256)
        try lease.update(s, headroom: 1)
        XCTAssertEqual(device.table, baseline)
        device.clampToSDR = true
        XCTAssertThrowsError(try lease.update(s, headroom: 1.8)) {
            XCTAssertEqual($0 as? TableSession.Failure, .rejected)
        }
        XCTAssertEqual(device.table, baseline)
        XCTAssertNil(lease.original)
    }

    func testInvalidBaseAndLostOwnershipPreventWrites() throws {
        let invalid = RGBTransferTable(red: [0, .nan], green: [0, 1], blue: [0, 1])
        let device = SimulatedDisplay(invalid)
        var lease = TableSession(access: device.access)
        var s = LightSettings()
        s.temperature = 4000
        XCTAssertThrowsError(try lease.update(s, headroom: 1)) {
            XCTAssertEqual($0 as? TableSession.Failure, .unavailable)
        }
        XCTAssertEqual(device.writeCount, 0)
        device.table = baseline
        try lease.update(s, headroom: 1)
        device.table = baseline
        s.temperature = 4500
        XCTAssertThrowsError(try lease.update(s, headroom: 1)) {
            XCTAssertEqual($0 as? TableSession.Failure, .replaced)
        }
        XCTAssertEqual(device.table, baseline)
        XCTAssertEqual(device.writeCount, 1)
    }

    func testDriverResamplingVerification() {
        let sparse = (0..<256).map { Float($0) / 255 }
        let dense = (0..<1024).map { Float($0) / 1023 }
        let request = RGBTransferTable(red: sparse, green: sparse, blue: sparse)
        let resampled = RGBTransferTable(red: dense, green: dense, blue: dense)
        XCTAssertTrue(resampled.approximates(request))
        XCTAssertFalse(baseline.approximates(request))
    }
}
