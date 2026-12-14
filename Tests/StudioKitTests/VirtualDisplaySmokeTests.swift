import AppKit
import XCTest
@testable import StudioKit

final class VirtualDisplaySmokeTests: XCTestCase {
    struct Size: Decodable, Equatable {
        let width, height, pixelsWide, pixelsHigh: Int
    }
    struct Device: Decodable, Equatable {
        let id: UInt32
        let main: Bool
        let size: Size?
        let refreshHz: Double?
    }

    // XCTest does not pump a regular AppKit event loop. A fresh client of
    // WindowServer can verify the desktop independently of cached display IDs.
    private func readDisplays() throws -> [Device] {
        let task = Process()
        let output = Pipe()
        task.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent(
            "LumaDeck")
        task.arguments = ["list", "--json"]
        task.standardOutput = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        return try JSONDecoder().decode([Device].self, from: data)
    }

    // Only opt in from a graphical session. macOS may mirror the new desktop.
    @MainActor func testTemporaryHiDPI() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LUMADECK_VIRTUAL_TEST"] == "1")
        _ = NSApplication.shared
        let controller = StudioController()
        defer { controller.stopAll() }
        let original = try readDisplays()
        let current = try XCTUnwrap(original.first(where: \.main))
        let size = try XCTUnwrap(current.size)
        let display = try controller.createVirtualDisplay(
            width: size.width, height: size.height,
            refresh: min(120, max(24, current.refreshHz ?? 60)))
        var newScreen: Device?
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 100_000_000)
            newScreen = try readDisplays().first { $0.id == display }
            if newScreen?.size != nil { break }
        }
        controller.removeVirtualDisplay(display)
        var restored = false
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if try readDisplays() == original { restored = true; break }
        }
        XCTAssertTrue(restored, "Original display list, mode or refresh rate changed")
        let mode = try XCTUnwrap(newScreen?.size)
        print("Virtual display", display, mode, "restored", restored)
        XCTAssertEqual(mode.width, size.width)
        XCTAssertEqual(mode.height, size.height)
        XCTAssertEqual(mode.pixelsWide, size.width * 2)
        XCTAssertEqual(mode.pixelsHigh, size.height * 2)
    }
}
