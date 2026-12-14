import AppKit
import ScreenCaptureKit

enum CaptureKind: String, CaseIterable {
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
        case .display: return "Начать показ"
        case .window: return "Выбрать окно…"
        case .group: return "Выбрать окна…"
        case .apps: return "Выбрать приложения…"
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

    init(
        kind: CaptureKind, display: CGDirectDisplayID, target: CGDirectDisplayID, occupied: Set<CGDirectDisplayID>,
        fps: Int, cursor: Bool, hdr: Bool, effects: VideoEffects
    ) throws {
        if kind == .display && (display == 0 || target == display) {
            throw StudioError("Для вывода выберите другой дисплей или плавающее окно.")
        }
        guard target == 0 || !occupied.contains(target) else {
            throw StudioError("На этом экране уже идёт показ. Выберите другой экран или режим поверх окон.")
        }
        guard (1...120).contains(fps) else { throw StudioError("Частота видео должна быть от 1 до 120 кадров/с.") }
        self.kind = kind
        self.sourceID = kind == .display ? display : nil
        self.targetID = target
        self.fps = fps
        self.cursor = cursor
        self.hdr = hdr
        self.effects = effects
    }

    func streamConfiguration(size: VideoSize) throws -> SCStreamConfiguration {
        let config: SCStreamConfiguration
        if hdr {
            guard #available(macOS 15, *) else {
                throw StudioError("Для показа HDR требуется macOS 15 или новее.")
            }
            // The window can move between displays. Preserve the canonical
            // signal, including its color attachments, until the Metal pass.
            config = SCStreamConfiguration(preset: .captureHDRStreamCanonicalDisplay)
        } else {
            config = SCStreamConfiguration()
            config.pixelFormat = kCVPixelFormatType_32BGRA
        }
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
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

    @Published private(set) var frozen = false
    @Published private(set) var freezeError: String?
    @Published var effects: VideoEffects {
        didSet { window.updateEffects(effects) }
    }

    init(
        request: CaptureRequest, filter: SCContentFilter, target: NSScreen?, title: String,
        offset: Int, onFailure: @escaping @MainActor (Error) -> Void
    ) throws {
        id = request.id
        self.request = request
        self.title = title
        self.effects = request.effects
        let size = try VideoSize(
            source: filter.contentRect.size, pixelScale: CGFloat(filter.pointPixelScale),
            fullScreen: target != nil)
        self.size = size
        let config = try request.streamConfiguration(size: size)
        let window = try PreviewPanel(size: size, target: target, hdr: request.hdr, offset: offset)
        self.window = window
        window.title = title
        window.updateEffects(request.effects)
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
        freezeError = nil
        if frozen {
            window.canvas.resume()
            frozen = false
        } else if window.canvas.freeze() {
            frozen = true
        } else {
            freezeError = "Дождитесь следующего кадра и попробуйте ещё раз."
        }
        window.title = frozen ? title + " · Стоп-кадр" : title
    }

    func close(windowIsClosing: Bool = false) {
        window.delegate = nil
        if !windowIsClosing { window.close() }
        window.canvas.resume()
        window.canvas.frameBuffer = nil
        Task { [stream] in try? await stream.stopCapture() }
    }
}
