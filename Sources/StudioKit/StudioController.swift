import AppKit
import Combine
import ScreenCaptureKit
import VirtualBridge

struct VirtualPanel: Identifiable {
    let name: String
    let configuration: VirtualConfiguration
    let id: CGDirectDisplayID
}

struct ScreenTarget: Identifiable {
    let id: CGDirectDisplayID
    let name: String
    let edr: Bool
}

private extension NSScreen {
    var studioID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@MainActor
public final class StudioController: NSObject, ObservableObject {
    @Published public private(set) var savedDisplays: [VirtualConfiguration]
    @Published private(set) var panels: [VirtualPanel] = []
    @Published private(set) var targets: [ScreenTarget] = []
    @Published private(set) var sessions: [CaptureSession] = []
    @Published private(set) var pending: CaptureRequest?
    @Published private(set) var permissionDenied = false
    @Published var previewError: String?
    @Published var targetID: CGDirectDisplayID = 0
    @Published var captureKind = CaptureKind.display
    @Published var showCursor = true
    @Published var captureHDR = false
    @Published var fps = 30
    @Published var effects = VideoEffects()

    // Keep ownership out of SwiftUI so removing a row disconnects it
    // immediately even if the view remains alive during an animation.
    private var registrations: [CGDirectDisplayID: LDVirtualPanel] = [:]
    private var starting: CaptureSession?
    private var pickerRequest: UUID?
    private var observingPicker = false
    private var nextNumber = 1

    public override init() {
        savedDisplays = VirtualCatalog.decode(UserDefaults.standard.data(forKey: VirtualCatalog.key))
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    public var virtualDisplayIDs: [CGDirectDisplayID] { panels.map(\.id) }
    public var automaticDisplays: [VirtualConfiguration] { savedDisplays.filter(\.autoConnect) }
    public var isStreaming: Bool { !sessions.isEmpty }
    var supportsVirtual: Bool { LDVirtualPanel.isSupported }
    var supportsVirtualHDR: Bool { LDVirtualPanel.canRequestHDR }
    var busy: Bool { pending != nil }
    var occupied: Set<CGDirectDisplayID> { Set(sessions.map(\.request.targetID).filter { $0 != 0 }) }

    public func isConnected(_ configuration: VirtualConfiguration) -> Bool {
        panels.contains { $0.configuration.id == configuration.id }
    }

    func save(_ entry: VirtualConfiguration) throws {
        try persist(VirtualCatalog.replacing(entry, in: savedDisplays))
    }

    func forget(_ entry: VirtualConfiguration) throws {
        try persist(savedDisplays.filter { $0.id != entry.id })
    }

    private func persist(_ catalog: [VirtualConfiguration]) throws {
        let data = try JSONEncoder().encode(catalog)
        UserDefaults.standard.set(data, forKey: VirtualCatalog.key)
        savedDisplays = catalog
    }

    @discardableResult
    public func createVirtualDisplay(
        width: Int, height: Int, refresh: Double,
        retina: Bool = true, configuration: VirtualConfiguration? = nil
    ) throws -> CGDirectDisplayID {
        let setup =
            configuration
            ?? VirtualConfiguration(
                width: width, height: height, refresh: refresh, retina: retina, hdr: false, name: "")
        guard setup.width == width, setup.height == height, setup.refresh == refresh, setup.retina == retina else {
            throw StudioError("Параметры экрана не совпадают с выбранным шаблоном.")
        }
        let mode = try setup.validatedMode()
        guard !panels.contains(where: { $0.configuration.serial == setup.serial }) else {
            throw StudioError("Виртуальный экран уже подключён.")
        }
        let name = setup.name.isEmpty ? "LumaDeck \(nextNumber)" : setup.name
        let display = try LDVirtualPanel(
            name: name, width: UInt32(mode.width), height: UInt32(mode.height),
            refresh: mode.refresh, retina: mode.retina, hdr: setup.hdr, serial: setup.serial)
        nextNumber += 1
        registrations[display.displayID] = display
        panels.append(VirtualPanel(name: name, configuration: setup, id: display.displayID))
        return display.displayID
    }

    /// Called by the host inside its preview/rollback transaction.
    public func validateVirtualDisplay(_ id: CGDirectDisplayID) throws {
        guard let item = panels.first(where: { $0.id == id }), registrations[id] != nil else {
            throw StudioError("Виртуальный экран уже отключён.")
        }
        guard item.configuration.hdr else { return }
        guard let screen = NSScreen.screens.first(where: { $0.studioID == id }),
            screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
        else {
            throw StudioError("macOS не подтвердила HDR виртуального дисплея. Попробуйте создать обычный экран.")
        }
    }

    public func removeVirtualDisplay(_ id: CGDirectDisplayID) {
        guard virtualDisplayIDs.contains(id) else { return }
        stopCaptures(using: id)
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
        let screens = NSScreen.screens
        let names = Dictionary(grouping: screens, by: \.localizedName)
        targets = screens.compactMap { screen in
            guard let id = screen.studioID else { return nil }
            let name = screen.localizedName
            let suffix = (names[name]?.count ?? 0) > 1 ? " · \(id)" : ""
            return ScreenTarget(
                id: id, name: name + suffix,
                edr: screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1)
        }
        if targetID != 0, !targets.contains(where: { $0.id == targetID }) { targetID = 0 }
        let requests = sessions.map(\.request) + [pending].compactMap { $0 }
        for request in requests {
            if let sourceID = request.sourceID, CGDisplayIsOnline(sourceID) == 0 {
                stop(request.id)
                previewError = "Источник отключён."
            } else if request.targetID != 0 {
                if let target = screens.first(where: { $0.studioID == request.targetID }) {
                    sessions.first { $0.id == request.id }?.window.setFrame(target.frame, display: true)
                } else {
                    stop(request.id)
                    previewError = "Экран для вывода отключён."
                }
            }
        }
    }

    func start(displayID: CGDirectDisplayID) {
        guard !busy else { return }
        previewError = nil
        permissionDenied = false
        do {
            let request = try CaptureRequest(
                kind: captureKind, display: displayID, target: targetID, occupied: occupied,
                fps: fps, cursor: showCursor, hdr: captureHDR, effects: effects)
            if request.hdr, !targets.contains(where: { $0.edr && (request.targetID == 0 || request.targetID == $0.id) })
            {
                throw StudioError("Для HDR выберите дисплей с поддержкой расширенного динамического диапазона.")
            }
            pending = request
            if captureKind == .display {
                startDisplay(displayID, request: request)
            } else {
                pick(request)
            }
        } catch { previewError = error.localizedDescription }
    }

    private func pick(_ request: CaptureRequest) {
        pickerRequest = request.id
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = request.kind.pickerModes
        config.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        config.excludedWindowIDs = NSApp.windows.map { $0.windowNumber }.filter { $0 > 0 }
        config.allowsChangingSelectedContent = false
        picker.defaultConfiguration = config
        picker.maximumStreamCount = nil
        if !observingPicker {
            picker.add(self)
            observingPicker = true
            picker.isActive = true
        }
        if request.kind == .apps { picker.present(using: .application) } else { picker.present(using: .window) }
    }

    private func startDisplay(_ displayID: CGDirectDisplayID, request: CaptureRequest) {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            cancelPending()
            permissionDenied = true
            previewError =
                "Разрешите LumaDeck запись экрана в настройках конфиденциальности. Затем перезапустите приложение."
            return
        }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard pending?.id == request.id else { return }
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw StudioError("Выбранный экран недоступен для захвата.")
                }
                let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                guard !ownApp.isEmpty else { throw StudioError("Не удалось исключить окна LumaDeck из трансляции.") }
                let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
                await launch(filter: filter, request: request)
            } catch { fail(error, id: request.id) }
        }
    }

    private func launch(filter: SCContentFilter, request: CaptureRequest) async {
        guard pending?.id == request.id else { return }
        do {
            let target = NSScreen.screens.first(where: { $0.studioID == request.targetID })
            if request.targetID != 0 && target == nil {
                throw StudioError("Выберите доступный экран для вывода.")
            }
            var title = targets.first { $0.id == request.sourceID }?.name ?? request.kind.rawValue
            if #available(macOS 15.2, *), request.kind != .display {
                let pid = ProcessInfo.processInfo.processIdentifier
                guard !filter.includedApplications.contains(where: { $0.processID == pid }),
                    !filter.includedWindows.contains(where: { $0.owningApplication?.processID == pid })
                else {
                    throw StudioError("Для показа выберите окна другого приложения.")
                }
                let apps = Set(
                    filter.includedWindows.compactMap { $0.owningApplication?.applicationName }
                        + filter.includedApplications.map(\.applicationName)
                ).sorted()
                if !apps.isEmpty { title = apps.prefix(3).joined(separator: ", ") }
            }
            let live = try CaptureSession(
                request: request, filter: filter, target: target, title: title,
                offset: sessions.count,
                onFailure: { [weak self] error in
                    self?.fail(error, id: request.id)
                })
            live.window.delegate = self
            starting = live
            try await live.stream.startCapture()
            guard pending?.id == request.id else {
                try? await live.stream.stopCapture()
                return
            }
            sessions.append(live)
            starting = nil
            pending = nil
            targetID = 0
            live.window.makeKeyAndOrderFront(nil)
        } catch { fail(error, id: request.id) }
    }

    private func fail(_ error: Error, id: UUID) {
        guard pending?.id == id || sessions.contains(where: { $0.id == id }) else { return }
        stop(id)
        previewError = error.localizedDescription
    }

    private func stopCaptures(using id: CGDirectDisplayID) {
        if pending?.sourceID == id || pending?.targetID == id { cancelPending() }
        for session in sessions where session.request.sourceID == id || session.request.targetID == id {
            stop(session.id)
        }
    }

    func cancelPending() {
        if let pending { stop(pending.id) }
    }

    func stop(_ id: UUID, windowIsClosing: Bool = false) {
        if pending?.id == id {
            let cancelled = starting
            pending = nil
            starting = nil
            pickerRequest = nil
            cancelled?.close(windowIsClosing: windowIsClosing)
        }
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions.remove(at: index).close(windowIsClosing: windowIsClosing)
        }
        if observingPicker && (pending?.kind ?? .display) == .display
            && sessions.allSatisfy({ $0.request.kind == .display })
        {
            let picker = SCContentSharingPicker.shared
            picker.remove(self)
            picker.isActive = false
            observingPicker = false
        }
    }

    public func stopPreview() {
        cancelPending()
        for id in sessions.map(\.id) { stop(id) }
    }
}

extension StudioController: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
            let session = sessions.first(where: { $0.window === window })
        else { return }
        stop(session.id, windowIsClosing: true)
    }
}

extension StudioController: SCContentSharingPickerObserver {
    nonisolated public func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            if pickerRequest != nil && stream == nil { cancelPending() }
        }
    }

    nonisolated public func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            if let id = pickerRequest { fail(error, id: id) }
        }
    }

    nonisolated public func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
    ) {
        Task { @MainActor in
            guard let request = pending, pickerRequest == request.id, stream == nil else { return }
            pickerRequest = nil
            await launch(filter: filter, request: request)
        }
    }
}
