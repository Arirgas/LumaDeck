import AppKit
import CoreAudio
import XCTest
import ScreenCaptureKit
import DeckCore
import DeviceKit
import SignalBridge
@testable import LightKit

/// Interactive integration checks are opt-in. Match ID and name again before
/// each change. Never request capture privileges or include a user's windows.
final class ExternalDisplayTests: XCTestCase {
    @MainActor private func display(_ operation: String) throws -> Screen {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["LUMADECK_BENCH"] == operation)
        let id = try XCTUnwrap(UInt32(env["LUMADECK_DISPLAY"] ?? ""))
        _ = NSApplication.shared
        let live = Screen.all()
        let screen = try XCTUnwrap(live.first { $0.id == id && !$0.builtin && $0.active && $0.mirroredBy == 0 })
        XCTAssertTrue(screen.isCurrent)
        try XCTSkipUnless(
            screen.name == env["LUMADECK_NAME"]
                && live.contains(where: { $0.builtin && $0.active && $0.mirroredBy == 0 }))
        return screen
    }

    @MainActor func testReadOnly() async throws {
        let s = try display("read")
        let current = try XCTUnwrap(s.current)
        XCTAssertTrue(s.variants(current.size).contains(current))
        XCTAssertEqual(s.resolving(current), current)
        let status = try await CEC.link(s.id)
        print("LINK", String(decoding: try JSONEncoder().encode(status), as: UTF8.self))
        let all = Mapping.snapshot(Screen.all())
        try Mapping.validate(all, available: Set(all.map(\.key)))
        let peer = try XCTUnwrap(Screen.all().first { $0.builtin && $0.active })
        let frames = [s.key: s.bounds, peer.key: peer.bounds]
        let plan = try AdaptivePlan.positions(
            frames, rules: [Placement(target: peer.key, base: s.key, side: .leading)], primary: s.key)
        let other = try XCTUnwrap(plan[peer.key])
        XCTAssertEqual(other.point.x, -peer.bounds.width)
        XCTAssertEqual(other.point.y, ((s.bounds.height - peer.bounds.height) / 2).rounded())
        print("PLAN", s.bounds.size, peer.bounds.size, other.point)
        for option in s.modes {
            XCTAssertEqual(s.resolving(option), option)
            XCTAssertTrue(s.variants(option.size).contains(option))
        }
        var audio: AudioDeviceID = 0, rate = 0.0
        let result = LDAudioInspect(&audio, &rate)
        print("OUTPUT", result, rate, "MODE", current.id, "MODES", s.modes.count, "HDR", s.hdr)
        if result == noErr { XCTAssertGreaterThan(rate, 0); XCTAssertGreaterThan(audio, 0) }
    }

    @MainActor func testMildSoftwareEffects() async throws {
        let s = try display("light")
        let light = LightController()
        defer { light.restoreAll() }
        try XCTSkipIf(light.hasHardware(s.id))
        let prior = light.settings(s.id)
        let previous = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        var state = prior
        state.dimming = 0.025
        light.apply(state, for: s.id)
        try await Task.sleep(nanoseconds: 220_000_000)
        let overlay = NSApp.windows.first {
            !previous.contains($0.windowNumber) && $0.isVisible && $0.ignoresMouseEvents
                && abs($0.alphaValue - 0.025) < 0.001
                && $0.screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32 == s.id
        }
        XCTAssertNotNil(overlay)
        light.reset(s.id)
        XCTAssertFalse(overlay?.isVisible ?? false)
        XCTAssertEqual(light.settings(s.id), prior)
        print("OVERLAY", overlay != nil, "REMOVED", overlay?.isVisible == false)
        let access = TableAccess.display(s.id)
        guard let original = access.read(), original.validBaseline else { print("NO COLOR TABLE"); return }
        guard s.isCurrent else { throw DisplayError("Display changed") }
        state = prior
        state.temperature = 6400
        light.apply(state, for: s.id)
        try await Task.sleep(nanoseconds: 200_000_000)
        let changed = access.read()
        let message = light.notice(s.id)
        light.reset(s.id)
        let recovered = try XCTUnwrap(access.read())
        print(
            "CURVE CHANGED", changed.map { !original.matches($0) } ?? false, "RESTORED", original.matches(recovered),
            "NOTICE", message ?? "none")
        XCTAssertTrue(original.matches(recovered))
        XCTAssertNil(light.notice(s.id))
    }

    @MainActor func testOnlyOwnPattern() async throws {
        let s = try display("pattern")
        try XCTSkipUnless(CGPreflightScreenCaptureAccess())
        let screen = try XCTUnwrap(
            NSScreen.screens.first { $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 == s.id })
        let rect = NSRect(x: screen.visibleFrame.maxX - 198, y: screen.visibleFrame.minY + 30, width: 160, height: 90)
        let panel = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true; panel.hasShadow = false; panel.hidesOnDeactivate = false
        panel.backgroundColor = NSColor(srgbRed: 0.03, green: 0.7, blue: 0.66, alpha: 1)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(panel.screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32, s.id)
        guard #available(macOS 14.4, *) else { throw XCTSkip("Own-process filtering requires macOS 14.4") }
        let available = try await SCShareableContent.currentProcess
        let own = try XCTUnwrap(
            available.windows.first {
                $0.owningApplication?.processID == getpid() && $0.windowID == CGWindowID(panel.windowNumber)
            })
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let config = SCStreamConfiguration()
        panel.colorSpace = .sRGB; config.colorSpaceName = CGColorSpace.sRGB
        config.width = 320; config.height = 180; config.showsCursor = false; config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let pixel = NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(
            .sRGB)
        let color = try XCTUnwrap(pixel)
        print("WINDOW", image.width, image.height, "RGB", color.redComponent, color.greenComponent, color.blueComponent)
        XCTAssertGreaterThan(color.greenComponent, 0.5)
        XCTAssertLessThan(color.redComponent, 0.3)
    }

    @MainActor func testPreviewRefresh() async throws {
        let s = try display("rate")
        let old = try XCTUnwrap(s.current)
        let new = try XCTUnwrap(s.variants(old.size).first { abs($0.hz - 60) < 0.2 })
        try XCTSkipUnless(old.hz > 100 && s.hdr == 0)
        try await preview(s, old: old, new: new)
    }

    @MainActor func testScaledDesktop() async throws {
        let s = try display("resolution")
        let old = try XCTUnwrap(s.current)
        try XCTSkipUnless(old.size == PixelSize(1920, 1080, 3840, 2160) && old.hz == 120 && s.hdr == 0)
        guard let new = s.modes.first(where: { $0.size == PixelSize(2560, 1440, 5120, 2880) && $0.hz == 120 }) else {
            throw XCTSkip("No 2560×1440 HiDPI at 120 Hz")
        }
        try await preview(s, old: old, new: new)
    }

    @MainActor func testSingleDensity() async throws {
        let s = try display("density")
        let old = try XCTUnwrap(s.current)
        try XCTSkipUnless(old.size == PixelSize(1920, 1080, 3840, 2160) && old.hz == 120 && s.hdr == 0)
        guard let new = s.modes.first(where: { $0.size == PixelSize(1920, 1080, 1920, 1080) && $0.hz == 120 }) else {
            throw XCTSkip("No single density mode at 120 Hz")
        }
        try await preview(s, old: old, new: new)
    }

    @MainActor private func preview(_ s: Screen, old: Mode, new: Mode) async throws {
        try XCTSkipUnless(
            s.isCurrent && s.mirroredBy == 0
                && Screen.all().contains(where: { $0.active && $0.builtin && $0.mirroredBy == 0 && $0.isCurrent }))
        let before = Mapping.snapshot(Screen.all())
        let change = [Mapping(key: s.key, mode: new, origin: Position(s.bounds.origin))]
        let rollback = try DisplayRollback(before: before, changing: change, arrange: false)
        var restored = false
        defer { if !restored { try? rollback.restore() } }
        try Changes.apply(change, screens: Screen.all(), preview: true, arrange: false)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let trial = Screen.all().first { $0.key == s.key }
        print("REFRESH", old.hz, trial?.current?.hz ?? 0, "SIZE", trial?.current?.size.detail ?? "-")
        try rollback.restore()
        restored = true
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let now = Screen.all()
        print("RESTORED", now.first { $0.key == s.key }?.current?.hz ?? 0)
        XCTAssertTrue(ModeMatching.sameLayout(before, Mapping.snapshot(now)))
        XCTAssertEqual(trial?.current?.hz, new.hz)
        XCTAssertEqual(trial?.current?.size, new.size)
        XCTAssertEqual(now.first { $0.key == s.key }?.hdr, s.hdr)
    }

    @MainActor func testBriefHDR() async throws {
        let s = try display("hdr")
        try XCTSkipUnless(s.hdr == 0)
        let before = Mapping.snapshot(Screen.all())
        var restored = false
        defer { if !restored && s.isCurrent { try? Changes.hdr(s.id, enabled: false) } }
        try Changes.hdr(s.id, enabled: true)
        try await Task.sleep(nanoseconds: 2_600_000_000)
        let trial = Screen.all().first { $0.key == s.key }
        print("HDR", trial?.hdr ?? -1, "EDR", trial?.edr ?? -1, "HZ", trial?.current?.hz ?? 0)
        guard s.isCurrent else { throw DisplayError("Display disconnected") }
        try Changes.hdr(s.id, enabled: false)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let now = Screen.all()
        restored = now.first { $0.key == s.key }?.hdr == 0
        print("SDR RESTORED", restored)
        XCTAssertTrue(restored)
        XCTAssertTrue(ModeMatching.sameLayout(before, Mapping.snapshot(now)))
        XCTAssertEqual(trial?.hdr, 1)
    }
}

extension ExternalDisplayTests {
    @MainActor func testIdleSleepLease() async throws {
        _ = try display("idle")
        let lock = IdleGuard()
        defer { try? lock.set(false) }
        try lock.set(true)
        try lock.set(true)
        XCTAssertTrue(lock.held)
        try await Task.sleep(nanoseconds: 500_000_000)
        try lock.set(false)
        XCTAssertFalse(lock.held)
        print("IDLE RELEASED", !lock.held)
    }
}

extension ExternalDisplayTests {
    /// Build and cancel a Quartz transaction for every mode. There is no
    /// CGCompleteDisplayConfiguration call in this check. This tests staging
    /// only, not cable re-training or the physical image.
    @MainActor func testDryRunAllModes() async throws {
        let s = try display("dry")
        let prior = Mapping.snapshot(Screen.all())
        let raw = try XCTUnwrap(
            CGDisplayCopyAllDisplayModes(
                s.id, [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary) as? [CGDisplayMode])
        var count = 0
        for mode in s.modes {
            let item = try XCTUnwrap(
                raw.first {
                    $0.ioDisplayModeID == mode.systemID && $0.width == mode.size.width
                        && $0.pixelWidth == mode.size.pixelsWide
                        && Int(($0.refreshRate * 100).rounded()) == mode.hundredths
                })
            guard s.isCurrent else { throw DisplayError("Display changed") }
            var ctx: CGDisplayConfigRef?
            let begin = CGBeginDisplayConfiguration(&ctx)
            guard begin == .success, let ctx else { throw DisplayError("Failed to prepare configuration") }
            let accepted = CGConfigureDisplayWithDisplayMode(ctx, s.id, item, nil)
            let cancelled = CGCancelDisplayConfiguration(ctx)
            guard cancelled == .success else { throw DisplayError("Failed to cancel configuration") }
            if accepted == .success { count += 1 }
        }
        let now = Screen.all()
        XCTAssertTrue(ModeMatching.sameLayout(prior, Mapping.snapshot(now)))
        XCTAssertEqual(s.hdr, now.first(where: { $0.key == s.key })?.hdr)
        XCTAssertEqual(count, s.modes.count)
        print("DRY RUN", count, "of", s.modes.count, "staged and cancelled")
    }
    @MainActor func testOfflineHDMI() async throws {
        let screen = try display("audio")
        var output: AudioDeviceID = 0, rate = 0.0
        try XCTSkipUnless(LDAudioInspect(&output, &rate) == noErr)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var stored: Unmanaged<CFString>?
        var length = UInt32(MemoryLayout.size(ofValue: stored))
        try XCTSkipUnless(AudioObjectGetPropertyData(output, &address, 0, nil, &length, &stored) == noErr)
        let actual = try XCTUnwrap(stored).takeRetainedValue() as String
        try XCTSkipUnless(actual.caseInsensitiveCompare(screen.name) == .orderedSame && (8000...384000).contains(rate))
        let controls = LDAudioControls(volume: 0.5, balance: 0, bass: 0, mid: 0, treble: 0)
        let engine = try XCTUnwrap(LDAudioCreate(rate, controls))
        defer { XCTAssertEqual(LDAudioDestroy(engine), noErr) }
        var source = [Float]()
        for frame in 0..<Int(rate) {
            let t = Double(frame) / rate
            source.append(Float(sin(t * 2 * Double.pi * 440)) * 0.5)
            source.append(Float(sin(t * 2 * Double.pi * 880)) * 0.25)
        }
        var result = [Float](repeating: .nan, count: source.count)
        source.withUnsafeMutableBytes { src in
            result.withUnsafeMutableBytes { dst in
                var input = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(src.count), mData: src.baseAddress))
                var out = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(dst.count), mData: dst.baseAddress))
                XCTAssertTrue(LDAudioRender(engine, &input, &out))
            }
        }
        XCTAssertTrue(result.allSatisfy { $0.isFinite })
        let peak = LDAudioPeak(engine)
        XCTAssertGreaterThan(peak, 0.01)
        XCTAssertLessThan(peak, 0.5)
        print("OFFLINE HDMI", actual, rate, "frames", result.count / 2, "peak", peak)
    }
}
