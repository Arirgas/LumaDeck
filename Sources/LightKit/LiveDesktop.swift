import LumaLanguage
import AppKit
import Combine
import CoreImage
import MetalKit
import ScreenCaptureKit

private struct LiveError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// One drawable per display. ScreenCaptureKit delivers on the main queue, so
/// successive frames coalesce naturally before the next AppKit drawing pass.
@MainActor
private final class FilterCanvas: MTKView {
    let context: CIContext
    let commands: MTLCommandQueue
    let outputSpace: CGColorSpace
    var image: LiveImage { didSet { needsDisplay = true } }
    var frameBuffer: CVPixelBuffer? { didSet { needsDisplay = true } }
    var holes: [CGRect] = [] { didSet { if holes != oldValue { needsDisplay = true } } }
    var headroom: Double = 1 { didSet { if headroom != oldValue { needsDisplay = true } } }
    var rendered = false
    var onFailure: (() -> Void)?

    init(screen: NSScreen, image: LiveImage) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
        else { throw LiveError(L10n.text("Для живых фильтров требуется Metal.", "Live filters require Metal.")) }
        self.image = image
        let edr = screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
        outputSpace = CGColorSpace(name: edr ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB)!
        commands = queue
        context = CIContext(
            mtlCommandQueue: queue,
            options: [
                .cacheIntermediates: false, .workingFormat: CIFormat.RGBAh,
                .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            ])
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size), device: device)
        colorPixelFormat = edr ? .rgba16Float : .bgra8Unorm
        colorspace = outputSpace
        guard let metal = layer as? CAMetalLayer else {
            throw LiveError(L10n.text("Слой Metal недоступен.", "The Metal layer is unavailable."))
        }
        metal.isOpaque = false
        metal.wantsExtendedDynamicRangeContent = edr
        framebufferOnly = false
        autoresizingMask = [.width, .height]
        enableSetNeedsDisplay = true
        isPaused = true
    }

    override var isOpaque: Bool { false }
    required init(coder: NSCoder) { fatalError("Unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        guard let frameBuffer, let drawable = currentDrawable, let command = commands.makeCommandBuffer() else {
            return
        }
        let target = CGRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
        let input = CIImage(cvPixelBuffer: frameBuffer)
        let frame = input.transformed(
            by: CGAffineTransform(scaleX: target.width / input.extent.width, y: target.height / input.extent.height))
        var output = image.render(frame.cropped(to: target), headroom: headroom)
        // Keep LumaDeck controls interactive even with an inverted or rotated desktop.
        for hole in holes {
            let rect = hole.applying(
                CGAffineTransform(scaleX: target.width / bounds.width, y: target.height / bounds.height))
            let cutout = CIImage(color: .black).cropped(to: rect)
            output = output.applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: cutout])
                .cropped(to: target)
        }
        context.render(
            LiveImage.forMetal(output), to: drawable.texture, commandBuffer: command, bounds: target,
            colorSpace: outputSpace)
        command.addCompletedHandler { [weak self] result in
            let success = result.status == .completed
            DispatchQueue.main.async {
                if success { self?.rendered = true } else { self?.onFailure?() }
            }
        }
        command.present(drawable)
        command.commit()
    }
}

private final class FilterReceiver: NSObject, SCStreamOutput, SCStreamDelegate {
    var submit: @MainActor (CVPixelBuffer?) -> Void = { _ in }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
            let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let raw = metadata.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
        else { return }
        switch status {
        case .complete, .blank, .suspended, .stopped:
            // addStreamOutput below always uses DispatchQueue.main.
            MainActor.assumeIsolated { submit(status == .complete ? sample.imageBuffer : nil) }
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.submit(nil) }
    }
}

@MainActor
private final class LiveDisplay {
    let screenID: CGDirectDisplayID
    let panel: EffectPanel
    let canvas: FilterCanvas
    let stream: SCStream
    let receiver = FilterReceiver()
    let dimensions: CGSize
    let capturesHDR: Bool
    private var stopped = false
    private var ready = false

    init(
        screen: NSScreen, display: SCDisplay, filter: SCContentFilter, image: LiveImage, fps: Int, hdr: Bool,
        failure: @escaping () -> Void
    ) throws {
        screenID = display.displayID
        dimensions = screen.convertRectToBacking(screen.frame).size
        guard dimensions.width > 0, dimensions.height > 0, dimensions.width * dimensions.height <= 36_000_000 else {
            throw LiveError(
                L10n.text(
                    "Для живых фильтров выберите режим до 36 мегапикселей.",
                    "For live filters, choose a display mode with no more than 36 megapixels."))
        }
        panel = EffectPanel(frame: screen.frame)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        canvas = try FilterCanvas(screen: screen, image: image)
        panel.contentView = canvas
        capturesHDR = hdr
        let settings: SCStreamConfiguration
        if hdr {
            guard #available(macOS 15.0, *), screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 else {
                throw LiveError(
                    L10n.text(
                        "Для потока HDR нужны macOS 15 и диапазон EDR на каждом экране.",
                        "HDR capture requires macOS 15 or later and EDR support on every display."))
            }
            settings = SCStreamConfiguration(preset: .captureHDRStreamLocalDisplay)
            settings.pixelFormat = kCVPixelFormatType_64RGBAHalf
            settings.colorSpaceName = CGColorSpace.extendedLinearSRGB
        } else {
            settings = SCStreamConfiguration()
            settings.pixelFormat = kCVPixelFormatType_32BGRA
            settings.colorSpaceName = CGColorSpace.sRGB
        }
        settings.width = Int(dimensions.width)
        settings.height = Int(dimensions.height)
        settings.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(min(60, max(10, fps))))
        settings.queueDepth = 4
        settings.showsCursor = false
        settings.capturesAudio = false
        stream = SCStream(filter: filter, configuration: settings, delegate: receiver)
        try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: .main)
        canvas.onFailure = failure
        receiver.submit = { [weak self] frame in
            guard let self, !self.stopped else { return }
            guard let frame else { failure(); return }
            if self.capturesHDR && CVPixelBufferGetPixelFormatType(frame) != kCVPixelFormatType_64RGBAHalf {
                failure()
                return
            }
            self.canvas.frameBuffer = frame
            if self.ready, !self.panel.isVisible { self.panel.showEffect() }
        }
    }

    func present() {
        ready = true
        if canvas.frameBuffer != nil { panel.showEffect() }
    }

    func check(_ screen: NSScreen) -> Bool {
        guard screen.frame == panel.frame, screen.convertRectToBacking(screen.frame).size == dimensions,
            CGDisplayIsInMirrorSet(screenID) == 0, CGDisplayIsAsleep(screenID) == 0
        else { return false }
        if capturesHDR && screen.maximumPotentialExtendedDynamicRangeColorComponentValue <= 1 { return false }
        canvas.headroom = canvas.image.edr > 1 ? Double(screen.maximumExtendedDynamicRangeColorComponentValue) : 1
        canvas.holes =
            NSApp.isActive
            ? NSApp.windows.compactMap { window in
                guard window.isVisible, !window.isMiniaturized, window.isOnActiveSpace, !(window is EffectPanel),
                    window.canBecomeKey || window.canBecomeMain
                else { return nil }
                let intersection = screen.frame.intersection(window.frame.insetBy(dx: -2, dy: -2))
                return intersection.isNull ? nil : intersection.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            } : []
        return true
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        receiver.submit = { _ in }
        canvas.onFailure = nil
        canvas.frameBuffer = nil
        panel.removeEffect()
        Task { [stream] in try? await stream.stopCapture() }
    }
}

/// A whole group starts and stops together. Authorization is requested exclusively
/// by the explicit Start action. No capture is restored from saved settings.
@MainActor
final class LiveDesktop: ObservableObject {
    typealias ID = CGDirectDisplayID
    @Published private(set) var settings: [ID: LiveImage] = [:]
    @Published private(set) var members: [ID: [ID]] = [:]
    @Published private(set) var expiry: [ID: Date] = [:]
    @Published private(set) var preparing = false
    @Published var warning: String?
    private var screens: [ID: LiveDisplay] = [:]
    private var launched: [ID: Date] = [:]
    private var task: Task<Void, Never>?
    private var session = UUID()
    private var monitor: AnyCancellable?

    private func screen(_ id: ID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    func current(_ id: ID) -> LiveImage { settings[id] ?? LiveImage() }

    func edit(_ value: LiveImage, for id: ID) {
        for target in members[id] ?? [id] {
            settings[target] = value
            screens[target]?.canvas.image = value
        }
    }

    func keep(_ id: ID) {
        for target in members[id] ?? [] { expiry[target] = nil }
    }

    func stop(_ id: ID, clear: Bool = false) {
        for target in members[id] ?? [id] {
            screens.removeValue(forKey: target)?.stop()
            members[target] = nil
            launched[target] = nil
            expiry[target] = nil
            if clear { settings[target] = nil }
        }
        if screens.isEmpty { monitor = nil }
    }

    func stopAll(clear: Bool = false) {
        cancelStart()
        for id in Array(screens.keys) { stop(id) }
        if clear { settings = [:] }
    }

    func cancelStart() {
        task?.cancel()
        task = nil
        preparing = false
        session = UUID()
    }

    func capturesHDR(_ id: ID) -> Bool { screens[id]?.capturesHDR ?? false }
    func start(_ id: ID, targets: [ID], fps: Int, hdr: Bool) {
        guard !preparing, members[id] == nil else { return }
        warning = nil
        let ids = Set(targets).sorted()
        guard ids.contains(id), ids.count <= 4,
            ids.allSatisfy({ members[$0] == nil && screen($0) != nil && CGDisplayIsInMirrorSet($0) == 0 })
        else {
            warning = L10n.text(
                "Выберите до четырёх свободных экранов без видеоповтора.",
                "Select up to four available displays with mirroring turned off.");
            return
        }
        if hdr && !ids.allSatisfy({ (screen($0)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1 }) {
            warning = L10n.text(
                "Для потока HDR нужен дополнительный динамический диапазон на каждом экране группы.",
                "HDR capture requires EDR headroom on every display in the group.")
            return
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            warning =
                L10n.text(
                    "Разрешите запись экрана для LumaDeck в настройках конфиденциальности macOS и перезапустите приложение.",
                    "Allow LumaDeck to record the screen in Privacy & Security settings, then quit and reopen the app.")
            return
        }
        let generation = UUID()
        session = generation
        preparing = true
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if session == generation { preparing = false; task = nil }
            }
            var outputs = [ID: LiveDisplay]()
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try Task.checkCancellation()
                let ownPID = ProcessInfo.processInfo.processIdentifier
                guard let owner = content.applications.first(where: { $0.processID == ownPID }) else {
                    throw LiveError(
                        L10n.text(
                            "Не удалось исключить окна LumaDeck из захвата.",
                            "Couldn’t exclude LumaDeck windows from screen capture."))
                }
                // Exclude the whole process, including any subsequently created
                // overlay. Only pre-existing regular UI windows are exceptions.
                let knownUI = Set(
                    NSApp.windows.filter { !($0 is EffectPanel) && $0.isVisible && $0.styleMask.contains(.titled) }.map(
                        \.windowNumber))
                let exceptions = content.windows.filter {
                    $0.owningApplication?.processID == ownPID && knownUI.contains(Int($0.windowID))
                }
                for target in ids {
                    guard let display = content.displays.first(where: { $0.displayID == target }),
                        let currentScreen = screen(target)
                    else {
                        throw LiveError(
                            L10n.text(
                                "Экран отключён или недоступен для записи.",
                                "The display is disconnected or unavailable for capture."))
                    }
                    let filter = SCContentFilter(
                        display: display, excludingApplications: [owner], exceptingWindows: exceptions)
                    let output = try LiveDisplay(
                        screen: currentScreen, display: display, filter: filter, image: current(id), fps: fps, hdr: hdr
                    ) { [weak self] in
                        guard let self else { return }
                        if session == generation && preparing { cancelStart() }
                        stop(target)
                        warning = L10n.text(
                            "Поток остановлен. Рабочий стол снова виден без фильтра.",
                            "Capture stopped. Your desktop is visible again without the filter.")
                    }
                    outputs[target] = output
                    try await output.stream.startCapture()
                    try Task.checkCancellation()
                    guard output.check(currentScreen) else {
                        throw LiveError(
                            L10n.text("Конфигурация экранов изменилась.", "The display configuration changed."))
                    }
                }
                let until = Date().addingTimeInterval(15)
                for (target, output) in outputs {
                    screens[target] = output
                    members[target] = ids
                    launched[target] = Date()
                    expiry[target] = until
                    output.present()
                }
                edit(current(id), for: id)
                watch()
            } catch {
                for output in outputs.values { output.stop() }
                if session == generation { warning = error.localizedDescription }
            }
        }
    }

    private func watch() {
        guard monitor == nil else { return }
        monitor = Timer.publish(every: 0.18, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.check()
        }
    }

    private func check() {
        if NSEvent.modifierFlags.contains([.control, .option]) {
            stopAll()
            warning = L10n.text("Фильтры остановлены сочетанием ⌃⌥.", "Live filters stopped when you pressed ⌃⌥.")
            return
        }
        for (id, output) in screens {
            let expired = expiry[id].map { $0 <= Date() } ?? false
            let missing =
                !ScreenshotPause.shared.paused && !output.canvas.rendered
                && (launched[id]?.timeIntervalSinceNow ?? 0) < -5
            let hot =
                ProcessInfo.processInfo.thermalState == .critical
                || (output.canvas.image.edr > 1 && ProcessInfo.processInfo.thermalState == .serious)
            guard !expired, !missing, !hot, let available = screen(id), output.check(available) else {
                stop(id)
                warning =
                    expired
                    ? L10n.text("Время примерки истекло.", "The preview ended.")
                    : L10n.text(
                        "Фильтр снят из-за изменения режима, нагрева или отсутствия кадров.",
                        "The filter stopped because the display mode changed, your Mac got too warm, or no frames arrived."
                    )
                continue
            }
        }
    }
}
