import XCTest
@testable import MonitorKit

final class AdvancedDDCTests: XCTestCase {
    private let mid = Reading(current: 300, maximum: 600)

    private func reply(_ code: VCP, type: UInt8 = 0) -> [UInt8] {
        let data: [UInt8] = [0x6e, 0x88, 2, 0, code.rawValue, type, 2, 88, 1, 44]
        return data + [data.reduce(0x50, ^)]
    }

    func testNamesCodesAndProbeGroups() throws {
        XCTAssertEqual(VCP.basic, [.brightness, .contrast, .volume, .mute, .input])
        XCTAssertEqual(VCP.basic + VCP.advanced + VCP.tv + VCP.sixAxis, VCP.allCases)
        XCTAssertEqual(try VCP.resolve(" RED-GAIN "), .redGain)
        XCTAssertEqual(try VCP.resolve("green_gain"), .greenGain)
        XCTAssertEqual(try VCP.resolve("0X1a"), .blueGain)
        XCTAssertEqual(try VCP.resolve("sharpness").rawValue, 0x87)
        XCTAssertEqual(try VCP.resolve("tvSharpness").rawValue, 0x8c)
        XCTAssertEqual(try VCP.resolve("cyanHue").rawValue, 0x9e)
        for code in VCP.allCases {
            XCTAssertEqual(try VCP.resolve(code.name), code)
            XCTAssertEqual(try VCP.resolve(code.hex), code)
            XCTAssertFalse(code.label.isEmpty)
        }
        for name in ["", "0x04", "0xdf", "0x0", "0x110", "87", "reset", "0x12;"] {
            XCTAssertThrowsError(try VCP.resolve(name)) { XCTAssertEqual($0 as? DDCError, .unknownFeature) }
        }
    }

    func testPowerOnlyUsesAdvertisedStatesAndRejectsWriteOnlyOff() throws {
        let options = DDC.options(for: .power, in: "(vcp(60(11 12) D6(01 03 04 05)))")
        XCTAssertEqual(options, [1, 3, 4, 5])
        let reading = Reading(current: 1, maximum: 5)
        for state: UInt16 in [0, 2, 5, 6] {
            XCTAssertThrowsError(try VCP.power.validatedTarget(state, current: reading, inputs: options))
        }
        XCTAssertThrowsError(try VCP.power.validatedTarget(4, current: reading, inputs: []))
        var sent: UInt16?
        let result = try VCP.power.update(
            read: { reading }, value: { _ in 4 }, inputs: { options }, write: { sent = $0 })
        XCTAssertEqual(sent, 4)
        XCTAssertNil(result)
    }

    func testAllContinuousCommandsUseSixteenBitsAndRejectMomentaryReplies() throws {
        for code in VCP.allCases where code.continuous {
            XCTAssertEqual(try DDC.parse(reply(code), expecting: code), mid)
            XCTAssertThrowsError(try DDC.parse(reply(code, type: 1), expecting: code))
            XCTAssertEqual(DDC.write(code, mid.current).dropLast(), [0x51, 0x84, 3, code.rawValue, 1, 44])
            XCTAssertEqual(try code.validatedTarget(600, current: mid), 600)
            XCTAssertThrowsError(try code.validatedTarget(601, current: mid))
            XCTAssertThrowsError(try code.validatedTarget(0, current: Reading(current: 0, maximum: 0)))
            XCTAssertThrowsError(try code.validatedTarget(1, current: Reading(current: 2, maximum: 1)))
        }
    }

    func testNoWriteWithoutAValidReadOrOutsideBounds() {
        for code in VCP.allCases {
            XCTAssertThrowsError(
                try code.update(
                    read: { throw DDCError.noReply },
                    value: { _ in
                        XCTFail("No read"); return 1
                    },
                    inputs: { [] }, write: { _ in XCTFail("Write without read") }
                )
            ) { XCTAssertEqual($0 as? DDCError, .noReply) }
            XCTAssertThrowsError(
                try code.update(
                    read: { self.mid }, value: { _ in 601 }, inputs: { [] },
                    write: { _ in XCTFail("Value exceeds the maximum") }
                )
            ) { XCTAssertEqual($0 as? DDCError, .invalidValue) }
        }
    }

    func testReadModifyReadAndUnconfirmedWrites() throws {
        var sequence: [String] = []
        let actual = try VCP.redGain.update(
            read: {
                sequence.append("read")
                return sequence.count == 1 ? self.mid : Reading(current: 450, maximum: 600)
            },
            value: { try $0.scale(0.75) },
            inputs: {
                XCTFail("Only query input capabilities for input"); return []
            },
            write: { sequence.append(String($0)) })
        XCTAssertEqual(sequence, ["read", "450", "read"])
        XCTAssertEqual(actual?.current, 450)
        XCTAssertEqual(
            try VCP.redGain.update(
                read: { self.mid }, value: { $0.current }, inputs: { [] }, write: { _ in XCTFail("Redundant write") }
            ), mid)
        XCTAssertThrowsError(
            try VCP.greenGain.update(
                read: { self.mid }, value: { _ in 450 }, inputs: { [] }, write: { _ in }
            )
        ) { XCTAssertEqual($0 as? DDCError, .unconfirmed) }
        XCTAssertThrowsError(
            try VCP.greenGain.update(
                read: { self.mid }, value: { _ in 450 }, inputs: { [] }, write: { _ in throw DDCError.offline }
            )
        ) { XCTAssertEqual($0 as? DDCError, .offline) }
    }

    func testAudioMuteNeverChangesTheBlankingByte() throws {
        let reading = Reading(current: 0x0202, maximum: 0)
        XCTAssertEqual(try VCP.mute.validatedTarget(1, current: reading), 0x0201)
        XCTAssertThrowsError(try VCP.mute.validatedTarget(0, current: reading))
        XCTAssertThrowsError(try VCP.mute.validatedTarget(0x0102, current: reading))
        XCTAssertThrowsError(try VCP.mute.validatedTarget(1, current: Reading(current: 3, maximum: 0)))
        XCTAssertThrowsError(try VCP.mute.validatedTarget(2, current: Reading(current: 1, maximum: 1)))
    }

    func testInputHonorsCapabilityListAndDoesNotAssumeSuccess() throws {
        let reading = Reading(current: 0x11, maximum: 0)
        var sequence: [String] = []
        let actual = try VCP.input.update(
            read: {
                sequence.append("read"); return reading
            },
            value: { _ in 0x21 },
            inputs: {
                sequence.append("list"); return [0x11, 0x21]
            },
            write: { sequence.append(String($0)) })
        XCTAssertNil(actual)
        XCTAssertEqual(sequence, ["list", "read", "33"])
        XCTAssertThrowsError(try VCP.input.validatedTarget(0x12, current: reading, inputs: [0x11]))
        XCTAssertThrowsError(try VCP.input.validatedTarget(0x21, current: reading))
        XCTAssertEqual(try VCP.input.validatedTarget(0x12, current: reading), 0x12)
        XCTAssertThrowsError(try VCP.input.validatedTarget(0x12, current: Reading(current: 1, maximum: 0x11)))
    }

    func testCLIJSONUsesRawUnits() throws {
        let data = Data(try VCP.redGain.report(mid, requested: 300).utf8)
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(fields["current"] as? Int, 300)
        XCTAssertEqual(fields["maximum"] as? Int, 600)
        XCTAssertEqual(fields["name"] as? String, "redGain")
        XCTAssertEqual(fields["code"] as? String, "0x16")
        XCTAssertEqual(fields["requested"] as? Int, 300)
        XCTAssertEqual(fields["confirmed"] as? Bool, true)
        let switched = Data(try VCP.input.report(nil, requested: 17).utf8)
        let details = try XCTUnwrap(try JSONSerialization.jsonObject(with: switched) as? [String: Any])
        XCTAssertNil(details["current"])
        XCTAssertNil(details["maximum"])
        XCTAssertEqual(details["confirmed"] as? Bool, false)
    }

    func testCustomCurvesRespectInversionAndAreReversible() {
        for skew in -10...10 {
            let reversed = DDCAssignment(code: 0x87, start: 540, end: 100, sensitivity: skew, neutral: 140)
            XCTAssertTrue(reversed.valid(mid))
            XCTAssertEqual(reversed.position(99), 1)
            XCTAssertEqual(reversed.position(600), 0)
            XCTAssertEqual(reversed.value(0), 540)
            XCTAssertEqual(reversed.value(1), 100)
            XCTAssertNil(reversed.value(.nan))
            XCTAssertNil(reversed.value(1.1))
            for raw: UInt16 in [100, 145, 300, 540] {
                XCTAssertEqual(reversed.value(reversed.position(raw)), raw)
            }
        }
    }

    func testUnsafeCustomAssignmentsAreRejected() {
        for invalid in [
            DDCAssignment(code: 0xd6, start: 0, end: 5),
            DDCAssignment(code: 0x60, start: 1, end: 2),
            DDCAssignment(code: 0x8d, start: 1, end: 2),
            DDCAssignment(code: 0x87, start: 5, end: 5),
            DDCAssignment(code: 0x87, start: 200, end: 601),
            DDCAssignment(code: 0x87, start: 2, end: 4, sensitivity: Int.min),
            DDCAssignment(code: 0x87, start: 10, end: 5, neutral: 4),
        ] {
            XCTAssertFalse(invalid.valid(mid))
        }
    }

    func testDefinitionsAreSharedButMappingsBelongToOneDisplay() throws {
        var library = DDCLibrary()
        var feature = DDCFeature(title: "Экран", toggle: true)
        let first = DDCAssignment(code: 0x87, start: 20, end: 400)
        let second = DDCAssignment(code: 0x8c, start: 0, end: 60, enabled: false)
        XCTAssertThrowsError(try library.save(DDCFeature(title: "  "), mapping: first, on: "A", reading: mid))
        try library.save(feature, mapping: first, on: "A", reading: mid)
        feature.title = "Резкость"
        try library.save(feature, mapping: second, on: "B", reading: mid)
        var restored = try JSONDecoder().decode(DDCLibrary.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(restored.definitions, [feature])
        XCTAssertEqual(restored.mapping(feature, on: "A"), first)
        XCTAssertEqual(restored.mapping(feature, on: "B"), second)
        restored.unlink(feature, on: "A")
        XCTAssertNil(restored.mapping(feature, on: "A"))
        XCTAssertEqual(restored.mapping(feature, on: "B"), second)
        restored.remove(feature)
        XCTAssertNil(restored.mapping(feature, on: "B"))
        XCTAssertTrue(restored.definitions.isEmpty)
    }
}

extension AdvancedDDCTests {
    func testCommandAliasScopedToOneScreenAndOneExplicitValue() throws {
        var library = DDCLibrary()
        let feature = DDCFeature(title: "Сцена", command: true, designation: "movie", symbol: "film")
        let mapping = DDCAssignment(code: 0x87, start: 0, end: 40)
        try library.save(feature, mapping: mapping, on: "A", reading: mid)
        let command = try NamedDDC(name: "@movie", key: "A", library: library)
        XCTAssertEqual(command.code, .sharpness)
        try command.validate(40, reading: mid)
        XCTAssertThrowsError(try command.validate(30, reading: mid))
        XCTAssertThrowsError(try command.validate(40, reading: Reading(current: 10, maximum: 30)))
        XCTAssertThrowsError(try NamedDDC(name: "@movie", key: "B", library: library))
        XCTAssertThrowsError(
            try library.save(
                DDCFeature(title: "Duplicate", designation: "movie"), mapping: mapping, on: "B", reading: mid))
        XCTAssertThrowsError(
            try library.save(
                DDCFeature(title: "Invalid", designation: "../power"), mapping: mapping, on: "A", reading: mid))
        let inactive = DDCAssignment(code: 0x87, start: 0, end: 40, enabled: false)
        try library.save(feature, mapping: inactive, on: "A", reading: mid)
        XCTAssertThrowsError(try NamedDDC(name: "@movie", key: "A", library: library))
    }

    func testOlderDefinitionsDecodeWithoutNewFields() throws {
        let legacy = Data(#"{"id":"10000000-0000-0000-0000-000000000000","title":"A","toggle":true}"#.utf8)
        let feature = try JSONDecoder().decode(DDCFeature.self, from: legacy)
        XCTAssertEqual(feature.kind, 1)
        XCTAssertNil(feature.designation)
    }
}
