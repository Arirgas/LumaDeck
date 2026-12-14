import AppKit
import Metal
import QuartzCore

/// DisplayServices is optional. Do not write a brightness value to probe capability.
struct PanelBrightness {
    private typealias Reader = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Writer = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias Supports = @convention(c) (CGDirectDisplayID) -> Bool
    private let read: Reader
    private let write: Writer
    private let canAdjust: Supports?

    static let shared = PanelBrightness()

    private init?() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let library = dlopen(path, RTLD_LOCAL | RTLD_LAZY),
            let get = dlsym(library, "DisplayServicesGetBrightness"),
            let set = dlsym(library, "DisplayServicesSetBrightness")
        else { return nil }
        read = unsafeBitCast(get, to: Reader.self)
        write = unsafeBitCast(set, to: Writer.self)
        canAdjust = dlsym(library, "DisplayServicesCanChangeBrightness").map {
            unsafeBitCast($0, to: Supports.self)
        }
    }

    func brightness(_ id: CGDirectDisplayID) -> Double? {
        guard canAdjust?(id) != false else { return nil }
        var value: Float = .nan
        guard read(id, &value) == 0, (0...1).contains(value) else { return nil }
        return Double(value)
    }

    func set(_ level: Double, for id: CGDirectDisplayID) -> Bool {
        guard (0...1).contains(level), canAdjust?(id) != false else { return false }
        return write(id, Float(level)) == 0
    }
}

struct TableAccess {
    var read: () -> RGBTransferTable?
    var write: (RGBTransferTable) -> Bool

    static func display(_ id: CGDirectDisplayID) -> Self {
        Self(
            read: {
                let capacity = CGDisplayGammaTableCapacity(id)
                guard (2...65536).contains(capacity) else { return nil }
                var red = [Float](repeating: 0, count: Int(capacity))
                var green = red, blue = red, count: UInt32 = 0
                guard CGGetDisplayTransferByTable(id, capacity, &red, &green, &blue, &count) == .success,
                    (2...capacity).contains(count)
                else { return nil }
                let n = Int(count)
                return RGBTransferTable(
                    red: Array(red.prefix(n)), green: Array(green.prefix(n)), blue: Array(blue.prefix(n)))
            },
            write: { table in
                CGSetDisplayTransferByTable(id, UInt32(table.red.count), table.red, table.green, table.blue) == .success
            })
    }
}

/// A temporary claim on one display's transfer table. Never reset every display globally.
struct TableSession {
    enum Failure: Error, Equatable { case unavailable, replaced, rejected, restoreFailed }
    let access: TableAccess
    private(set) var original: RGBTransferTable?
    private var lastApplied: RGBTransferTable?
    private var lastRequest: RGBTransferTable?

    init(access: TableAccess) {
        self.access = access
    }

    mutating func update(_ settings: LightSettings, headroom: Double) throws {
        if !settings.hasColor && min(headroom, settings.boost) <= 1 {
            try restore()
            return
        }
        guard let current = access.read() else { throw Failure.unavailable }
        if let lastApplied, !current.matches(lastApplied) {
            clear()
            throw Failure.replaced
        }
        let base = original ?? current
        guard base.validBaseline else { throw Failure.unavailable }
        let next = base.adjusted(settings, headroom: headroom)
        if let lastRequest, next.matches(lastRequest) { return }
        guard access.write(next) else { throw Failure.rejected }
        original = base
        lastRequest = next
        // Confirm the values read back from CoreGraphics, including any resampling.
        guard let result = access.read() else {
            lastApplied = nil
            try restore()
            throw Failure.unavailable
        }
        lastApplied = result
        // Some drivers accept writes but return a clamped, unchanged or corrupt table.
        guard result.approximates(next) else {
            try restore()
            throw Failure.rejected
        }
    }

    mutating func restore() throws {
        guard let original else { return }
        if let lastApplied {
            guard let current = access.read() else { throw Failure.restoreFailed }
            if !current.matches(lastApplied) {
                clear()
                throw Failure.replaced
            }
        }
        guard access.write(original) else { throw Failure.restoreFailed }
        guard let restored = access.read(), restored.matches(original, tolerance: 0.002) else {
            throw Failure.restoreFailed
        }
        clear()
    }

    private mutating func clear() {
        original = nil
        lastApplied = nil
        lastRequest = nil
    }
}

extension RGBTransferTable {
    func approximates(_ request: Self) -> Bool {
        func similar(_ observed: [Float], _ expected: [Float]) -> Bool {
            guard observed.count >= 2, expected.count >= 2 else { return false }
            for (index, sample) in observed.enumerated() {
                let position = Double(index) * Double(expected.count - 1) / Double(observed.count - 1)
                let lower = Int(position)
                let upper = min(expected.count - 1, lower + 1)
                let linear = expected[lower] + (expected[upper] - expected[lower]) * Float(position - Double(lower))
                guard abs(sample - linear) < 0.01 else { return false }
            }
            return true
        }
        return similar(red, request.red) && similar(green, request.green) && similar(blue, request.blue)
    }
}

/// A click-through, nonactivating surface. AppKit screen coordinates are global.
@MainActor
final class EffectPanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hasShadow = false
        isOpaque = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        backgroundColor = .clear
        isExcludedFromWindowsMenu = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        setAccessibilityElement(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Keep EDR active without overlaying desktop content with an opaque white frame.
/// Only the corner marker needs Metal rendering. The table applies the actual gain.
@MainActor
final class HeadroomRequest {
    private let panel: EffectPanel
    private let layer = CAMetalLayer()
    private let queue: MTLCommandQueue

    init?(screen: NSScreen) {
        guard let device = MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue(),
            let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        else { return nil }
        self.queue = queue
        let rect = Self.corner(screen)
        panel = EffectPanel(frame: rect)
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = space
        layer.wantsExtendedDynamicRangeContent = true
        layer.isOpaque = false
        layer.drawableSize = CGSize(width: 2, height: 2)
        let view = NSView(frame: NSRect(origin: .zero, size: rect.size))
        view.layer = layer
        view.wantsLayer = true
        panel.contentView = view
        panel.orderFrontRegardless()
    }

    private static func corner(_ screen: NSScreen) -> NSRect {
        NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 1, height: 1)
    }

    func present(on screen: NSScreen) -> Bool {
        let target = Self.corner(screen)
        if panel.frame != target { panel.setFrame(target, display: false) }
        guard let buffer = queue.makeCommandBuffer(), let drawable = layer.nextDrawable() else { return false }
        let pass = MTLRenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = drawable.texture
        attachment.loadAction = .clear
        attachment.storeAction = .store
        let white = min(2, Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue))
        attachment.clearColor = MTLClearColor(red: white, green: white, blue: white, alpha: 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        return true
    }

    func stop() { panel.orderOut(nil) }
}
