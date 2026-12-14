import AppKit
import CoreMedia
import CoreVideo
import QuartzCore
import ScreenCaptureKit
import XCTest

private struct Patch {
    let r: Int, g: Int, b: Int

    var color: NSColor {
        NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    func matches(_ pixel: UnsafePointer<UInt8>) -> Bool {
        abs(Int(pixel[2]) - r) < 20 && abs(Int(pixel[1]) - g) < 20 && abs(Int(pixel[0]) - b) < 20
    }
}

/// Keep only the count of expected colors seen in order. Never retain a
/// buffer or retain pixels, write an image, or add an audio output.
private final class StreamProbe: NSObject, SCStreamOutput {
    static let patches = [
        Patch(r: 75, g: 114, b: 165), Patch(r: 146, g: 89, b: 105),
        Patch(r: 70, g: 147, b: 105), Patch(r: 151, g: 131, b: 71),
    ]
    private let lock = NSLock()
    private var matched = 0
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return matched
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, sampleBuffer.dataReadiness == .ready,
            let info =
                (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
            let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
            let image = sampleBuffer.imageBuffer,
            CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
            CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess
        else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddress(image) else { return }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let row = CVPixelBufferGetBytesPerRow(image)
        guard width > 0, height > 0, row >= 4 * width else { return }
        let center = address.assumingMemoryBound(to: UInt8.self).advanced(by: (height / 2) * row + (width / 2) * 4)
        lock.lock()
        defer { lock.unlock() }
        if matched < Self.patches.count, Self.patches[matched].matches(center) { matched += 1 }
    }
}

@MainActor private final class DisplayClock: NSObject {
    var stamps: [CFTimeInterval] = []
    @objc func tick(_ link: CADisplayLink) {
        if link.timestamp > 0, link.timestamp > (stamps.last ?? 0) { stamps.append(link.timestamp) }
    }
}

/// Explicitly opt in. Capture is restricted to this process's exact panel;
/// never fall back to capturing a display or enumerating other apps' windows.
final class LiveStreamTests: XCTestCase {
    @MainActor func testOwnPanelStream() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["LUMADECK_BENCH"] == "stream")
        guard #available(macOS 14.4, *) else { throw XCTSkip("Own-process filtering requires macOS 14.4") }
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Capture permission was not previously granted")
        _ = NSApplication.shared
        let id = try XCTUnwrap(UInt32(env["LUMADECK_DISPLAY"] ?? ""))
        let screen = try XCTUnwrap(
            NSScreen.screens.first { $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 == id })
        let token = try XCTUnwrap(CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue())
        func stillConnected() -> Bool {
            guard screen.localizedName == env["LUMADECK_NAME"], CGDisplayIsActive(id) != 0,
                CGDisplayIsBuiltin(id) == 0, CGDisplayIsInMirrorSet(id) == 0,
                let live = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                CFEqual(live, token)
            else { return false }
            return NSScreen.screens.contains { s in
                guard let other = s.deviceDescription[.init("NSScreenNumber")] as? UInt32 else { return false }
                return CGDisplayIsBuiltin(other) != 0 && CGDisplayIsActive(other) != 0
                    && CGDisplayIsInMirrorSet(other) == 0
            }
        }
        try XCTSkipUnless(stillConnected(), "Selected external display changed")
        let frame = screen.visibleFrame
        let rect = NSRect(x: frame.maxX - 133, y: frame.minY + 24, width: 96, height: 54)
        let panel = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.isOpaque = true
        panel.colorSpace = .sRGB
        panel.backgroundColor = StreamProbe.patches[0].color
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(nanoseconds: 120_000_000)
        try XCTSkipUnless(
            panel.windowNumber > 0 && panel.isVisible
                && panel.screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32 == id)
        let own = try await SCShareableContent.currentProcess
        let window = try XCTUnwrap(
            own.windows.first {
                $0.windowID == CGWindowID(panel.windowNumber) && $0.owningApplication?.processID == getpid()
            })
        try XCTSkipUnless(stillConnected() && CGPreflightScreenCaptureAccess())
        let config = SCStreamConfiguration()
        config.width = 192
        config.height = 108
        config.queueDepth = 3
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        let stream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: window), configuration: config, delegate: nil)
        let probe = StreamProbe()
        try stream.addStreamOutput(
            probe, type: .screen, sampleHandlerQueue: DispatchQueue(label: "LumaDeck.Tests.Patch"))
        defer { try? stream.removeStreamOutput(probe, type: .screen) }
        let clock = DisplayClock()
        let link = screen.displayLink(target: clock, selector: #selector(DisplayClock.tick(_:)))
        let maximum = Float(max(1, screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        try await stream.startCapture()
        do {
            for (index, patch) in StreamProbe.patches.enumerated() {
                try XCTSkipUnless(
                    stillConnected() && panel.isVisible
                        && panel.screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32 == id)
                panel.backgroundColor = patch.color
                panel.display()
                try await Task.sleep(nanoseconds: 300_000_000)
                for _ in 0..<14 where probe.count <= index { try await Task.sleep(nanoseconds: 50_000_000) }
                guard probe.count > index else { XCTFail("Missing patch \(index+1)"); break }
            }
        } catch {
            try? await stream.stopCapture()
            throw error
        }
        try await stream.stopCapture()
        panel.orderOut(nil)
        link.invalidate()
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(probe.count, StreamProbe.patches.count)
        XCTAssertTrue(stillConnected())
        let samples = clock.stamps
        XCTAssertGreaterThan(samples.count, 10)
        if let first = samples.first, let last = samples.last, last > first {
            let mean = Double(samples.count - 1) / (last - first)
            let intervals = zip(samples.dropFirst(), samples).map(-).sorted()
            let median = 1 / intervals[intervals.count / 2]
            print(
                "STREAM confirmed", probe.count, "of", StreamProbe.patches.count,
                "own panel patches; removed", !panel.isVisible)
            print("DISPLAYLINK callbacks", samples.count, "mean Hz", mean, "median Hz", median, "maximum", maximum)
            XCTAssertTrue(mean.isFinite && mean > 5 && mean < Double(maximum) * 1.1)
        }
    }
}
