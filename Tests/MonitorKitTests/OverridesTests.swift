import LumaLanguage
import AppKit
import XCTest
@testable import MonitorKit

final class OverridesTests: XCTestCase {
    private let model = NativeOverride(model: MonitorID(vendor: 0x1234, model: 0x9876, serial: 123))

    func testNativeScaleUsesBigEndianBackingAndRetinaFlag() throws {
        let scale = try NativeScale(1920, 1080)
        XCTAssertEqual(Array(scale.entry), [0, 0, 15, 0, 0, 0, 8, 112, 0, 0, 0, 1])
        let ladder = try NativeScale.ladder(from: 1280, through: 1920, step: 160, panel: (3840, 2160))
        XCTAssertEqual(ladder.first?.height, 720)
        XCTAssertEqual(ladder.last, scale)
        XCTAssertEqual(ladder.count, 5)
    }

    func testRejectsUnboundedDimensionsAndOversizedSeries() {
        XCTAssertThrowsError(try NativeScale(Int.max, Int.max))
        XCTAssertThrowsError(try NativeScale(4096, 4096))
        XCTAssertThrowsError(try NativeScale(320, -1))
        XCTAssertThrowsError(try NativeScale.ladder(from: 1000, through: 3200, step: 1, panel: (16, 9)))
        XCTAssertThrowsError(try NativeScale.ladder(from: 1000, through: 3200, step: 0, panel: (16, 9)))
        XCTAssertThrowsError(try NativeScale.ladder(from: 2000, through: 1000, step: 100, panel: (16, 9)))
        XCTAssertThrowsError(try NativeScale.ladder(from: 1000, through: 3200, step: 100, panel: (0, 9)))
    }

    func testNativeOverridePreservesUnknownKeysAndRejectsOtherModels() throws {
        let old = try NativeScale(1500, 1000)
        let new = try NativeScale(1750, 1200)
        let original: [String: Any] = [
            "DisplayVendorID": 0x1234, "DisplayProductID": 0x9876, "OEM": "preserve",
            "scale-resolutions": [old.entry],
        ]
        let raw = try PropertyListSerialization.data(fromPropertyList: original, format: .binary, options: 0)
        let changed = try model.document(scales: [old, new, new], name: "One & Two", existing: raw)
        let result = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: changed, format: nil) as? [String: Any])
        XCTAssertEqual(result["scale-resolutions"] as? [Data], [old.entry, new.entry])
        XCTAssertEqual(result["DisplayProductName"] as? String, "One & Two")
        XCTAssertEqual(result["OEM"] as? String, "preserve")
        let mismatch = NativeOverride(model: MonitorID(vendor: 0x1234, model: 1, serial: 0))
        XCTAssertThrowsError(try mismatch.document(scales: [new], name: "", existing: raw))
        XCTAssertThrowsError(try model.document(scales: [], name: ""))
        XCTAssertThrowsError(try model.document(scales: [old], name: "test\nname"))
        XCTAssertTrue(model.target.hasSuffix("DisplayVendorID-1234/DisplayProductID-9876"))
    }

    func testInstallerUsesEncodedDataAndGuardsAgainstStaleFiles() throws {
        let untrusted = "user-input' $(not-a-command) \" a"
        let old = Data("before".utf8)
        let data = try model.document(scales: [], name: untrusted)
        let install = try model.script(install: data, replacing: old)
        let undo = try model.script(install: nil, replacing: nil)
        XCTAssertFalse(install.contains(untrusted))
        XCTAssertTrue(install.contains(data.base64EncodedString()))
        XCTAssertTrue(install.contains(NativeOverride.digest(old)))
        XCTAssertTrue(install.contains(NativeOverride.digest(data)))
        XCTAssertTrue(undo.contains(#""$current" = "$installed""#))
        XCTAssertTrue(undo.contains(#""$(fingerprint "$saved")" = "$previous""#))
        XCTAssertTrue(install.contains(#"[ ! -L "$dest" ]"#))
        // Parse only. No shell code is executed, no authorization requested.
        for command in [install, undo] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-n", "-c", command]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
    }

    private func sample() throws -> Data {
        var b = [UInt8](repeating: 0, count: 256)
        b[0...24] = [
            0, 255, 255, 255, 255, 255, 255, 0, 0x12, 0x34, 0x76, 0x98, 1, 2, 3, 4, 0, 30, 1, 4, 0xb0, 50, 35, 120,
            0x18,
        ]
        b[57] = 0xfc
        b.replaceSubrange(59..<63, with: "Test".utf8)
        b[126] = 1
        let collection: [UInt8] = [
            0xe2, 0, 0xc0, 0xe2, 6, 12, 0xe2, 14, 0x3c, 0x66, 3, 12, 0, 0, 0, 0x78, 0x67, 0xd8, 0x5d, 0xc4, 0, 0, 0, 7,
        ]
        let end = 4 + collection.count
        b[128...131] = [2, 3, UInt8(end), 0x70]
        b.replaceSubrange(132..<(128 + end), with: collection)
        b[128 + end] = 0x55
        return try EDIDEditor.checksums(Data(b))
    }

    func testEDIDHexValidationAndChecksumRepair() throws {
        let data = try sample()
        XCTAssertEqual(try EDIDEditor.parse(EDIDEditor.hex(data)), data)
        XCTAssertThrowsError(try EDIDEditor.parse("AA"))
        XCTAssertThrowsError(try EDIDEditor.parse(String(repeating: "G", count: 256)))
        XCTAssertThrowsError(try EDIDEditor.checksums(data.prefix(127)))
        var bytes = data
        bytes[44] ^= 1
        XCTAssertThrowsError(try EDIDEditor.validate(bytes))
        try EDIDEditor.validate(EDIDEditor.checksums(bytes))
        bytes[130] = 5
        XCTAssertThrowsError(try EDIDEditor.validate(EDIDEditor.checksums(bytes)))
    }

    func testEDIDRejectsChangesToHardwareIdentity() throws {
        let data = try sample()
        for index in 8...17 {
            var altered = data
            altered[index] ^= 1
            let fixed = try EDIDEditor.checksums(altered)
            XCTAssertThrowsError(try EDIDEditor.validate(fixed, original: data))
        }
    }

    func testCTARestrictionsPreserveDetailedTimingsAndChecksums() throws {
        let original = try sample()
        let constraints = EDIDEditor.Constraints(
            rgbOnly: true, eightBit: true, hideHDR: true, fixedRange: true, name: "Studio")
        let data = try EDIDEditor.edited(original, constraints: constraints)
        try EDIDEditor.validate(data, original: original)
        XCTAssertEqual(data.count, 256)
        XCTAssertEqual(EDID(data: data)?.name, "Studio")
        XCTAssertEqual(data[20] & 0x70, 0x20)
        XCTAssertEqual(data[24] & 0x18, 0)
        XCTAssertEqual(data[131], 0x40)
        XCTAssertEqual(data[134], 0)
        XCTAssertEqual(data[141], 0)
        XCTAssertEqual(data[149], 0)
        XCTAssertEqual(data[130], original[130] - 6)
        XCTAssertEqual(data[128 + Int(data[130])], 0x55)
        XCTAssertEqual(EDID(data: data)?.features, [L10n.text("Аудио", "Audio")])
        XCTAssertThrowsError(try EDIDEditor.edited(original, constraints: .init(name: "more-than-13-symbols")))
    }

    func testSignalModesExcludeVirtualUnsafeAndUnrecognizedFormats() throws {
        func color(_ id: Int, _ encoding: Int, _ isVirtual: Bool = false) -> [String: Any] {
            ["PixelEncoding": encoding, "Depth": 10, "DynamicRange": 0, "ID": id, "IsVirtual": isVirtual, "EOTF": 2]
        }
        let source: [String: Any] = [
            "HorizontalAttributes": ["Active": 3840],
            "VerticalAttributes": ["Active": 2160, "SyncRate": 120 * 65536],
            "UnsafeColorElementIDs": [2],
            "ColorModes": [color(1, 0), color(2, 1), color(3, 3, true), color(4, 99), color(5, 0)],
        ]
        let output = try XCTUnwrap(SignalInfo(timing: source))
        XCTAssertEqual(output.width, 3840)
        XCTAssertEqual(output.hz, 120)
        XCTAssertEqual(output.formats, [L10n.text("RGB · 10 бит · полный · PQ", "RGB · 10-bit · full range · PQ")])
    }
}

extension OverridesTests {
    func testDryRunAlwaysValidatesIdentityAndRestoresOriginalBytes() throws {
        let source = try sample()
        let candidate = try EDIDEditor.edited(
            source, constraints: .init(rgbOnly: true, eightBit: true, hideHDR: true, name: "Preview"))
        let text = try MonitorControl.previewEDID(original: source, candidate: candidate)
        let trial = try JSONDecoder().decode(EDIDTrial.self, from: Data(text.utf8))
        XCTAssertTrue(trial.restoredCopy)
        XCTAssertGreaterThan(trial.changedBytes, 0)
        XCTAssertEqual(trial.changedBlocks, [0, 1])
        XCTAssertFalse(text.contains("Preview"))
        XCTAssertEqual(source, try sample())
        XCTAssertEqual(try EDIDTrial(original: source, candidate: source).changedBytes, 0)
        var invalid = candidate
        invalid[12] ^= 1
        XCTAssertThrowsError(try EDIDTrial(original: source, candidate: EDIDEditor.checksums(invalid)))
        XCTAssertThrowsError(try EDIDTrial(original: invalid, candidate: source))
        XCTAssertThrowsError(try EDIDTrial(original: source, candidate: Data(candidate.dropLast())))
    }
}
