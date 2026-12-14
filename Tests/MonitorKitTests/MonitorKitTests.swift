import LumaLanguage
import XCTest
@testable import MonitorKit

final class MonitorKitTests: XCTestCase {
    func testReadAndWriteVCP() {
        XCTAssertEqual(DDC.read(.brightness), [0x51, 0x82, 0x01, 0x10, 0xac])
        XCTAssertEqual(DDC.write(.brightness, 300), [0x51, 0x84, 0x03, 0x10, 0x01, 0x2c, 0x85])
    }

    private let half = [UInt8]([0x6e, 0x88, 2, 0, 0x10, 0, 2, 88, 1, 44, 0xd3])

    func test16BitBrightness() throws {
        let reading = try DDC.parse(half, expecting: .brightness)
        XCTAssertEqual(reading, Reading(current: 300, maximum: 600))
        XCTAssertEqual(try reading.normalized(), 0.5)
        XCTAssertEqual(try reading.scale(0.25), 150)
        XCTAssertEqual(try reading.scale(1), 600)
        XCTAssertThrowsError(try reading.scale(-1))
        XCTAssertThrowsError(try reading.scale(.nan))
        XCTAssertThrowsError(try Reading(current: 1, maximum: 0).normalized())
        XCTAssertThrowsError(try Reading(current: 101, maximum: 100).normalized())
    }

    func testChecksumWidthAndFeatureValidation() throws {
        for end in 0..<half.count {
            XCTAssertThrowsError(try DDC.parse(Array(half.prefix(end)), expecting: .brightness))
        }
        XCTAssertThrowsError(try DDC.parse(half, expecting: .contrast))
        var bytes = half
        bytes[1] = 0
        XCTAssertEqual(try DDC.parse(bytes, expecting: .brightness).current, 300)
        bytes[8] ^= 1
        XCTAssertThrowsError(try DDC.parse(bytes, expecting: .brightness))
        bytes = half
        bytes[3] = 1
        bytes[10] = 0xd2
        XCTAssertThrowsError(try DDC.parse(bytes, expecting: .brightness)) { error in
            XCTAssertEqual(error as? DDCError, .unsupported)
        }
    }

    func testCapabilityFrames() throws {
        let frame: [UInt8] = [0x6e, 0x86, 0xe3, 0, 32, 49, 50, 51, 0x4b]
        XCTAssertEqual(try DDC.capabilityFragment(frame, offset: 32), [49, 50, 51])
        XCTAssertThrowsError(try DDC.capabilityFragment(frame, offset: 0))
        XCTAssertThrowsError(try DDC.capabilityFragment(Array(frame.dropLast()), offset: 32))
        XCTAssertThrowsError(try DDC.capabilityFragment(frame.dropLast() + [0], offset: 32))
        XCTAssertThrowsError(try DDC.capabilityFragment([], offset: 0))
    }

    func testVCPInputParsing() {
        XCTAssertEqual(
            DDC.inputCodes(in: "(prot(monitor)model(60(02))vcp(10 14(02 05) 60(01 0f 11 12 0F) 62))"), [1, 15, 17, 18])
        XCTAssertEqual(DDC.inputCodes(in: "(vcp(10 60(11 12"), [])
        XCTAssertEqual(DDC.inputCodes(in: "(vcp(10)other(60(11 12)))"), [])
        XCTAssertEqual(DDC.inputCodes(in: "vcp(60(01 0F nothex 22))"), [])
        XCTAssertEqual(DDC.inputCodes(in: "(vcp(14(60 01) 62))"), [])
    }

    func testAmbiguousDisplayRouting() throws {
        let first = MonitorID(vendor: 1, model: 2, serial: 3)
        let second = MonitorID(vendor: 1, model: 2, serial: 4)
        let unknown = MonitorID(vendor: 1, model: 2, serial: 0)
        XCTAssertEqual(try first.route(channels: [second, first], online: [first, second]), 1)
        XCTAssertEqual(try first.route(channels: [unknown], online: [first]), 0)
        XCTAssertThrowsError(try first.route(channels: [second], online: [first]))
        XCTAssertThrowsError(try first.route(channels: [unknown], online: [first, second]))
        XCTAssertThrowsError(try unknown.route(channels: [first, second], online: [unknown]))
        XCTAssertThrowsError(try first.route(channels: [first, first], online: [first]))
        XCTAssertThrowsError(try first.route(channels: [first], online: []))
    }

    private func sample() -> Data {
        var b = [UInt8](repeating: 0, count: 256)
        b[0...19] = [0, 255, 255, 255, 255, 255, 255, 0, 0x10, 0xac, 0x23, 0x45, 1, 2, 3, 4, 9, 33, 1, 4]
        b[21...22] = [61, 34]
        b[54...61] = [1, 0, 0x00, 0, 0xA0, 0xA0, 0, 0x50]
        b[75] = 0xfc
        b.replaceSubrange(77..<82, with: "P2719".utf8)
        b[126] = 1
        b[127] = 0 &- b.prefix(127).reduce(UInt8(0), &+)
        b[128...135] = [2, 3, 8, 0x40, 0xe3, 6, 12, 0]
        b[255] = 0 &- b[128...254].reduce(UInt8(0), &+)
        return Data(b)
    }

    func testEDIDAndCTA() throws {
        let info = try XCTUnwrap(EDID(data: sample()))
        XCTAssertEqual(info.manufacturer, "DEL")
        XCTAssertEqual(info.name, "P2719")
        XCTAssertEqual(info.id, MonitorID(vendor: 0x10ac, model: 0x4523, serial: 0x04030201))
        XCTAssertEqual(info.dimensions, L10n.text("61 × 34 см", "61 × 34 cm"))
        XCTAssertEqual(info.version, "1.4")
        XCTAssertEqual(info.firstTiming, "2560 × 1440")
        XCTAssertTrue(info.validBase)
        XCTAssertTrue(info.validExtensions)
        XCTAssertEqual(Set(info.features), ["HDR (PQ)", "HLG", L10n.text("Аудио", "Audio")])
    }

    func testShortAndDamagedEDID() throws {
        var data = sample()
        XCTAssertNil(EDID(data: Data()))
        XCTAssertNil(EDID(data: Data(repeating: 0, count: 128)))
        XCTAssertNil(EDID(data: Data(repeating: 255, count: 32769)))
        for length in 0..<128 { XCTAssertNil(EDID(data: data.prefix(length))) }
        for length in 128..<256 { XCTAssertFalse(try XCTUnwrap(EDID(data: data.prefix(length))).validExtensions) }
        data[131] ^= 2
        XCTAssertTrue(try XCTUnwrap(EDID(data: data)).validBase)
        XCTAssertFalse(try XCTUnwrap(EDID(data: data)).validExtensions)
        XCTAssertTrue(try XCTUnwrap(EDID(data: data)).features.isEmpty)
        data[10] ^= 1
        XCTAssertFalse(try XCTUnwrap(EDID(data: data)).validBase)
    }
}
