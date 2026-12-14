import AppKit
import ScreenCaptureKit
import LumaLanguage

enum CaptureKind: String, CaseIterable, Codable {
    case display = "Дисплей", window = "Окно", group = "Группа окон", apps = "Приложения"

    var pickerModes: SCContentSharingPickerMode {
        switch self {
        case .display: return .singleDisplay
        case .window: return .singleWindow
        case .group: return .multipleWindows
        case .apps: return [.singleApplication, .multipleApplications]
        }
    }

    var action: String {
        switch self {
        case .display: return L10n.text("Начать показ", "Start Stream")
        case .window: return L10n.text("Выбрать окно…", "Choose Window…")
        case .group: return L10n.text("Выбрать окна…", "Choose Windows…")
        case .apps: return L10n.text("Выбрать приложения…", "Choose Apps…")
        }
    }
}

struct CaptureRequest: Identifiable {
    let id = UUID()
    let kind: CaptureKind
    let sourceID: CGDirectDisplayID?
    let targetID: CGDirectDisplayID
    let fps: Int
    let cursor: Bool
    let hdr: Bool
    let effects: VideoEffects
    let position: RelativeWindowFrame?
    let style: PanelStyle
    let presetID: UUID?
    let detail: CaptureDetail
    let linkID: UUID?

    init(
        kind: CaptureKind, display: CGDirectDisplayID, target: CGDirectDisplayID, occupied: Set<CGDirectDisplayID>,
        fps: Int, cursor: Bool, hdr: Bool, effects: VideoEffects, position: RelativeWindowFrame? = nil,
        style: PanelStyle = PanelStyle(), presetID: UUID? = nil, detail: CaptureDetail = .automatic, linkID: UUID? = nil
    ) throws {
        if kind == .display && (display == 0 || target == display) {
            throw StudioError(
                L10n.text(
                    "Для вывода выберите другой дисплей или плавающее окно.",
                    "Choose another display or use Picture in Picture."))
        }
        guard target == 0 || !occupied.contains(target) else {
            throw StudioError(
                L10n.text(
                    "На этом экране уже идёт показ. Выберите другой экран или режим поверх окон.",
                    "This display is already showing a stream. Choose another display or use Picture in Picture."))
        }
        guard (0...200).contains(fps) else {
            throw StudioError(
                L10n.text(
                    "Укажите частоту до 200 кадров/с или выберите «Без лимита».",
                    "Choose a frame rate of up to 200 fps or select Unlimited."))
        }
        self.kind = kind
        self.sourceID = kind == .display ? display : nil
        self.targetID = target
        self.fps = fps
        self.cursor = cursor
        self.hdr = hdr
        self.effects = effects
        self.position = position
        self.style = style
        self.presetID = presetID
        self.detail = detail
        self.linkID = linkID
    }

    func streamConfiguration(size: VideoSize) throws -> SCStreamConfiguration {
        let config: SCStreamConfiguration
        if hdr {
            guard #available(macOS 15, *) else {
                throw StudioError(
                    L10n.text(
                        "Для показа HDR требуется macOS 15 или новее.", "HDR streaming requires macOS 15 or later."))
            }
            // The window can move between displays. Preserve the canonical
            // signal, including its color attachments, until the Metal pass.
            config = SCStreamConfiguration(preset: .captureHDRStreamCanonicalDisplay)
        } else {
            config = SCStreamConfiguration()
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
        }
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = fps == 0 ? .zero : CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 3
        config.showsCursor = cursor
        config.preservesAspectRatio = true
        config.scalesToFit = true
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false
        return config
    }
}

@MainActor
final class CaptureSession: ObservableObject, Identifiable {
    let id: UUID
    let request: CaptureRequest
    let window: PreviewPanel
    let stream: SCStream
    let title: String
    let size: VideoSize
    private let receiver: FrameReceiver
    let pointer: PointerRelay

    @Published var cropColor = PointerHighlight.accent
    @Published var cropWidth: CGFloat = 2
    @Published var style: PanelStyle {
        didSet { style.apply(to: window) }
    }
    @Published private(set) var frozen = false
    @Published private(set) var freezeError: String?
    private(set) var hasLiveEdits = false
    var safeToResume: Bool {
        !frozen && window.isVisible && !window.isMiniaturized && !hasLiveEdits && window.canvas.selector == nil
    }
    @Published var effects: VideoEffects {
        didSet {
            hasLiveEdits = true
            window.updateEffects(effects)
        }
    }

    init(
        request: CaptureRequest, filter: SCContentFilter, target: NSScreen?, title: String,
        offset: Int, onFailure: @escaping @MainActor (Error) -> Void
    ) throws {
        id = request.id
        self.request = request
        self.title = title
        self.effects = request.effects
        self.style = request.style
        let size = try VideoSize(
            source: filter.contentRect.size, pixelScale: CGFloat(filter.pointPixelScale),
            fullScreen: target != nil, detail: request.detail)
        self.size = size
        let config = try request.streamConfiguration(size: size)
        let window = try PreviewPanel(size: size, target: target, hdr: request.hdr, offset: offset)
        self.window = window
        pointer = PointerRelay(request: request, filter: filter, panel: window)
        window.title = title
        window.updateEffects(request.effects)
        request.style.apply(to: window)
        if target == nil, let saved = request.position,
            let screen = NSScreen.screens.first(where: { $0.placementKey == saved.identity }) ?? NSScreen.main
        {
            window.setFrame(saved.resolved(on: screen.visibleFrame), display: false)
        }
        let handler = FrameReceiver(
            frame: { [weak window] buffer in
                window?.canvas.frameBuffer = buffer
            }, onFailure: onFailure)
        receiver = handler
        stream = SCStream(filter: filter, configuration: config, delegate: handler)
        try stream.addStreamOutput(
            handler, type: .screen,
            sampleHandlerQueue:
                DispatchQueue(label: "LumaDeck.video.\(id)", qos: .userInteractive))
    }

    func toggleFreeze() {
        pointer.disable()
        freezeError = nil
        if frozen {
            window.canvas.resume()
            frozen = false
        } else if window.canvas.freeze() {
            frozen = true
        } else {
            freezeError = L10n.text(
                "Дождитесь следующего кадра и попробуйте ещё раз.", "Wait for the next frame and try again.")
        }
        window.title = frozen ? title + L10n.text(" · Стоп-кадр", " · Paused") : title
    }

    func close(windowIsClosing: Bool = false) {
        pointer.disable()
        window.canvas.selector?.finish()
        window.delegate = nil
        if !windowIsClosing { window.close() }
        window.canvas.resume()
        window.canvas.frameBuffer = nil
        Task { [stream] in try? await stream.stopCapture() }
    }
}
