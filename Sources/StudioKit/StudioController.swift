import AppKit
import Combine
import ScreenCaptureKit
import VirtualBridge
import LumaLanguage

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
    /// The host owns the normal preview/rollback transaction for an existing mirror pair.
    public var onReapplyMirror: ((CGDirectDisplayID, CGDirectDisplayID) -> Void)?
    private var routes: [CGDirectDisplayID: PresentationRoute] = [:]
    private var suspended = Set<UUID>()
    private var recovery = RecoveryWindow()
    private var retries: [UUID: Task<Void, Never>] = [:]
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
        for retry in retries.values { retry.cancel() }
        retries.removeAll()
        for session in sessions { session.pointer.disable() }
    }

    public var virtualDisplayIDs: [CGDirectDisplayID] { panels.map(\.id) }
    public var automaticDisplays: [VirtualConfiguration] {
        let keys = Set(linkTargets.map(\.key.identity))
        return savedDisplays.filter { item in
            guard let link = item.options?.link else { return item.autoConnect }
            let present = !keys.isDisjoint(with: link.identities)
            if link.rule != .manual { return link.rule.needed(present: present) }
            return item.autoConnect
                && (present || (!link.matchAspect && link.orientationOnly != true && link.presentation == .desktop))
        }
    }

    var linkTargets: [LinkTarget] {
        var devices = [CGDirectDisplayID](repeating: 0, count: 64)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(64, &devices, &count) == .success else { return [] }
        let screens = NSScreen.screens
        return devices.prefix(Int(count)).compactMap { id in
            guard !virtualDisplayIDs.contains(id), let identity = DisplayKey.resolve(id) else { return nil }
            let name = screens.first { $0.studioID == id }?.localizedName ?? L10n.text("Дисплей \(id)", "Display \(id)")
            let size = CGDisplayBounds(id).size
            return LinkTarget(id: id, key: DisplayKey(identity: identity, label: name), size: size)
        }
    }

    private func linked(_ setup: VirtualConfiguration) -> LinkTarget? {
        guard let link = setup.options?.link else { return nil }
        return link.target(in: linkTargets)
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
        updatePresentations()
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
            throw StudioError(
                L10n.text(
                    "Параметры экрана не совпадают с выбранным шаблоном.",
                    "The display settings don’t match the selected preset."))
        }
        _ = try setup.validatedMode()
        let target = linked(setup)
        if let link = setup.options?.link {
            if link.rule == .absent && target != nil {
                throw StudioError(
                    L10n.text(
                        "Для этого режима связанный экран должен быть отключён.",
                        "Disconnect the linked display to use this mode."))
            }
            if target == nil
                && (link.rule == .present || link.presentation != .desktop || link.matchAspect
                    || link.orientationOnly == true)
            {
                throw StudioError(
                    L10n.text(
                        "Подключите связанный дисплей «\(link.display.label)» и убедитесь, что macOS распознала его.",
                        "Connect “\(link.display.label)” and make sure macOS recognizes it."))
            }
        }
        let advertised = try setup.modes(matching: target?.size)
        guard let mode = advertised.first else {
            throw StudioError(L10n.text("Не задано ни одного режима.", "No display modes are available."))
        }
        let extras = advertised.dropFirst().map {
            [NSNumber(value: $0.width), NSNumber(value: $0.height), NSNumber(value: $0.refresh)]
        }
        guard !panels.contains(where: { $0.configuration.serial == setup.serial }) else {
            throw StudioError(
                L10n.text("Виртуальный экран уже подключён.", "This virtual display is already connected."))
        }
        let name = setup.name.isEmpty ? "LumaDeck \(nextNumber)" : setup.name
        let display = try LDVirtualPanel(
            name: name, width: UInt32(mode.width), height: UInt32(mode.height),
            refresh: mode.refresh, retina: mode.retina, hdr: setup.hdr, serial: setup.serial,
            additionalModes: extras, diagonal: setup.options?.diagonal ?? 0, english: L10n.isEnglish)
        nextNumber += 1
        registrations[display.displayID] = display
        panels.append(VirtualPanel(name: name, configuration: setup, id: display.displayID))
        return display.displayID
    }

    /// Called by the host inside its preview/rollback transaction.
    public func validateVirtualDisplay(_ id: CGDirectDisplayID) throws {
        guard let item = panels.first(where: { $0.id == id }), registrations[id] != nil else {
            throw StudioError(
                L10n.text("Виртуальный экран уже отключён.", "This virtual display is already disconnected."))
        }
        if item.configuration.hdr {
            guard let screen = NSScreen.screens.first(where: { $0.studioID == id }),
                screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
            else {
                throw StudioError(
                    L10n.text(
                        "macOS не подтвердила HDR виртуального дисплея. Попробуйте создать обычный экран.",
                        "macOS couldn’t enable HDR on the virtual display. Try creating it with HDR turned off."))
            }
        }
        guard let link = item.configuration.options?.link, link.presentation != .desktop else { return }
        guard let target = linked(item.configuration) else {
            throw StudioError(
                L10n.text(
                    "Связанный дисплей отключён. Повторите подключение.",
                    "The linked display is disconnected. Reconnect it and try again."))
        }
        if link.presentation == .stream {
            try startLinkedVideo(item, target: target)
        } else if CGDisplayMirrorsDisplay(target.id) != id {
            throw StudioError(
                L10n.text(
                    "Связанный дисплей не подтвердил видеоповтор.",
                    "macOS couldn’t confirm mirroring on the linked display."))
        }
        // Only confirmed virtual screens may initiate a later presentation.
        routes[id] = PresentationRoute(destination: target.id)
    }

    public func removeVirtualDisplay(_ id: CGDirectDisplayID) {
        guard virtualDisplayIDs.contains(id) else { return }
        routes.removeValue(forKey: id)
        if let key = panels.first(where: { $0.id == id })?.configuration.id {
            suspended.remove(key)
            retries.removeValue(forKey: key)?.cancel()
        }
        stopCaptures(using: id)
        panels.removeAll { $0.id == id }
        registrations.removeValue(forKey: id)
    }

    public func stopAll() {
        recheckAssociations?.cancel()
        onAssociatedDisplays = nil
        onReapplyMirror = nil
        routes.removeAll()
        suspended.removeAll()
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
            try? await Task.sleep(for: .seconds(1.2))
            for _ in 0..<90 {
                guard !Task.isCancelled, let self else { return }
                if self.mayStartAutomaticStreams() && !self.busy {
                    self.evaluateAssociations()
                    if self.mayStartAutomaticStreams() && !self.busy { return }
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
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
                previewError = L10n.text("Источник отключён.", "The source display was disconnected.")
            } else if request.targetID != 0 {
                if let target = screens.first(where: { $0.studioID == request.targetID }) {
                    sessions.first { $0.id == request.id }?.window.setFrame(target.frame, display: true)
                } else {
                    if let id = request.linkID, let stream = sessions.first(where: { $0.request.id == request.id }),
                        !stream.safeToResume
                    {
                        suspended.insert(id)
                    }
                    stop(request.id)
                    previewError = L10n.text("Экран для вывода отключён.", "The destination display was disconnected.")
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
                throw StudioError(
                    L10n.text(
                        "Для HDR выберите дисплей с поддержкой расширенного динамического диапазона.",
                        "Choose a display that supports HDR."))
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
                L10n.text(
                    "Разрешите LumaDeck запись экрана в настройках конфиденциальности. Затем перезапустите приложение.",
                    "Allow LumaDeck to record the screen in System Settings → Privacy & Security, then reopen LumaDeck."
                )
            return
        }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard pending?.id == request.id else { return }
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw StudioError(
                        L10n.text(
                            "Выбранный экран недоступен для захвата.",
                            "The selected display isn’t available for screen capture."))
                }
                let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                guard !ownApp.isEmpty else {
                    throw StudioError(
                        L10n.text(
                            "Не удалось исключить окна LumaDeck из трансляции.",
                            "LumaDeck couldn’t exclude its own windows from the stream."))
                }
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
                throw StudioError(
                    L10n.text("Выберите доступный экран для вывода.", "Choose an available destination display."))
            }
            var title = targets.first { $0.id == request.sourceID }?.name ?? request.kind.localizedTitle
            if #available(macOS 15.2, *), request.kind != .display {
                let pid = ProcessInfo.processInfo.processIdentifier
                guard !filter.includedApplications.contains(where: { $0.processID == pid }),
                    !filter.includedWindows.contains(where: { $0.owningApplication?.processID == pid })
                else {
                    throw StudioError(
                        L10n.text("Для показа выберите окна другого приложения.", "Choose windows from another app."))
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
            if let configuration = request.linkID {
                guard let owner = panels.first(where: { $0.configuration.id == configuration }),
                    owner.id == request.sourceID, linked(owner.configuration)?.id == request.targetID
                else {
                    throw StudioError(
                        L10n.text(
                            "Назначение связанного показа изменилось. Запустите показ повторно.",
                            "The destination for this linked stream has changed. Start the stream again."))
                }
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
        let interrupted = sessions.first(where: { $0.id == id })
        let canRecover = interrupted?.safeToResume ?? false
        if let key = interrupted?.request.linkID, !canRecover { suspended.insert(key) }
        stop(id)
        previewError = error.localizedDescription
        if let interrupted, canRecover { recover(interrupted.request) }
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
        for retry in retries.values { retry.cancel() }
        retries.removeAll()
        cancelPending()
        for id in sessions.map(\.id) { stop(id) }
    }
}

extension StudioController: NSWindowDelegate {
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard NSEvent.modifierFlags.contains(.option), let session = sessions.first(where: { $0.window === sender }),
            session.request.targetID == 0
        else { return true }
        session.pointer.disable()
        session.window.canvas.selector?.finish()
        sender.orderOut(nil)
        return false
    }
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

/// React to a different target, or to the first break of a protected
/// mirror. Never re-open a rejected confirmation in a notification loop.
struct PresentationRoute {
    var destination: CGDirectDisplayID
    private var awaitingMirror = false

    init(destination: CGDirectDisplayID) { self.destination = destination }

    mutating func change(to next: CGDirectDisplayID?, mirrored: Bool, protect: Bool) -> Bool {
        let newTarget = next ?? 0
        let changed = newTarget != destination
        destination = newTarget
        if mirrored || changed { awaitingMirror = false }
        guard newTarget != 0, !mirrored else { return false }
        if protect, !awaitingMirror {
            awaitingMirror = true
            return true
        }
        return changed
    }
}

struct RecoveryWindow {
    private var lastRetry: [UUID: Date] = [:]

    mutating func allow(_ id: UUID, now: Date = Date()) -> Bool {
        lastRetry = lastRetry.filter { now.timeIntervalSince($0.value) < 7 }
        guard lastRetry[id] == nil else { return false }
        lastRetry[id] = now
        return true
    }
}

extension StudioController {
    private func startLinkedVideo(_ panel: VirtualPanel, target: LinkTarget) throws {
        guard let link = panel.configuration.options?.link, link.presentation == .stream,
            !busy, CGDisplayIsActive(panel.id) != 0, CGDisplayIsActive(target.id) != 0,
            CGDisplayMirrorsDisplay(target.id) == 0, CGDisplayMirrorsDisplay(panel.id) == 0,
            let output = NSScreen.screens.first(where: { $0.studioID == target.id })
        else {
            throw StudioError(
                L10n.text(
                    "Для трансляции нужны свободные независимые экраны. Отключите видеоповтор.",
                    "Streaming requires two available displays. Turn off mirroring and try again."))
        }
        guard CGPreflightScreenCaptureAccess() else {
            throw StudioError(
                L10n.text(
                    "Сначала дайте LumaDeck доступ к записи экрана в настройках конфиденциальности.",
                    "First, allow LumaDeck to record the screen in System Settings → Privacy & Security."))
        }
        let request = try (link.video ?? LinkedVideo()).request(
            source: panel.id, destination: target.id, occupied: occupied,
            presets: presets, configurationID: panel.configuration.id,
            supportsHDR: output.maximumPotentialExtendedDynamicRangeColorComponentValue > 1)
        pending = request
        startDisplay(panel.id, request: request, allowPrompt: false)
    }

    private func updatePresentations() {
        for panel in panels {
            guard mayStartAutomaticStreams(), !busy else { return }
            guard let link = panel.configuration.options?.link, var route = routes[panel.id] else { continue }
            let target = linked(panel.configuration)
            let isMirror = link.presentation == .mirror
            let active = isMirror && target.map { CGDisplayMirrorsDisplay($0.id) == panel.id } == true
            let shouldChange = route.change(
                to: target?.id, mirrored: active, protect: isMirror && link.protectMirror == true)
            routes[panel.id] = route
            guard shouldChange, let target else { continue }
            if isMirror {
                if let onReapplyMirror {
                    onReapplyMirror(panel.id, target.id)
                } else {
                    previewError =
                        L10n.text(
                            "Для восстановления видеоповтора откройте «Расстановка» и выберите источник «\(panel.name)».",
                            "To restore mirroring, open Arrangement and select “\(panel.name)” as the source.")
                }
            } else if link.presentation == .stream {
                let current = sessions.filter { $0.request.linkID == panel.configuration.id }
                if current.contains(where: { $0.request.targetID == target.id }) { continue }
                if suspended.contains(panel.configuration.id) || current.contains(where: { !$0.safeToResume }) {
                    previewError =
                        L10n.text(
                            "Скрытый, изменённый или остановленный кадр не переносится автоматически. Повторите показ вручную.",
                            "Hidden, edited, and paused streams don’t move automatically. Start the stream again manually."
                        )
                    continue
                }
                do {
                    try startLinkedVideo(panel, target: target)
                    for item in current { stop(item.id) }
                } catch { previewError = error.localizedDescription }
            }
        }
    }

    func canResumeLinked(_ panel: VirtualPanel) -> Bool {
        routes[panel.id] != nil && panel.configuration.options?.link?.presentation == .stream
            && !sessions.contains { $0.request.linkID == panel.configuration.id } && !busy
    }

    func resumeLinked(_ panel: VirtualPanel) {
        guard canResumeLinked(panel), mayStartAutomaticStreams(), let target = linked(panel.configuration) else {
            previewError = L10n.text(
                "Подключите связанный дисплей и завершите изменение настроек.",
                "Connect the linked display and finish applying your changes.")
            return
        }
        do {
            try startLinkedVideo(panel, target: target)
            suspended.remove(panel.configuration.id)
            routes[panel.id] = PresentationRoute(destination: target.id)
            previewError = nil
        } catch { previewError = error.localizedDescription }
    }

    private func recover(_ request: CaptureRequest) {
        guard let id = request.linkID ?? request.presetID, request.kind == .display,
            request.linkID != nil || presets.contains(where: { $0.id == id && $0.automatic == true }),
            recovery.allow(id)
        else { return }
        retries[id]?.cancel()
        retries[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.retries.removeValue(forKey: id)
            guard self.mayStartAutomaticStreams(), !self.busy, CGPreflightScreenCaptureAccess(),
                !self.occupied.contains(request.targetID),
                !self.sessions.contains(where: { $0.request.presetID == id || $0.request.linkID == id })
            else { return }
            self.refreshScreens()
            if let key = request.linkID {
                guard let panel = self.panels.first(where: { $0.configuration.id == key }),
                    let target = self.linked(panel.configuration), self.routes[panel.id]?.destination == target.id,
                    target.id == request.targetID, panel.id == request.sourceID
                else { return }
                do { try self.startLinkedVideo(panel, target: target) } catch {
                    self.previewError = error.localizedDescription
                }
            } else if let item = self.presets.first(where: { $0.id == id && $0.automatic == true }) {
                self.restore(item, automatic: true)
            }
        }
    }
}
