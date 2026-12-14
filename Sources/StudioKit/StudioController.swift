import AppKit
import Combine
import ScreenCaptureKit
import UniformTypeIdentifiers
import VirtualBridge

struct VirtualPanel: Identifiable {
    let name: String
    let mode: VirtualMode
    let id: CGDirectDisplayID
}

struct ScreenTarget: Identifiable {
    let id: CGDirectDisplayID
    let name: String
}

private extension NSScreen {
    var studioID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@MainActor
public final class StudioController: NSObject, ObservableObject {
    enum Phase { case idle, picking, starting, running }
    @Published private(set) var panels: [VirtualPanel] = []
    @Published private(set) var targets: [ScreenTarget] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var permissionDenied = false
    @Published private(set) var readingLUT = false
    @Published var previewError: String?
    @Published var targetID: CGDirectDisplayID = 0
    @Published var chooseWindow = false
    @Published var showCursor = true
    @Published var fps = 30
    @Published var effects = VideoEffects() {
        didSet { panel?.updateEffects(effects) }
    }

    // A view can outlive a removed row. Keep the CoreGraphics tokens here
    // so the display disconnects immediately even during SwiftUI transitions.
    private var registrations: [CGDirectDisplayID: LDVirtualPanel] = [:]
    private var panel: PreviewPanel?
    private var stream: SCStream?
    private var receiver: FrameReceiver?
    private(set) var sourceID: CGDirectDisplayID?
    private var request = UUID()
    private var observingPicker = false
    private var nextNumber: UInt32 = 1

    public override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    public var virtualDisplayIDs: [CGDirectDisplayID] { panels.map(\.id) }
    public var isStreaming: Bool { phase == .running }
    var supportsVirtual: Bool { LDVirtualPanel.isSupported }
    var busy: Bool { phase != .idle }

    @discardableResult
    public func createVirtualDisplay(
        width: Int, height: Int, refresh: Double,
        retina: Bool = true
    ) throws -> CGDirectDisplayID {
        let mode = try VirtualMode(
            width: String(width), height: String(height),
            refresh: String(refresh), retina: retina)
        let number = nextNumber
        nextNumber += 1
        let name = "LumaDeck \(number)"
        let display = try LDVirtualPanel(
            name: name, width: UInt32(mode.width), height: UInt32(mode.height),
            refresh: mode.refresh, retina: mode.retina, serial: number)
        registrations[display.displayID] = display
        panels.append(VirtualPanel(name: name, mode: mode, id: display.displayID))
        return display.displayID
    }

    public func removeVirtualDisplay(_ id: CGDirectDisplayID) {
        guard virtualDisplayIDs.contains(id) else { return }
        if sourceID == id || targetID == id { stopPreview() }
        panels.removeAll { $0.id == id }
        registrations.removeValue(forKey: id)
    }

    public func stopAll() {
        stopPreview()
        panels.removeAll()
        registrations.removeAll()
    }

    @objc private func screenParametersDidChange(_ notification: Notification) {
        refreshScreens()
    }

    func refreshScreens() {
        let names = Dictionary(grouping: NSScreen.screens, by: \.localizedName)
        targets = NSScreen.screens.compactMap { screen in
            guard let id = screen.studioID else { return nil }
            let name = screen.localizedName
            let suffix = (names[name]?.count ?? 0) > 1 ? " · \(id)" : ""
            return ScreenTarget(id: id, name: name + suffix)
        }
        let target = NSScreen.screens.first { $0.studioID == targetID }
        if targetID != 0 && target == nil {
            if busy {
                stopPreview()
                previewError = "Экран для вывода отключён."
            }
            targetID = 0
        } else if let target {
            panel?.setFrame(target.frame, display: true)
        }
        if let sourceID, CGDisplayIsOnline(sourceID) == 0 {
            stopPreview()
            previewError = "Источник отключён."
        }
    }

    func start(displayID: CGDirectDisplayID) {
        guard !busy else { return }
        previewError = nil
        permissionDenied = false
        if chooseWindow {
            phase = .picking
            let picker = SCContentSharingPicker.shared
            var config = SCContentSharingPickerConfiguration()
            config.allowedPickerModes = [.singleWindow]
            config.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
            config.excludedWindowIDs = NSApp.windows.map { $0.windowNumber }
            config.allowsChangingSelectedContent = false
            picker.defaultConfiguration = config
            picker.maximumStreamCount = 1
            picker.add(self)
            observingPicker = true
            picker.isActive = true
            picker.present(using: .window)
        } else {
            guard displayID != targetID else {
                previewError = "Выберите для вывода другой дисплей или плавающее окно."
                return
            }
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                permissionDenied = true
                previewError =
                    "Разрешите LumaDeck запись экрана в настройках конфиденциальности. Затем перезапустите приложение."
                return
            }
            sourceID = displayID
            phase = .starting
            let token = request
            Task {
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    guard token == request else { return }
                    guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                        throw StudioError("Выбранный экран недоступен для захвата.")
                    }
                    let ownApp = content.applications.filter {
                        $0.processID == ProcessInfo.processInfo.processIdentifier
                    }
                    guard !ownApp.isEmpty else {
                        throw StudioError("Не удалось исключить окна LumaDeck из трансляции.")
                    }
                    let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
                    await launch(filter: filter, token: token)
                } catch {
                    fail(error, token: token)
                }
            }
        }
    }

    private func launch(filter: SCContentFilter, token: UUID) async {
        guard token == request else { return }
        do {
            let target = NSScreen.screens.first(where: { $0.studioID == targetID })
            if targetID != 0 && target == nil {
                throw StudioError("Выберите доступный экран для вывода.")
            }
            let size = try VideoSize(
                source: filter.contentRect.size, pixelScale: CGFloat(filter.pointPixelScale),
                fullScreen: target != nil)
            let config = SCStreamConfiguration()
            config.width = size.width
            config.height = size.height
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            config.queueDepth = 3
            config.showsCursor = showCursor
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.preservesAspectRatio = true
            config.scalesToFit = true
            config.ignoreShadowsSingleWindow = true
            config.capturesAudio = false

            let window = try PreviewPanel(size: size, target: target)
            window.delegate = self
            window.updateEffects(effects)
            let handler = FrameReceiver(
                frame: { [weak window] buffer in
                    window?.canvas.frameBuffer = buffer
                },
                onFailure: { [weak self] error in
                    self?.fail(error, token: token)
                })
            let live = SCStream(filter: filter, configuration: config, delegate: handler)
            try live.addStreamOutput(
                handler, type: .screen,
                sampleHandlerQueue: DispatchQueue(
                    label: "LumaDeck.video", qos: .userInteractive))
            panel = window
            receiver = handler
            stream = live
            try await live.startCapture()
            guard token == request else {
                try? await live.stopCapture()
                return
            }
            window.makeKeyAndOrderFront(nil)
            phase = .running
        } catch {
            fail(error, token: token)
        }
    }

    private func fail(_ error: Error, token: UUID) {
        guard token == request else { return }
        stopPreview()
        previewError = error.localizedDescription
    }

    public func stopPreview() {
        request = UUID()
        sourceID = nil
        if observingPicker {
            let picker = SCContentSharingPicker.shared
            picker.remove(self)
            picker.isActive = false
            observingPicker = false
        }
        panel?.delegate = nil
        panel?.close()
        panel = nil
        let stopped = stream
        stream = nil
        receiver = nil
        phase = .idle
        if let stopped { Task { try? await stopped.stopCapture() } }
    }

    func importLUT() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .plainText]
        picker.prompt = "Применить"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        readingLUT = true
        previewError = nil
        Task {
            defer { readingLUT = false }
            do {
                effects.lut = try await Task.detached(priority: .userInitiated) { try CubeLUT(url: url) }.value
            } catch {
                previewError = error.localizedDescription
            }
        }
    }
}

extension StudioController: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, panel === window else { return }
        panel = nil
        stopPreview()
    }
}

extension StudioController: SCContentSharingPickerObserver {
    nonisolated public func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            if phase == .picking { stopPreview() }
        }
    }

    nonisolated public func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            if phase == .picking { fail(error, token: request) }
        }
    }

    nonisolated public func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        Task { @MainActor in
            guard phase == .picking else { return }
            phase = .starting
            await launch(filter: filter, token: request)
        }
    }
}
