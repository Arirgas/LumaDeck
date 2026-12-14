import XCTest
@testable import MonitorKit

final class NativeSignalTests: XCTestCase {
    private let driverID: UInt64 = 12345678
    private let token = "AAAAAAAA-1111-2222-3333-BBBBBBBBBBBB"

    private func driver(unsafe: [Int] = [], virtual: Bool = false, registry: UInt64 = 12345678) throws -> SignalInfo {
        let color: [String: Any] = [
            "ID": 12, "IsVirtual": false, "PixelEncoding": 0, "Depth": 10, "DynamicRange": 0, "EOTF": 0,
        ]
        let alternative: [String: Any] = [
            "ID": 13, "IsVirtual": false, "PixelEncoding": 3, "Depth": 10, "DynamicRange": 1, "EOTF": 0,
        ]
        return try XCTUnwrap(
            SignalInfo(
                timing: [
                    "ID": 45, "IsInterlaced": false, "IsVirtual": virtual, "UnsafeColorElementIDs": unsafe,
                    "HorizontalAttributes": ["Active": 3840],
                    "VerticalAttributes": ["Active": 2160, "SyncRate": 120 * 65536],
                    "ColorModes": [color, alternative],
                ], registryID: registry))
    }
    private var current: [String: Any] {
        ["key": UInt64(123456), "depth": 10, "format": "RGBFullRange", "transfer": "SDR"]
    }
    private var alternative: [String: Any] {
        ["key": UInt64(654321), "depth": 10, "format": "YCbCr444LimitedRange", "transfer": "SDR"]
    }
    private var record: [String: Any] {
        [
            "uuid": token, "seed": UInt32(11), "vrr": false, "width": 3840, "height": 2160, "hz": 119.999999,
            "product": "Sample",
            "current": current, "choices": [current, alternative], "setter": true,
        ]
    }

    private func inventory(_ info: SignalInfo, _ source: [String: Any], mirror: Bool = false) -> LinkInventory? {
        LinkInventory(data: source, driver: info, expectedName: "Sample", mirrored: mirror)
    }

    func testIntersectionRejectsUnreportedUnsafeAndVirtualOptions() throws {
        let available = try driver()
        let both = try XCTUnwrap(inventory(available, record))
        XCTAssertEqual(both.choices.count, 2)
        XCTAssertEqual(both.current.id, 123456)
        let one = try XCTUnwrap(inventory(try driver(unsafe: [13]), record))
        XCTAssertEqual(one.choices, [both.current])
        let missing = try XCTUnwrap(inventory(try driver(unsafe: [12]), record))
        XCTAssertTrue(missing.choices.isEmpty)
        let virtual = try XCTUnwrap(inventory(try driver(virtual: true), record))
        XCTAssertTrue(virtual.choices.isEmpty)
        XCTAssertTrue(try XCTUnwrap(inventory(available, record, mirror: true)).choices.isEmpty)
        var duplicate = record
        duplicate["choices"] = [current, alternative, alternative]
        XCTAssertEqual(inventory(available, duplicate)?.choices, [both.current])
    }

    func testUnknownModesInvalidTimingAndWrongDisplayCannotBeUsed() throws {
        let available = try driver()
        for (field, wrong) in ["product": "Other", "width": 1024, "height": 768, "hz": 119.88, "uuid": "x"]
            as [String: Any]
        {
            var modified = record
            modified[field] = wrong
            XCTAssertNil(inventory(available, modified))
        }
        var incompatible = current
        incompatible["transfer"] = "HDR10"
        XCTAssertNil(LinkMode(incompatible))
        incompatible["format"] = "HDR10_RGBFullRange"
        XCTAssertEqual(LinkMode(incompatible)?.color.eotf, 2)
        incompatible["depth"] = 8
        XCTAssertNil(LinkMode(incompatible))
        XCTAssertFalse(available.matches(try driver(registry: 1)))
    }

    func testProtectionRequiresSamePanelTimingAndTransfer() throws {
        var baseline = try driver()
        baseline.link = inventory(baseline, record)
        let active = try XCTUnwrap(baseline.link?.current)
        XCTAssertNil(ProtectedSignal.candidate(active.color, baseline: baseline, live: baseline))
        var changed = baseline
        var live = record
        live["current"] = alternative
        changed.link = inventory(changed, live)
        XCTAssertEqual(ProtectedSignal.candidate(active.color, baseline: baseline, live: changed), active)
        let other = try XCTUnwrap(SignalColor(encoding: 0, bits: 10, range: 0, eotf: 2))
        XCTAssertNil(ProtectedSignal.candidate(other, baseline: baseline, live: changed))
        live["vrr"] = true
        changed.link = inventory(changed, live)
        XCTAssertNil(ProtectedSignal.candidate(active.color, baseline: baseline, live: changed))
    }

    func testReportOmitsIdentifiersAndOpaques() throws {
        var info = try driver()
        info.link = inventory(info, record)
        info.settings[.dither] = false
        let text = try info.report()
        for hidden in [token, "Sample", String(driverID), "123456", "654321", "uuid", "seed"] {
            XCTAssertFalse(text.contains(hidden))
        }
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(decoded["dither"] as? Bool, false)
        XCTAssertEqual((decoded["current"] as? [String: Any])?["encoding"] as? String, "RGB")
        XCTAssertEqual((decoded["options"] as? [[String: Any]])?.count, 2)
    }

    @MainActor func testConfirmedChangeRequiresStableReadback() async throws {
        let old = SignalValue.panel(.dither, true), next = SignalValue.panel(.dither, false)
        var actual = old, writes = [SignalValue](), checks = 0
        let accepted = try await SignalTransaction.change(
            from: old, to: next, read: { actual },
            send: { previous, value in
                XCTAssertEqual(previous, actual)
                writes.append(value)
                actual = value
            },
            confirm: {
                XCTAssertGreaterThanOrEqual(checks, 2); return true
            }, pause: { checks += 1 })
        XCTAssertTrue(accepted)
        XCTAssertEqual(writes, [next])
    }

    @MainActor func testCancellationRollsBackBeforeReturning() async throws {
        let old = SignalValue.panel(.uniformity, true), next = SignalValue.panel(.uniformity, false)
        var actual = old, writes = [SignalValue]()
        let accepted = try await SignalTransaction.change(
            from: old, to: next, read: { actual },
            send: { previous, value in
                XCTAssertEqual(previous, actual)
                writes.append(value)
                actual = value
            }, confirm: { false }, pause: {})
        XCTAssertFalse(accepted)
        XCTAssertEqual(writes, [next, old])
        XCTAssertEqual(actual, old)
    }

    @MainActor func testNoWriteOnStaleConnectionAndNoSuccessForIgnoredCommand() async {
        let old = SignalValue.panel(.dither, true), next = SignalValue.panel(.dither, false)
        for stale in [true, false] {
            var writes = 0
            do {
                _ = try await SignalTransaction.change(
                    from: old, to: next, read: { stale ? nil : old },
                    send: { _, _ in writes += 1 },
                    confirm: {
                        XCTFail("Unverified"); return true
                    }, pause: {})
                XCTFail("Unverified")
            } catch {}
            XCTAssertEqual(writes, stale ? 0 : 1)
        }
    }

    @MainActor func testNeverClobberForeignChangesDuringConfirmation() async {
        let old = SignalValue.panel(.dither, true), next = SignalValue.panel(.dither, false)
        var actual = old, writes = 0
        do {
            _ = try await SignalTransaction.change(
                from: old, to: next, read: { actual },
                send: { _, value in
                    actual = value; writes += 1
                },
                confirm: {
                    actual = .panel(.uniformity, true); return false
                }, pause: {})
            XCTFail("Foreign selection")
        } catch {}
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(actual, .panel(.uniformity, true))
    }
}
