import AppKit
import CoreImage
import ScreenCaptureKit
import XCTest

@testable import StudioKit

final class LocalPictureTests: XCTestCase {
    // Opt in from a logged-in GUI session with pre-existing permission.
    // The test never enumerates shareable desktop content or requests access.
    @MainActor
    func testOwnWindowPicture() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LUMADECK_LOCAL_PICTURE_TEST"] == "1")
        guard #available(macOS 14.4, *) else { throw XCTSkip("Current-process filter requires macOS 14.4") }
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "No prior screen recording permission")
        _ = NSApplication.shared
        let box = CGRect(x: 0, y: 0, width: 160, height: 90)
        let source = NSWindow(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
        source.isReleasedWhenClosed = false
        source.ignoresMouseEvents = true
        source.hasShadow = false
        source.colorSpace = .sRGB
        source.isOpaque = true
        source.backgroundColor = NSColor(srgbRed: 0.03, green: 0.7, blue: 0.66, alpha: 1)
        if let frame = NSScreen.main?.visibleFrame {
            source.setFrameOrigin(CGPoint(x: frame.minX + 14, y: frame.minY + 14))
        }
        source.orderFrontRegardless()
        defer { source.close() }
        source.display()
        CATransaction.flush()
        let number = try XCTUnwrap(CGWindowID(exactly: source.windowNumber))
        guard number != 0 else { throw XCTSkip("Window unavailable") }
        let pid = ProcessInfo.processInfo.processIdentifier
        var match: SCWindow?
        for _ in 0..<10 {
            let mine = try await SCShareableContent.currentProcess
            match = mine.windows.first { $0.windowID == number && $0.owningApplication?.processID == pid }
            if match != nil { break }
            try await Task.sleep(for: .milliseconds(45))
        }
        let ownWindow = try XCTUnwrap(match, "The private test window is not available in this GUI session")
        XCTAssertEqual(ownWindow.windowID, number)
        let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
        let request = try CaptureRequest(
            kind: .window, display: 0, target: 0, occupied: [], fps: 30,
            cursor: false, hdr: false, effects: VideoEffects())
        var failure: Error?
        let session = try CaptureSession(
            request: request, filter: filter, target: nil, title: "LumaDeck · Test", offset: 0,
            onFailure: { failure = $0 })
        let picture = session.window
        let canvas = picture.canvas
        picture.ignoresMouseEvents = true
        picture.contentMinSize = CGSize(width: 128, height: 72)
        picture.setContentSize(CGSize(width: 208, height: 117))
        var closed = false
        defer { if !closed { session.close() } }
        try await session.stream.startCapture()
        for _ in 0..<35 {
            if canvas.frameBuffer != nil || failure != nil { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        if let failure { throw failure }
        let buffer = try XCTUnwrap(canvas.frameBuffer, "Missing local frame")
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(buffer), kCVPixelFormatType_32BGRA)
        let image = CIImage(cvPixelBuffer: buffer)
        let pixel = try sample(image)
        XCTAssertEqual(pixel[0], 0.03, accuracy: 0.06)
        XCTAssertEqual(pixel[1], 0.7, accuracy: 0.06)
        XCTAssertEqual(pixel[2], 0.66, accuracy: 0.06)
        picture.orderFrontRegardless()
        picture.display()
        XCTAssertTrue(picture.isVisible)
        XCTAssertEqual(session.pointer.mode, .disabled)
        session.toggleFreeze()
        XCTAssertTrue(session.frozen, session.freezeError ?? "No still")
        var transformed = VideoEffects()
        transformed.crop = FrameMargins(top: 0.1, bottom: 0.1, left: 0.1, right: 0.1)
        transformed.mirrored = true
        transformed.flipVertical = true
        transformed.chain = [FilterStep(.invert)]
        session.effects = transformed
        XCTAssertTrue(canvas.effects.mirrored)
        XCTAssertTrue(canvas.effects.flipVertical)
        XCTAssertEqual(canvas.effects.crop, transformed.crop)
        let result = canvas.effects.apply(to: image, colorSpace: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        XCTAssertLessThan(result.extent.width, image.extent.width)
        XCTAssertGreaterThan(try sample(result)[0], 0.8)
        canvas.draw()
        session.toggleFreeze()
        XCTAssertFalse(session.frozen)
        source.backgroundColor = NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)
        source.display()
        CATransaction.flush()
        var receivedUpdate = false
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(35))
            if let frame = canvas.frameBuffer, try sample(CIImage(cvPixelBuffer: frame))[0] > 0.75 {
                receivedUpdate = true
                break
            }
        }
        XCTAssertTrue(receivedUpdate, "The source color change did not reach the live stream")
        XCTAssertNil(failure)
        session.close()
        closed = true
        XCTAssertFalse(picture.isVisible)
        XCTAssertNil(canvas.frameBuffer)
        XCTAssertEqual(session.pointer.mode, .disabled)
    }

    private func sample(_ image: CIImage) throws -> [Float] {
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var channels = [Float](repeating: 0, count: 4)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        context.render(
            image, toBitmap: &channels, rowBytes: 16,
            bounds: CGRect(x: floor(image.extent.midX), y: floor(image.extent.midY), width: 1, height: 1),
            format: .RGBAf, colorSpace: color)
        return channels
    }
}
