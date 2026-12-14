import AppKit
import CoreImage
import MetalKit
import ScreenCaptureKit

enum VideoTurn: Int, CaseIterable {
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

struct VideoEffects {
    var turn: VideoTurn = .none
    var mirrored = false
    var saturation = 1.0
    var contrast = 1.0
    var sharpen = 0.0
    var lut: CubeLUT?

    func apply(to source: CIImage, colorSpace: CGColorSpace) -> CIImage {
        var image = source
        if let lut {
            image = image.applyingFilter(
                "CIColorCubeWithColorSpace",
                parameters: [
                    "inputCubeDimension": lut.dimension,
                    "inputCubeData": lut.data,
                    "inputColorSpace": colorSpace,
                ])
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
                .cropped(to: source.extent)
        }
        if turn != .none { image = image.oriented(turn.orientation) }
        return mirrored ? image.oriented(.upMirrored) : image
    }
}

@MainActor
final class PreviewCanvas: MTKView {
    private let queue: MTLCommandQueue
    private let context: CIContext
    private let outputSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var effects = VideoEffects() { didSet { needsDisplay = true } }
    var frameBuffer: CVPixelBuffer? { didSet { needsDisplay = true } }

    init(gpu: MTLDevice?) throws {
        guard let gpu, let queue = gpu.makeCommandQueue() else {
            throw StudioError("Для просмотра требуется графический процессор с поддержкой Metal.")
        }
        self.queue = queue
        context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false])
        super.init(frame: .zero, device: gpu)
        colorPixelFormat = .bgra8Unorm
        colorspace = outputSpace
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
        let background = CIImage(color: .black).cropped(to: bounds)
        let source =
            frameBuffer.map { effects.apply(to: CIImage(cvPixelBuffer: $0), colorSpace: outputSpace) } ?? background
        let scale = min(bounds.width / source.extent.width, bounds.height / source.extent.height)
        // Metal textures start at the top left. Core Image starts at the bottom left.
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .scaledBy(x: scale, y: -scale)
            .translatedBy(x: -source.extent.midX, y: -source.extent.midY)
        let image = source.transformed(by: transform).composited(over: background)
        context.render(image, to: drawable.texture, commandBuffer: command, bounds: bounds, colorSpace: outputSpace)
        command.present(drawable)
        command.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 && window?.styleMask.contains(.titled) == false {
            window?.close()
        } else {
            super.mouseDown(with: event)
        }
    }
}

@MainActor
final class PreviewPanel: NSPanel {
    let canvas: PreviewCanvas
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }

    func updateEffects(_ effects: VideoEffects) {
        let rotate = effects.turn.swapsAxes != canvas.effects.turn.swapsAxes
        canvas.effects = effects
        guard rotate, styleMask.contains(.titled) else { return }
        let oldSize = contentRect(forFrameRect: frame).size
        let rotated = NSSize(width: oldSize.height, height: oldSize.width)
        let rect = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let scale = min(1, rect.width / max(1, rotated.width), (rect.height - 44) / max(1, rotated.height))
        let fit = NSSize(width: rotated.width * scale, height: rotated.height * scale)
        contentAspectRatio = fit
        contentMinSize = NSSize(
            width: min(1, 200 / max(fit.width, fit.height)) * fit.width,
            height: min(1, 200 / max(fit.width, fit.height)) * fit.height)
        var newFrame = frameRect(forContentRect: NSRect(origin: .zero, size: fit))
        newFrame.origin.x = max(rect.minX, min(rect.maxX - newFrame.width, frame.midX - newFrame.width / 2))
        newFrame.origin.y = max(rect.minY, min(rect.maxY - newFrame.height, frame.midY - newFrame.height / 2))
        setFrame(newFrame, display: true)
    }

    init(size: VideoSize, target: NSScreen?) throws {
        canvas = try PreviewCanvas(gpu: MTLCreateSystemDefaultDevice())
        let maxWidth = min(520, (NSScreen.main?.visibleFrame.width ?? 1000) * 0.7)
        let maxHeight = min(440, (NSScreen.main?.visibleFrame.height ?? 800) * 0.7)
        let scale = min(maxWidth / CGFloat(size.width), maxHeight / CGFloat(size.height))
        let fit = NSSize(width: scale * CGFloat(size.width), height: scale * CGFloat(size.height))
        let style: NSWindow.StyleMask =
            target == nil ? [.titled, .closable, .resizable, .utilityWindow] : [.borderless]
        super.init(
            contentRect: NSRect(origin: .zero, size: fit), styleMask: style,
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        backgroundColor = .black
        level = target == nil ? .floating : .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = target == nil
        contentView = canvas
        title = "LumaDeck · Картинка в картинке"
        if let target {
            setFrame(target.frame, display: true)
        } else {
            contentAspectRatio = fit
            contentMinSize = NSSize(width: fit.width * 0.4, height: fit.height * 0.4)
            if let frame = NSScreen.main?.visibleFrame {
                setFrameTopLeftPoint(NSPoint(x: frame.maxX - self.frame.width - 22, y: frame.maxY - 22))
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
