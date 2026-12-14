import AppKit
import CoreImage
import MetalKit
import ScreenCaptureKit
import LumaLanguage

enum VideoTurn: Int, CaseIterable, Codable {
    case none = 0, right = 90, inverted = 180, left = 270
    var swapsAxes: Bool { self == .right || self == .left }
    var orientation: CGImagePropertyOrientation {
        switch self {
        case .none: return .up
        case .right: return .right
        case .inverted: return .down
        case .left: return .left
        }
    }
}

enum VideoFit: String, CaseIterable, Codable {
    case fit = "Вписать", fill = "Заполнить", stretch = "Растянуть"
}

struct VideoEffects: Codable {
    var turn: VideoTurn = .none
    var fit = VideoFit.fit
    var crop = FrameMargins()
    var mask = FrameMargins()
    var nearest = false
    var grid = FrameGrid.none
    var mirrored = false
    var flipVertical = false
    var opacity = 1.0
    var zoom = 1.0
    var panX = 0.0
    var panY = 0.0
    var keystone = 0.0
    var saturation = 1.0
    var contrast = 1.0
    var sharpen = 0.0
    var exposure = 0.0
    var hue = 0.0
    var gamma = 1.0
    var temperature = 6500.0
    var lut: CubeLUT?
    var moreLUTs: [CubeLUT] = []
    var chain: [FilterStep] = []
    var blend = VideoBlend.off
    var blendAmount = 1.0

    func apply(to source: CIImage, colorSpace: CGColorSpace) -> CIImage {
        let visible = crop.cropped(source)
        // Mask before neighborhood filters, then restore exact black edges.
        var image = mask.masked(visible)
        let original = image
        if exposure != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure]) }
        if gamma != 1 { image = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": gamma]) }
        if temperature != 6500 {
            image = image.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: temperature, y: 0),
                ])
        }
        if hue != 0 {
            image = image.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: hue * .pi / 180])
        }
        if saturation != 1 || contrast != 1 {
            image = image.applyingFilter(
                "CIColorControls",
                parameters: [
                    kCIInputSaturationKey: saturation, kCIInputContrastKey: contrast,
                ])
        }
        if sharpen > 0 {
            image = image.clampedToExtent()
                .applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: sharpen])
                .cropped(to: visible.extent)
        }
        for step in chain where step.enabled {
            image = step.filter.apply(step.intensity, to: image)
        }
        image = blend.applied(to: image, original: original, intensity: blendAmount)
        for lut in [lut].compactMap({ $0 }) + moreLUTs {
            image = image.applyingFilter(
                "CIColorCubeWithColorSpace",
                parameters: [
                    "inputCubeDimension": lut.dimension,
                    "inputCubeData": lut.data,
                    "inputColorSpace": colorSpace,
                ])
        }
        image = mask.masked(image)
        if turn != .none { image = image.oriented(turn.orientation) }
        if mirrored { image = image.oriented(.upMirrored) }
        if flipVertical { image = image.oriented(.downMirrored) }
        if keystone != 0 {
            let frame = image.extent
            let top = max(0, keystone) * frame.width / 2
            let bottom = max(0, -keystone) * frame.width / 2
            image = image.applyingFilter(
                "CIPerspectiveTransform",
                parameters: [
                    "inputTopLeft": CIVector(x: frame.minX + top, y: frame.maxY),
                    "inputTopRight": CIVector(x: frame.maxX - top, y: frame.maxY),
                    "inputBottomLeft": CIVector(x: frame.minX + bottom, y: frame.minY),
                    "inputBottomRight": CIVector(x: frame.maxX - bottom, y: frame.minY),
                ]
            ).cropped(to: frame)
        }
        return image
    }

    func composite(_ source: CIImage, in bounds: CGRect) -> CIImage {
        let base = CIImage(color: .black).cropped(to: bounds)
        let transform = transform(source: source.extent, bounds: bounds)
        let scaled = (nearest ? source.samplingNearest() : source).transformed(by: transform)
        let frame = scaled.extent.intersection(bounds)
        let output = scaled.composited(over: base).cropped(to: bounds)
        return grid.overlay(on: output, rect: frame)
    }

    /// The Metal texture starts at top left. Core Image starts at bottom left.
    func transform(source: CGRect, bounds: CGRect) -> CGAffineTransform {
        let w = bounds.width / source.width, h = bounds.height / source.height
        let ratio = fit == .fill ? max(w, h) : min(w, h)
        let sx = zoom * (fit == .stretch ? w : ratio)
        let sy = zoom * (fit == .stretch ? h : ratio)
        let dx = panX * max(0, source.width * sx - bounds.width) / 2
        let dy = panY * max(0, source.height * sy - bounds.height) / 2
        return CGAffineTransform(translationX: bounds.midX - dx, y: bounds.midY - dy)
            .scaledBy(x: sx, y: -sy)
            .translatedBy(x: -source.midX, y: -source.midY)
    }
}

@MainActor
final class PreviewCanvas: MTKView {
    private let queue: MTLCommandQueue
    private let context: CIContext
    private let outputSpace: CGColorSpace
    private let lutSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var effects = VideoEffects() { didSet { needsDisplay = true } }
    private var still: CIImage? { didSet { needsDisplay = true } }
    var frameBuffer: CVPixelBuffer? { didSet { if still == nil { needsDisplay = true } } }

    /// Retain an independent still. Keeping a second ScreenCaptureKit
    /// IOSurface indefinitely can exhaust its three-frame queue.
    func freeze() -> Bool {
        guard let frameBuffer else { return false }
        let frame = CIImage(cvPixelBuffer: frameBuffer)
        guard
            let copy = context.createCGImage(
                frame, from: frame.extent, format: .RGBAh,
                colorSpace: outputSpace, deferred: false)
        else { return false }
        still = CIImage(cgImage: copy)
        return true
    }

    func resume() { still = nil }

    init(gpu: MTLDevice?, hdr: Bool) throws {
        guard let gpu, let queue = gpu.makeCommandQueue() else {
            throw StudioError(
                L10n.text(
                    "Для просмотра требуется графический процессор с поддержкой Metal.",
                    "Preview requires a GPU that supports Metal."))
        }
        self.queue = queue
        outputSpace = CGColorSpace(name: hdr ? CGColorSpace.extendedLinearDisplayP3 : CGColorSpace.sRGB)!
        context = CIContext(
            mtlCommandQueue: queue, options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])
        super.init(frame: .zero, device: gpu)
        colorPixelFormat = hdr ? .rgba16Float : .bgra8Unorm
        colorspace = outputSpace
        if hdr {
            guard let metal = layer as? CAMetalLayer else {
                throw StudioError(
                    L10n.text(
                        "Metal не предоставил слой с поддержкой HDR.", "Metal couldn’t create an HDR display layer."))
            }
            metal.wantsExtendedDynamicRangeContent = true
        }
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        autoresizingMask = [.width, .height]
    }

    required init(coder: NSCoder) { fatalError("Unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        guard let drawable = currentDrawable, let command = queue.makeCommandBuffer() else {
            return
        }
        let bounds = CGRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
        let source = still ?? frameBuffer.map { CIImage(cvPixelBuffer: $0) }
        let image =
            source.map { effects.composite(effects.apply(to: $0, colorSpace: lutSpace), in: bounds) }
            ?? CIImage(color: .black).cropped(to: bounds)
        context.render(image, to: drawable.texture, commandBuffer: command, bounds: bounds, colorSpace: outputSpace)
        command.present(drawable)
        command.commit()
    }

    weak var selector: CropSelection?
    weak var pointer: PointerRelay?
    var pictureMenu: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        pictureMenu?()
    }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        guard window?.acceptsMouseMovedEvents == true else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseDown(with event: NSEvent) {
        if pointer?.handle(event) == true { return }
        if event.clickCount == 2 && window?.styleMask.contains(.titled) == false {
            window?.close()
        } else {
            super.mouseDown(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) {
        if pointer?.handle(event) != true { super.mouseUp(with: event) }
    }
    override func mouseDragged(with event: NSEvent) {
        if pointer?.handle(event) != true { super.mouseDragged(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {
        if pointer?.handle(event) != true { super.rightMouseDown(with: event) }
    }
    override func rightMouseUp(with event: NSEvent) {
        if pointer?.handle(event) != true { super.rightMouseUp(with: event) }
    }
    override func rightMouseDragged(with event: NSEvent) {
        if pointer?.handle(event) != true { super.rightMouseDragged(with: event) }
    }
    override func otherMouseDown(with event: NSEvent) {
        if pointer?.handle(event) != true { super.otherMouseDown(with: event) }
    }
    override func otherMouseUp(with event: NSEvent) {
        if pointer?.handle(event) != true { super.otherMouseUp(with: event) }
    }
    override func otherMouseDragged(with event: NSEvent) {
        if pointer?.handle(event) != true { super.otherMouseDragged(with: event) }
    }
    override func mouseEntered(with event: NSEvent) {
        if pointer?.handle(event) != true { super.mouseEntered(with: event) }
    }
    override func mouseMoved(with event: NSEvent) {
        if pointer?.handle(event) != true { super.mouseMoved(with: event) }
    }
    override func scrollWheel(with event: NSEvent) {
        if pointer?.handle(event) != true { super.scrollWheel(with: event) }
    }

}

@MainActor
final class PreviewPanel: NSWindow {
    let canvas: PreviewCanvas
    private let nativeAspect: NSSize
    var snapSize = false
    var changingFullScreen = false

    func setPixelScale(_ factor: CGFloat) {
        guard let screen, factor > 0 else { return }
        let crop = canvas.effects.crop.visible(in: CGRect(origin: .zero, size: nativeAspect))
        let size = canvas.effects.turn.swapsAxes ? CGSize(width: crop.height, height: crop.width) : crop.size
        let visible = screen.visibleFrame
        let title = max(0, frame.height - contentRect(forFrameRect: frame).height)
        let ratio = min(
            factor / max(1, screen.backingScaleFactor), visible.width / size.width,
            max(1, visible.height - title) / size.height)
        let box = CGRect(x: 0, y: 0, width: size.width * ratio, height: size.height * ratio)
        var newFrame = frameRect(forContentRect: box)
        newFrame.origin.x = max(visible.minX, min(visible.maxX - newFrame.width, frame.midX - newFrame.width / 2))
        newFrame.origin.y = max(visible.minY, min(visible.maxY - newFrame.height, frame.midY - newFrame.height / 2))
        setFrame(newFrame, display: true)
    }

    func snapIfNeeded() {
        guard snapSize, !NSEvent.modifierFlags.contains(.command), let screen else { return }
        let frameSize = contentRect(forFrameRect: frame).size
        let crop = canvas.effects.crop.visible(in: CGRect(origin: .zero, size: nativeAspect))
        let width = canvas.effects.turn.swapsAxes ? crop.height : crop.width
        let scale = frameSize.width * screen.backingScaleFactor / width
        let snapped = (scale * 4).rounded() / 4
        guard snapped > 0, abs(snapped - scale) <= 0.05 else { return }
        setContentSize(NSSize(width: frameSize.width * snapped / scale, height: frameSize.height * snapped / scale))
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if let selector = canvas.selector { selector.finish(); return }
        if let pointer = canvas.pointer, pointer.mode != .disabled {
            pointer.disable()
        } else if styleMask.contains(.fullScreen), !changingFullScreen {
            toggleFullScreen(nil)
        } else if !changingFullScreen {
            close()
        }
    }

    func updateEffects(_ effects: VideoEffects) {
        let rotate = effects.turn.swapsAxes != canvas.effects.turn.swapsAxes
        let cropChanged = canvas.effects.crop != effects.crop
        canvas.effects = effects
        guard styleMask.contains(.titled), !styleMask.contains(.fullScreen), !changingFullScreen else { return }
        alphaValue = effects.opacity
        // Fill and stretch allow arbitrary panel aspect ratios. Fit returns
        // to the source ratio on the next resize, to avoid clipping.
        let cropped = effects.crop.visible(in: CGRect(origin: .zero, size: nativeAspect)).size
        let aspect = effects.turn.swapsAxes ? NSSize(width: cropped.height, height: cropped.width) : cropped
        contentAspectRatio = effects.fit == .fit ? aspect : .zero
        guard rotate || (cropChanged && effects.fit == .fit && styleMask.contains(.resizable)) else { return }
        let oldSize = contentRect(forFrameRect: frame).size
        var rotated = NSSize(width: oldSize.height, height: oldSize.width)
        if cropChanged && effects.fit == .fit {
            let ratio = max(oldSize.width, oldSize.height) / max(aspect.width, aspect.height)
            rotated = NSSize(width: aspect.width * ratio, height: aspect.height * ratio)
        }
        let rect = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let scale = min(1, rect.width / max(1, rotated.width), (rect.height - 44) / max(1, rotated.height))
        let fit = NSSize(width: rotated.width * scale, height: rotated.height * scale)
        let minScale = min(1, 200 / max(fit.width, fit.height))
        contentMinSize = NSSize(width: minScale * fit.width, height: minScale * fit.height)
        var newFrame = frameRect(forContentRect: NSRect(origin: .zero, size: fit))
        newFrame.origin.x = max(rect.minX, min(rect.maxX - newFrame.width, frame.midX - newFrame.width / 2))
        newFrame.origin.y = max(rect.minY, min(rect.maxY - newFrame.height, frame.midY - newFrame.height / 2))
        setFrame(newFrame, display: true)
    }

    init(size: VideoSize, target: NSScreen?, hdr: Bool, offset: Int) throws {
        canvas = try PreviewCanvas(gpu: MTLCreateSystemDefaultDevice(), hdr: hdr)
        let maxWidth = min(520, (NSScreen.main?.visibleFrame.width ?? 1000) * 0.7)
        let maxHeight = min(440, (NSScreen.main?.visibleFrame.height ?? 800) * 0.7)
        let scale = min(maxWidth / CGFloat(size.width), maxHeight / CGFloat(size.height))
        let fit = NSSize(width: scale * CGFloat(size.width), height: scale * CGFloat(size.height))
        nativeAspect = NSSize(width: size.width, height: size.height)
        let style: NSWindow.StyleMask =
            target == nil ? [.titled, .closable, .resizable, .miniaturizable] : [.borderless]
        super.init(
            contentRect: NSRect(origin: .zero, size: fit), styleMask: style,
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        tabbingIdentifier = "LumaDeck.PiP"
        backgroundColor = .black
        level = target == nil ? .floating : .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = target == nil
        contentView = canvas
        title = L10n.text("LumaDeck · Картинка в картинке", "LumaDeck · Picture in Picture")
        if let target {
            setFrame(target.frame, display: true)
        } else {
            contentAspectRatio = fit
            contentMinSize = NSSize(width: fit.width * 0.4, height: fit.height * 0.4)
            let destination =
                hdr
                ? NSScreen.screens.first { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 }
                : NSScreen.main
            if let frame = destination?.visibleFrame {
                let shift = CGFloat(offset % 8) * 28
                setFrameTopLeftPoint(
                    NSPoint(
                        x: max(frame.minX, frame.maxX - self.frame.width - 22 - shift),
                        y: max(frame.minY + self.frame.height, frame.maxY - 22 - shift)))
            }
        }
    }
}

/// Keep a single pending frame even if the UI is busy. A growing queue of
/// CVPixelBuffers would starve the WindowServer surface pool.
final class FrameReceiver: NSObject, SCStreamOutput, SCStreamDelegate {
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var scheduled = false
    private let frame: @MainActor (CVPixelBuffer?) -> Void
    private let onFailure: @MainActor (Error) -> Void

    init(frame: @escaping @MainActor (CVPixelBuffer?) -> Void, onFailure: @escaping @MainActor (Error) -> Void) {
        self.frame = frame
        self.onFailure = onFailure
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
            let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let status = info.first?[.status] as? Int
        else { return }
        let buffer: CVPixelBuffer?
        switch SCFrameStatus(rawValue: status) {
        case .complete: buffer = sample.imageBuffer
        case .blank, .suspended, .stopped: buffer = nil
        default: return
        }
        lock.lock()
        let pending = scheduled
        latest = buffer
        scheduled = true
        lock.unlock()
        guard !pending else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let next = self.latest
            self.latest = nil
            self.scheduled = false
            self.lock.unlock()
            self.frame(next)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.onFailure(error) }
    }
}
