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
    @Published var presets = StreamStorage.read()
    @Published var previewError: String?
    @Published var targetID: CGDirectDisplayID = 0
    @Published var captureKind = CaptureKind.display
    @Published var showCursor = true
    @Published var captureHDR = false
    @Published var fps = 30
    @Published var detail = CaptureDetail.automatic
    public var mayStartAutomaticStreams: () -> Bool = { true }
    var streamTrigger = StreamTrigger()
    var streamTask: Task<Void, Never>?
    var streamQueue: [UUID] = []
    @Published var effects = VideoEffects()

    // Keep ownership out of SwiftUI so removing a row disconnects it
    // immediately even if the view remains alive during an animation.
    private var registrations: [CGDirectDisplayID: LDVirtualPanel] = [:]
    private var starting: CaptureSession?
    private var pickerRequest: UUID?
    private var observingPicker = false
    private var nextNumber = 1
    private var associationState = AssociationState()
    private var recheckAssociations: Task<Void, Never>?
    public var onAssociatedDisplays: (([VirtualConfiguration]) -> Void)? {
        didSet {
            if onAssociatedDisplays != nil {
                _ = associationState.update(Set(linkTargets.map(\.key.identity)), entries: [])
                scheduleStreams()
            }
        }
    }

    public override init() {
        savedDisplays = VirtualCatalog.decode(UserDefaults.standard.data(forKey: VirtualCatalog.key))
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [
            NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.screensDidSleepNotification,
        ] {
            workspace.addObserver(self, selector: #selector(stopInteraction(_:)), name: event, object: nil)
        }
    }

    @objc private func stopInteraction(_ note: Notification) {
        streamTask?.cancel()
        streamQueue.removeAll()
        for session in sessions { session.pointer.disable() }
    }

    public var virtualDisplayIDs: [CGDirectDisplayID] { panels.map(\.id) }
    public var automaticDisplays: [VirtualConfiguration] {
        let keys = Set(linkTargets.map(\.key.identity))
        return savedDisplays.filter { item in
            guard let link = item.options?.link else { return item.autoConnect }
            let present = keys.contains(link.display.identity)
            if link.rule != .manual { return link.rule.needed(present: present) }
            return item.autoConnect && (present || (!link.matchAspect && link.presentation == .desktop))
        }
    }

    var linkTargets: [LinkTarget] {
        var devices = [CGDirectDisplayID](repeating: 0, count: 64)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(64, &devices, &count) == .success else { return [] }
        let screens = NSScreen.screens
        return devices.prefix(Int(count)).compactMap { id in
            guard !virtualDisplayIDs.contains(id), let identity = DisplayKey.resolve(id) else { return nil }
            let name = screens.first { $0.studioID == id }?.localizedName ?? "Дисплей \(id)"
            let size = CGDisplayBounds(id).size
            return LinkTarget(id: id, key: DisplayKey(identity: identity, label: name), size: size)
        }
    }

    private func linked(_ setup: VirtualConfiguration) -> LinkTarget? {
        guard let link = setup.options?.link else { return nil }
        let matching = linkTargets.filter { $0.key.identity == link.display.identity }
        return matching.count == 1 ? matching.first : nil
    }

    public func mirrorTarget(for setup: VirtualConfiguration) -> CGDirectDisplayID? {
        guard setup.options?.link?.presentation == .mirror else { return nil }
        return linked(setup)?.id
    }

    private func evaluateAssociations() {
        let sources = Set(linkTargets.map(\.key.identity))
        guard !sources.isEmpty else { return }
        let action = associationState.update(sources, entries: savedDisplays)
        let remove = panels.filter { action.disconnect.contains($0.configuration.id) }.map(\.id)
        for id in remove { removeVirtualDisplay(id) }
        let requested = action.connect.filter { !isConnected($0) }
        if !requested.isEmpty { onAssociatedDisplays?(requested) }
    }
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
        _ = try setup.validatedMode()
        let target = linked(setup)
        if let link = setup.options?.link {
            if link.rule == .absent && target != nil {
                throw StudioError("Для этого режима связанный экран должен быть отключён.")
            }
            if target == nil && (link.rule == .present || link.presentation != .desktop || link.matchAspect) {
                throw StudioError(
                    "Подключите связанный дисплей «\(link.display.label)» и убедитесь, что macOS распознала его.")
            }
        }
        let advertised = try setup.modes(matching: target?.size)
        guard let mode = advertised.first else { throw StudioError("Не задано ни одного режима.") }
        let extras = advertised.dropFirst().map {
            [NSNumber(value: $0.width), NSNumber(value: $0.height), NSNumber(value: $0.refresh)]
        }
        guard !panels.contains(where: { $0.configuration.serial == setup.serial }) else {
            throw StudioError("Виртуальный экран уже подключён.")
        }
        let name = setup.name.isEmpty ? "LumaDeck \(nextNumber)" : setup.name
        let display = try LDVirtualPanel(
            name: name, width: UInt32(mode.width), height: UInt32(mode.height),
            refresh: mode.refresh, retina: mode.retina, hdr: setup.hdr, serial: setup.serial,
            additionalModes: extras, diagonal: setup.options?.diagonal ?? 0)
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
        if item.configuration.hdr {
            guard let screen = NSScreen.screens.first(where: { $0.studioID == id }),
                screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
            else {
                throw StudioError("macOS не подтвердила HDR виртуального дисплея. Попробуйте создать обычный экран.")
            }
        }
        if item.configuration.options?.link?.presentation == .stream {
            guard let target = linked(item.configuration), !busy,
                !occupied.contains(target.id), CGDisplayMirrorsDisplay(target.id) == 0,
                CGDisplayMirrorsDisplay(id) == 0
            else {
                throw StudioError("Для трансляции нужны свободные независимые экраны. Отключите видеоповтор.")
            }
            guard CGPreflightScreenCaptureAccess() else {
                throw StudioError("Сначала дайте LumaDeck доступ к записи экрана в настройках конфиденциальности.")
            }
            let req = try CaptureRequest(
                kind: .display, display: id, target: target.id, occupied: occupied,
                fps: 60, cursor: true, hdr: false, effects: VideoEffects())
            pending = req
            startDisplay(id, request: req, allowPrompt: false)
        }
    }

    public func removeVirtualDisplay(_ id: CGDirectDisplayID) {
        guard virtualDisplayIDs.contains(id) else { return }
        stopCaptures(using: id)
        panels.removeAll { $0.id == id }
        registrations.removeValue(forKey: id)
    }

    public func stopAll() {
        recheckAssociations?.cancel()
        onAssociatedDisplays = nil
        stopPreview()
        panels.removeAll()
        registrations.removeAll()
    }

    @objc private func screenParametersDidChange(_ notification: Notification) {
        for session in sessions { session.pointer.disable() }
        refreshScreens()
        recheckAssociations?.cancel()
        guard onAssociatedDisplays != nil else { return }
        scheduleStreams()
        recheckAssociations = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1200000000)
            guard !Task.isCancelled else { return }
            self?.evaluateAssociations()
        }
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
                fps: fps, cursor: showCursor, hdr: captureHDR, effects: effects, detail: detail)
            start(request)
        } catch { previewError = error.localizedDescription }
    }

    func start(_ request: CaptureRequest, allowPrompt: Bool = true) {
        guard !busy else { return }
        previewError = nil
        permissionDenied = false
        do {
            if request.hdr, !targets.contains(where: { $0.edr && (request.targetID == 0 || request.targetID == $0.id) })
            {
                throw StudioError("Для HDR выберите дисплей с поддержкой расширенного динамического диапазона.")
            }
            pending = request
            if let displayID = request.sourceID {
                startDisplay(displayID, request: request, allowPrompt: allowPrompt)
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

    private func startDisplay(_ displayID: CGDirectDisplayID, request: CaptureRequest, allowPrompt: Bool = true) {
        guard CGPreflightScreenCaptureAccess() || (allowPrompt && CGRequestScreenCaptureAccess()) else {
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
            live.window.canvas.pictureMenu = { [weak self, weak live] in
                guard let self, let live, self.sessions.contains(where: { $0.id == live.id }) else { return nil }
                return live.pictureMenu(self.sessions)
            }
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
        streamTask?.cancel()
        streamQueue.removeAll()
        cancelPending()
        for id in sessions.map(\.id) { stop(id) }
    }
}

extension StudioController: NSWindowDelegate {
    public func windowDidEndLiveResize(_ notification: Notification) {
        (notification.object as? PreviewPanel)?.snapIfNeeded()
    }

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
