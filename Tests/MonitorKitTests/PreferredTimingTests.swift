import XCTest
@testable import MonitorKit

final class PreferredTimingTests: XCTestCase {
    private var mode: [String: Any] {
        let horizontal: [String: Any] = [
            "Active": 1920, "Total": 2200, "FrontPorch": 88, "SyncWidth": 44,
            "BackPorch": 148, "SyncPolarity": 1, "PixelRepetition": 0,
        ]
        let vertical: [String: Any] = [
            "Active": 1080, "Total": 1125, "FrontPorch": 4, "SyncWidth": 5,
            "BackPorch": 36, "SyncPolarity": 1, "PixelRepetition": 0, "SyncRate": 60 * 65536,
        ]
        let color: [String: Any] = [
            "ID": 12, "IsVirtual": false, "PixelEncoding": 0, "Depth": 8, "DynamicRange": 0, "EOTF": 0,
        ]
        return [
            "CEAShortID": 16, "IsVirtual": false, "IsInterlaced": false, "IsSplit": false,
            "ColorModes": [color], "HorizontalAttributes": horizontal, "VerticalAttributes": vertical,
            "UnsafeColorElementIDs": [Int](),
        ]
    }

    private func source(vic: UInt8) throws -> Data {
        var b = [UInt8](repeating: 0, count: 256)
        b[0...24] = [
            0, 255, 255, 255, 255, 255, 255, 0, 0x12, 0x34, 1, 2, 1, 2, 3, 4, 0, 30, 1, 4, 0xb0, 50, 35, 120, 0x1a,
        ]
        b[54] = 1
        b[66...68] = [100, 80, 0x11]
        b[126] = 1
        b[128...133] = [2, 3, 6, 0, 0x41, vic]
        return try EDIDEditor.checksums(Data(b))
    }

    func test1080p60DescriptionAndSizePreservation() throws {
        let original = try source(vic: 0x90)
        let timing = try XCTUnwrap(PreferredTiming(mode))
        let changed = try timing.apply(to: original, original: original)
        XCTAssertEqual(
            Array(changed[54..<72]),
            [
                0x02, 0x3a, 0x80, 0x18, 0x71, 0x38, 0x2d, 0x40, 0x58, 0x2c, 0x45, 0,
                100, 80, 0x11, 0, 0, 0x1e,
            ])
        XCTAssertEqual(changed[24] & 2, 0)
        XCTAssertEqual(changed.suffix(128), original.suffix(128))
        try EDIDEditor.validate(changed, original: original)
    }

    func testUnsupportedClockAndUnadvertisedOrUnsafeTimingAreRejected() throws {
        let original = try source(vic: 4)
        let timing = try XCTUnwrap(PreferredTiming(mode))
        XCTAssertThrowsError(try timing.apply(to: original, original: original))
        for key in ["IsVirtual", "IsInterlaced", "IsSplit"] {
            var broken = mode
            broken[key] = true
            XCTAssertNil(PreferredTiming(broken))
        }
        var invalid = mode
        invalid["UnsafeColorElementIDs"] = [12]
        XCTAssertNil(PreferredTiming(invalid))
        invalid = mode
        var vertical = try XCTUnwrap(mode["VerticalAttributes"] as? [String: Any])
        vertical["SyncRate"] = 360 * 65536
        invalid["VerticalAttributes"] = vertical
        XCTAssertNil(PreferredTiming(invalid))
    }
}
