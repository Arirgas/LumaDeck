import LumaLanguage
import SwiftUI
import DeviceKit
import AppKit
import Combine
import DeckCore
import LightKit
import StudioKit
import MonitorKit
import ServiceManagement

extension DeckCore.OutboundPolicy: DeviceKit.RemoteAuthorization {}

enum Page: String, CaseIterable, Identifiable {
    case overview = "Обзор", modes = "Разрешение", light = "Свет и цвет"
    case monitor = "Монитор", layout = "Расстановка", studio = "Студия"
    case profiles = "Профили", settings = "Настройки"
    case remote = "Пульт ТВ", overrides = "Параметры EDID", automation = "Автоматизация", sound = "Звук"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "rectangle.grid.2x2"
        case .modes: return "arrow.up.left.and.arrow.down.right"
        case .light: return "sun.max"
        case .monitor: return "slider.horizontal.3"
        case .layout: return "rectangle.connected.to.line.below"
        case .studio: return "pip"
        case .profiles: return "square.stack.3d.up"
        case .settings: return "gearshape"
        case .remote: return "tv"
        case .overrides: return "display.and.arrow.down"
        case .automation: return "command"
        case .sound: return "waveform"
        }
    }
}

struct SceneProfile: Identifiable, Codable {
    var id = UUID()
    let name: String
    let map: [Mapping]
    let light: [String: LightSettings]
    var date = Date()
    var appearance: [String: PanelAppearance]?
}

struct Preferences: Codable {
    var profiles: [SceneProfile] = []
    var favorites: [String: [PixelSize]] = [:]
    var group: Set<String> = []
    var shortcuts = false
    var sync = false
    var syncNits: Bool?
    var protection: UUID?
    var matchScale: Bool?
    var matchRate: Bool?
    var matchResolution: Bool?
    var adaptive: Bool?
    var primary: String?
    var alignment: [Placement]?
    var keepAwake: Bool?
    var displayOptions: [String: ScreenPolicy]?
    var grid: Int?
    var accessories: [Accessory]?
    var extraGroups: [DisplayGroup]?
    var rules: [SceneRule]?
    var actions: [CustomAction]?
    var keyBindings: [String: KeyBinding]?
    var hudStyle: String?
    var hudLocation: String?
    var followPointer: Bool?
    var allowRemote: Bool?
    var offlineMode: Bool?
    var autoHideBuiltIn: Bool?
    var followBuiltIn: Bool?
    var largeControls: Bool?
    var menuFeedback: Bool?
    var showNits: Bool?
    var externalFeedback: Bool?
    var profilePair: [String: ICCSwitch]?
    var onConnection: UUID? = nil
    var includeLayoutOnConnection: Bool? = nil
    var autoLight = false
    var dayStart = 8
    var eveningStart = 20
    var dayTemp = 6500.0
    var eveningTemp = 4100.0
}

@MainActor final class Deck: ObservableObject {
    @Published var screens: [Screen] = []
    @Published var selected: UInt32 = CGMainDisplayID()
    @Published var page = Page.overview
    @Published var message: String?
    @Published var preferences: Preferences {
        didSet {
            if let data = try? JSONEncoder().encode(preferences) {
                UserDefaults.standard.set(data, forKey: Self.prefsKey)
            }
        }
    }
    let forcedOffline = CommandLine.arguments.dropFirst().contains("--offline")
    private(set) var access = OutboundPolicy()
    var offline: Bool { forcedOffline || (preferences.offlineMode ?? true) }

    func setOffline(_ enabled: Bool) {
        guard !forcedOffline, enabled != offline else { return }
        access.revoke()
        access = OutboundPolicy(offline: enabled)
        preferences.offlineMode = enabled
        registerKeys()
    }

    @Published var remaining = 0
    @Published var sceneLabel: String?
    var playback: ProfilePlayback?
    @Published var busy = false
    @Published var loginStatus: SMAppService.Status = .notRegistered
    @Published var profiles: [ICCFile] = []
    var open: (Page) -> Void = { _ in }
    var quit: () -> Void = {}
    var registerKeys: () -> Void = {}
    var showPrompt: (Bool) -> Void = { _ in }
    var hud: (String, String, Double?) -> Void = { _, _, _ in }
    let curtains = Curtains()
    let actions = ActionContext()
    let windows = WindowRecall()
    let integrations = IntegrationHub()
    var showRemote: (Screen) -> Void = { _ in }
    let tools = ScreenTools()
    private var automaticAlignment = false
    private var undoPolicy: (() -> Void)?
    private var policyAttempts = [String: Date]()
    let mixer = AudioMixer()
    let console = HTTPConsole()
    private var followedLevel: Double?
    private var followedNits: Double?
    private var followedKeys = Set<String>()
    private var followingTimer: AnyCancellable?
    private(set) var stopped = false
    private var handledConnection = false
    let light = LightController()
    let studio = StudioController()
    var current: Screen? { screens.first { $0.id == selected } ?? screens.first }
    var available: [Screen] { screens.filter { $0.active && $0.mirroredBy == 0 } }
    var locked: Bool { remaining > 0 || busy || MonitorControl.configurationBusy }
    private static let prefsKey = "LumaDeck.Preferences.v1"
    private var subscriptions = Set<AnyCancellable>()
    private var pending: (commit: () throws -> Void, undo: () throws -> Void)?
    private var countdown: Timer?
    private var lastAutoTemp: Double?
    @Published var history: [String] = []
    private var lastHDR = [String: Int]()
    private var lastEventScreens: [Screen] = []
    private var protectionTask: Task<Void, Never>?
    private var preventAutomaticUntil = Date.distantPast
    private var autoVirtualQueue = [VirtualConfiguration]()
    private var pendingAutoDisplay: VirtualConfiguration?
    private var handledMinute: Int = -1
    private var reacting = false
    private var lastApp: String?
    private var lastSet = Set<String>()

    init() {
        let data = UserDefaults.standard.data(forKey: Self.prefsKey) ?? Data()
        var saved = (try? JSONDecoder().decode(Preferences.self, from: data)) ?? Preferences()
        // Resolve the legacy default once. Adding an action later must never
        // implicitly enable the network, even on the next launch.
        saved.offlineMode = OutboundPolicy.offlineMode(saved: saved.offlineMode, accessories: saved.accessories ?? [])
        preferences = saved
        access = OutboundPolicy(offline: offline)
        curtains.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        light.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        studio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        refresh()
    }

    func start() {
        loginStatus = SMAppService.mainApp.status
        lastEventScreens = screens
        for item in screens { lastHDR[item.key] = item.hdr }
        autoVirtualQueue = studio.automaticDisplays
        studio.onAssociatedDisplays = { [weak self] items in
            guard let self, !self.stopped else { return }
            for item in items where !self.autoVirtualQueue.contains(item) { self.autoVirtualQueue.append(item) }
            if self.pendingAutoDisplay == nil { self.nextVirtual() }
        }
        MonitorControl.coordinateChanges { [weak self] in
            self.map { !$0.stopped && $0.remaining == 0 && !$0.busy } ?? false
        }
        studio.onReapplyMirror = { [weak self] source, destination in
            guard let self, !self.stopped, !self.locked, self.studio.virtualDisplayIDs.contains(source),
                !self.studio.virtualDisplayIDs.contains(destination)
            else { return }
            self.refresh()
            guard let virtual = self.available.first(where: { $0.id == source && $0.isCurrent }),
                let target = self.screens.first(where: { $0.id == destination && $0.isCurrent && $0.inUse }),
                target.mirroredBy != source
            else { return }
            self.mirror(target, source: virtual)
        }
        studio.mayStartAutomaticStreams = { [weak self] in self.map { !$0.locked && !$0.stopped } ?? false }
        windows.mayRestore = { [weak self] in self.map { !$0.locked && !$0.stopped } ?? false }
        windows.changed(screens)
        integrations.start(self)
        queueProtection()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification).sink {
            [weak self] _ in self?.actions.cancel()
        }.store(in: &subscriptions)
        installRules()
        startFollowing()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in
                self?.actions.cancel(); self?.curtains.clear(); self?.integrations.lifecycle(.sleep)
            }.store(in: &subscriptions)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.nextVirtual() }
        let config = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
        config
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh(connectionEvent: true) }.store(in: &subscriptions)
        // LightController suspends its transfer curves before sleep and
        // session switches. The same UUIDs and hour can still be active later.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.didWakeNotification)
            .merge(
                with: workspace.publisher(for: NSWorkspace.screensDidWakeNotification),
                workspace.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification)
            )
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh(connectionEvent: true)
                self?.scheduleTemperature(force: true)
            }.store(in: &subscriptions)
        Timer.publish(every: 30, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            self?.scheduleTemperature()
        }.store(in: &subscriptions)
        scheduleTemperature()
        Task {
            let entries = await Task.detached { ICCFile.installed() }.value
            self.profiles = entries
            self.queueProtection()
        }
    }

    func refresh(connectionEvent: Bool = false) {
        let next = Screen.all()
        screens = next
        if !next.contains(where: { $0.id == selected }) { selected = next.first?.id ?? 0 }
        light.refresh()
        if !stopped { syncTools() }
        if connectionEvent && !stopped {
            actions.cancel()
            windows.changed(screens); handledConnection = false; curtains.clear(); processChange()
        }
        let connected = Set(available.map(\.key))
        defer { lastSet = connected }
        guard connected != lastSet, connectionEvent, !locked, !handledConnection, Date() >= preventAutomaticUntil else {
            return
        }
        if connected.count == available.count,
            let match = preferences.profiles.first(where: { $0.id == preferences.onConnection }),
            connected == Set(match.light.keys)
        {
            let restoreLayout = preferences.includeLayoutOnConnection == true
            let exact = Set(screens.filter(\.inUse).map(\.key)) == Set(match.map.map(\.key))
            if restoreLayout && exact {
                apply(match)
            } else {
                applyLight(match)
            }
        } else {
            scheduleTemperature(force: true)
        }
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { message = error.localizedDescription }
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func hasStar(_ size: PixelSize, for screen: Screen) -> Bool {
        preferences.favorites[screen.key]?.contains(size) ?? false
    }

    func star(_ size: PixelSize, for screen: Screen) {
        if hasStar(size, for: screen) {
            preferences.favorites[screen.key]?.removeAll { $0 == size }
        } else {
            preferences.favorites[screen.key, default: []].append(size)
        }
    }

    func targets(_ screen: Screen, reportConflict: Bool = true) -> [Screen] {
        let named = activeGroup(screen)
        let group = named?.members ?? preferences.group
        if (named != nil || preferences.sync) && group.contains(screen.key) {
            let members = available.filter {
                group.contains($0.key) && activeGroup($0)?.id == named?.id
                    && (named?.plan.receives($0.key, from: screen.key) ?? true)
            }
            guard Set(members.map(\.key)).count == members.count else {
                if reportConflict {
                    message = L10n.text(
                        "Не удалось синхронизировать экраны с одинаковыми идентификаторами.",
                        "Displays with the same ID can’t be synced.")
                }
                return []
            }
            return members
        }
        return [screen]
    }

    func adjust(_ value: Double, _ path: WritableKeyPath<LightSettings, Double>, _ screen: Screen) {
        let syncPlan = activeGroup(screen)?.plan ?? SyncPlan()
        let behavior = syncPlan.behavior(linkName(path))
        let members = behavior == .separate ? [screen] : targets(screen)
        let old = light.settings(screen.id)[keyPath: path]
        guard screen.isCurrent, !members.isEmpty, value.isFinite else { return }
        if path == \.brightness {
            let previous = syncByNits(screen) ? light.nits(screen.id) : nil
            light.setBrightness(min(1, max(0, value)), for: screen.id)
            shareBrightness(from: screen, old: old, oldNits: previous, with: members)
            return
        }
        for target in members where target.isCurrent {
            let value =
                screen.id == target.id
                ? value
                : behavior.matched(
                    from: old, to: value, range: limits(path, screen),
                    current: light.settings(target.id)[keyPath: path], limits: limits(path, target),
                    normalized: syncPlan.normalized)
            if path == \.boost && !light.supportsBoost(target.id) { continue }
            var settings = light.settings(target.id)
            settings[keyPath: path] = value
            light.apply(settings, for: target.id)
        }
    }

    private func shareBrightness(from source: Screen, old: Double, oldNits: Double?, with members: [Screen]) {
        let plan = activeGroup(source)?.plan ?? SyncPlan()
        let behavior = plan.behavior("Яркость")
        let level = light.brightness(source.id)
        let nits = syncByNits(source) ? light.nits(source.id) : nil
        for peer in members where peer.id != source.id && peer.isCurrent && behavior != .separate {
            if let nits {
                if behavior == .level, light.setNits(nits, for: peer.id) { continue }
                if behavior == .delta, let oldNits, let now = light.nits(peer.id),
                    light.setNits(max(0, now + nits - oldNits), for: peer.id)
                {
                    continue
                }
            }
            let value = behavior.matched(
                from: old, to: level, range: limits(\.brightness, source), current: light.brightness(peer.id),
                limits: limits(\.brightness, peer), normalized: plan.normalized)
            light.setBrightness(value, for: peer.id)
        }
        // Do not feed a just-sent delta back through the built-in panel timer.
        if preferences.followBuiltIn == true, let panel = members.first(where: { $0.builtin && $0.isCurrent }) {
            followedLevel = light.brightness(panel.id)
            followedNits = syncByNits(panel) ? light.nits(panel.id) : nil
            followedKeys = Set(targets(panel, reportConflict: false).filter { $0.id != panel.id }.map(\.key))
        }
    }

    func scheduleTemperature(force: Bool = false) {
        let p = preferences
        guard p.autoLight, !locked else { lastAutoTemp = nil; return }
        let hour = Calendar.current.component(.hour, from: Date())
        guard let day = TemperatureSchedule.isDay(at: hour, dayStart: p.dayStart, eveningStart: p.eveningStart)
        else { lastAutoTemp = nil; return }
        let t = day ? p.dayTemp : p.eveningTemp
        guard force || lastAutoTemp != t else { return }
        for screen in available where screen.isCurrent {
            var setting = light.settings(screen.id)
            setting.temperature = t
            light.apply(setting, for: screen.id)
        }
        lastAutoTemp = t
    }

    func save(_ name: String, color: Bool = false, rotation: Bool = false) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !locked else { return }
        let map = Mapping.snapshot(screens)
        guard Set(map.map(\.key)).count == map.count else {
            message = L10n.text(
                "У двух экранов совпадают идентификаторы. Не удалось сохранить профиль.",
                "Two displays share the same ID. The profile couldn’t be saved.")
            return
        }
        var state: [String: LightSettings] = [:]
        for screen in available { state[screen.key] = light.settings(screen.id) }
        var extras: [String: PanelAppearance]?
        if color || rotation {
            guard !available.contains(where: { light.hasTemporaryProfile($0.id) }) else {
                message = L10n.text("Сначала завершите примерку ICC.", "Finish previewing the ICC profile first.");
                return
            }
            extras = Dictionary(
                uniqueKeysWithValues: available.map {
                    ($0.key, PanelAppearance(screen: $0, color: color, rotation: rotation))
                })
        }
        preferences.profiles.insert(.init(name: name, map: map, light: state, appearance: extras), at: 0)
        registerKeys()
    }

    func applyLight(_ profile: SceneProfile) {
        guard !locked else { return }
        guard Set(available.map(\.key)).count == available.count else {
            message = L10n.text(
                "Профиль не применён. У нескольких дисплеев совпадают идентификаторы.",
                "Several displays share the same ID. The profile wasn’t applied.")
            return
        }
        var count = 0
        for screen in available where screen.isCurrent {
            if let settings = profile.light[screen.key] { light.apply(settings, for: screen.id); count += 1 }
        }
        if count == 0 {
            message = L10n.text(
                "Дисплеи из профиля не подключены.", "None of the displays in this profile are connected.")
        } else {
            hud("square.stack.3d.up", profile.name, nil)
        }
    }

    func useMode(_ mode: Mode, screen: Screen, forceScale: Bool = false) {
        guard !locked, screen.isCurrent, forceScale || mode != screen.current else { return }
        let group = activeGroup(screen)
        let syncResolution = (group?.matchResolution ?? (group == nil ? preferences.matchResolution : nil)) == true
        let syncScale = (group?.matchScale ?? preferences.matchScale) == true || (forceScale && !syncResolution)
        let syncRate = (group?.matchRate ?? (group == nil ? preferences.matchRate : nil)) == true
        var plan = [Mapping(key: screen.key, mode: mode, origin: Position(screen.bounds.origin))]
        if syncScale || syncResolution || syncRate {
            for peer in targets(screen) where peer.id != screen.id {
                guard let current = peer.current else { continue }
                let matching = eligibleMode(
                    from: screen, mode: mode, peer: peer, group: group, resolution: syncResolution, scale: syncScale,
                    frequency: syncRate)
                if let matching, matching != current {
                    plan.append(Mapping(key: peer.key, mode: matching, origin: Position(peer.bounds.origin)))
                } else if matching == nil {
                    logEvent(
                        L10n.text("Нет подходящего режима для «\(peer.name)».", "No matching mode for “\(peer.name)”."))
                }
            }
        }
        guard plan.count > 1 || mode != screen.current else {
            message = L10n.text(
                "Нет изменений. Проверьте состав группы и доступные режимы.",
                "Nothing changed. Check the group members and their available modes.")
            return
        }
        tryMap(plan, arrange: false) { [weak self] in self?.updateProtections(plan) }
    }
    private func updateProtections(_ plan: [Mapping]) {
        for item in plan {
            guard let m = item.mode, var policy = preferences.displayOptions?[item.key] else { continue }
            if policy.size != nil { policy.size = m.size }
            if policy.rate != nil { policy.rate = m.hundredths }
            preferences.displayOptions?[item.key] = policy
        }
    }

    func apply(_ profile: SceneProfile) {
        guard !locked else { return }
        if profile.appearance != nil {
            message = nil
            do {
                playback = try ProfilePlayback(profile, live: Screen.all())
                advanceScene(true)
            } catch { message = error.localizedDescription }
            return
        }
        if ModeMatching.sameLayout(profile.map, Mapping.snapshot(screens)) {
            applyLight(profile); return
        }
        tryMap(profile.map) { [weak self] in self?.applyLight(profile) }
    }

    func move(to positions: [String: Position], main: String) {
        guard let base = positions[main] else { return }
        var map = Mapping.snapshot(screens)
        for i in map.indices where map[i].mirror == nil {
            if let p = positions[map[i].key] { map[i].origin = p.relative(to: base) }
        }
        tryMap(map)
    }

    func mirror(_ screen: Screen, source: Screen?) {
        var map = Mapping.snapshot(screens)
        guard let index = map.firstIndex(where: { $0.key == screen.key }) else { return }
        map[index].mirror = source?.key
        map[index].mode = nil
        if let source, screen.main {
            let base = Position(source.bounds.origin)
            for i in map.indices { map[i].origin = map[i].origin.relative(to: base) }
        } else if source == nil, let main = available.first {
            map[index].origin = Position(CGPoint(x: main.bounds.width, y: 0))
        }
        tryMap(map)
    }

    func tryMap(_ map: [Mapping], arrange: Bool = true, onKeep: @escaping () -> Void = {}) {
        guard !locked else { return }
        message = nil
        do {
            let live = Screen.all()
            let rollback = try DisplayRollback(before: Mapping.snapshot(live), changing: map, arrange: arrange)
            try Changes.apply(map, screens: live, preview: true, arrange: arrange)
            confirm {
                try Changes.apply(map, screens: Screen.all(), preview: false, arrange: arrange)
                self.refresh()
                onKeep()
            } undo: {
                try rollback.restore()
            }
        } catch { message = error.localizedDescription }
    }

    func custom(_ screen: Screen, width: Int, height: Int, hz: Double) {
        guard screen.active, !studio.virtualDisplayIDs.contains(screen.id) else { return }
        addVirtual(width: width, height: height, hz: hz, retina: true, mirror: screen)
    }

    /// The OS can automatically mirror the physical panel even for a request
    /// for an extended desktop. Require confirmation in both workflows.
    func addVirtual(
        width: Int, height: Int, hz: Double, retina: Bool, mirror: Screen? = nil,
        configuration: VirtualConfiguration? = nil
    ) {
        guard !locked else { return }
        message = nil
        busy = true
        let previousSelection = selected
        Task {
            defer { busy = false }
            var created: UInt32?
            var fallback: ([Mapping], DisplayRollback)?
            do {
                let live = Screen.all()
                if let mirror { _ = try DisplaySafety.checked(mirror, in: live) }
                let original = Mapping.snapshot(live)
                try Mapping.validate(original, available: Set(original.map(\.key)))
                let bounds = Dictionary(uniqueKeysWithValues: live.filter(\.inUse).map { ($0.key, $0.bounds) })
                let recovery = try DisplayRollback(before: original, changing: original, arrange: true)
                fallback = (original, recovery)
                let virtual = try studio.createVirtualDisplay(
                    width: width, height: height, refresh: hz, retina: retina, configuration: configuration)
                created = virtual
                var source: Screen?
                for _ in 0..<32 {
                    try await Task.sleep(nanoseconds: 125_000_000)
                    if CGDisplayIsOnline(virtual) != 0, CGDisplayCopyDisplayMode(virtual) != nil {
                        source = Screen.all().first { $0.id == virtual && $0.current != nil }
                        if source != nil { break }
                    }
                }
                refresh()
                guard let source, let mode = source.current else {
                    throw DisplayError(
                        L10n.text(
                            "macOS не зарегистрировала новый экран. Попробуйте меньший размер или частоту.",
                            "macOS couldn’t add the display. Try a lower resolution or refresh rate."))
                }
                // Quartz may mirror any previously independent physical panel
                // automatically. Restore its exact mode and origin before presenting
                // the new screen. Do not disturb an unrelated hot-plug.
                if let mirror {
                    _ = try DisplaySafety.checked(mirror, in: screens)
                    guard mode.size.isHiDPI || !retina else {
                        throw DisplayError(
                            L10n.text("macOS не предоставила режим HiDPI.", "macOS didn’t provide a HiDPI mode."))
                    }
                }
                let now = Mapping.snapshot(screens)
                guard Set(now.map(\.key)) == Set(original.map(\.key)).union([source.key]) else {
                    throw DisplayError(
                        L10n.text(
                            "Во время создания изменился состав дисплеев.",
                            "The connected displays changed during setup."))
                }
                if mirror != nil || VirtualLayout.needsRepair(previous: original, now: now, virtual: source.key) {
                    let plan = try VirtualLayout.adding(
                        key: source.key, mode: mode, to: original, bounds: bounds, mirroring: mirror?.key)
                    try Changes.apply(plan, screens: screens, preview: true)
                    try await Task.sleep(nanoseconds: 500_000_000)
                    refresh()
                    guard let current = screens.first(where: { $0.key == source.key }), current.active,
                        current.mirroredBy == 0,
                        original.filter({ $0.key != mirror?.key && $0.mirror == nil }).allSatisfy({ item in
                            self.available.contains(where: { $0.key == item.key })
                        })
                    else {
                        throw DisplayError(
                            L10n.text(
                                "macOS не подтвердила независимые рабочие столы.",
                                "macOS didn’t confirm the extended desktop."))
                    }
                }
                selected = virtual
                confirm {
                    guard source.isCurrent else {
                        throw DisplayError(
                            L10n.text("Виртуальный экран отключён.", "The virtual display disconnected."))
                    }
                    try self.studio.validateVirtualDisplay(virtual)
                    if let mirror, !mirror.isCurrent || CGDisplayMirrorsDisplay(mirror.id) != virtual {
                        throw DisplayError(
                            L10n.text("Система не подтвердила видеоповтор.", "macOS didn’t confirm mirroring."))
                    }
                } undo: {
                    self.studio.removeVirtualDisplay(virtual)
                    self.selected = previousSelection
                    self.checkReleasedDisplay(virtual, original: original, recovery: recovery)
                }
            } catch {
                if let created {
                    studio.removeVirtualDisplay(created);
                    if let (prior, undo) = fallback { checkReleasedDisplay(created, original: prior, recovery: undo) }
                }
                autoVirtualQueue.removeAll(); pendingAutoDisplay = nil
                refresh()
                message = error.localizedDescription
            }
        }
    }

    private func checkReleasedDisplay(_ id: UInt32, original: [Mapping], recovery: DisplayRollback) {
        Task { [weak self] in
            for _ in 0..<18 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self, !self.stopped, !self.locked else { return }
                if CGDisplayIsOnline(id) != 0 { continue }
                let latest = Mapping.snapshot(Screen.all())
                guard Set(latest.map(\.key)) == Set(original.map(\.key)), latest.count == original.count else { return }
                if !ModeMatching.sameLayout(original, latest) {
                    do { try recovery.restore() } catch { self.message = error.localizedDescription }
                }
                self.refresh()
                return
            }
        }
    }
    private func setConnection(
        _ screen: Screen, enabled: Bool, preview: Bool,
        confirming: Bool = false
    ) throws {
        let live = Screen.all()
        let current = try DisplaySafety.checked(screen, in: live)
        if confirming && current.inUse != enabled {
            throw DisplayError(
                L10n.text(
                    "macOS не подтвердила состояние подключения дисплея.",
                    "macOS didn’t confirm the display connection change."))
        }
        if !confirming && current.inUse == enabled {
            if preview {
                throw DisplayError(
                    L10n.text(
                        "Состояние дисплея уже изменилось. Обновите список.",
                        "The display connection has changed. Refresh the list."))
            }
            return
        }
        if !enabled {
            let active = live.filter { $0.active && $0.mirroredBy == 0 }.map(\.id)
            guard DisplaySafety.canDisconnect(current.id, active: active, virtual: studio.virtualDisplayIDs) else {
                throw DisplayError(
                    L10n.text(
                        "Перед отключением подключите ещё один физический дисплей.",
                        "Connect another physical display before disconnecting this one."))
            }
        }
        try Changes.enable(current.id, enabled: enabled, preview: preview)
    }

    func toggleConnection(_ screen: Screen) {
        guard !locked, !screen.main else { return }
        let connect = !screen.inUse
        do {
            try setConnection(screen, enabled: connect, preview: true)
            confirm {
                try self.setConnection(screen, enabled: connect, preview: false, confirming: true)
            } undo: {
                try self.setConnection(screen, enabled: !connect, preview: false)
            }
        } catch { message = error.localizedDescription }
    }

    func rotate(_ screen: Screen, degrees: Int) {
        guard !locked else { return }
        do {
            let current = try DisplaySafety.checked(screen, in: Screen.all())
            guard current.rotation != degrees else { return }
            try Changes.rotate(screen.id, to: degrees)
            confirm {
                let latest = try DisplaySafety.checked(screen, in: Screen.all())
                if latest.rotation != degrees {
                    throw DisplayError(
                        L10n.text("Поворот не подтверждён системой.", "macOS didn’t confirm the rotation."))
                }
            } undo: {
                _ = try DisplaySafety.checked(screen, in: Screen.all())
                try Changes.rotate(screen.id, to: current.rotation)
            }
        } catch { message = error.localizedDescription }
    }

    /// Presets and ICC profiles can replace a system transfer curve. Remove
    /// our effects before switching, and restore them if the preview fails.
    private func previewColor(
        _ screen: Screen, apply: () throws -> Void,
        verify: @escaping (Screen) -> Bool,
        revert: @escaping () throws -> Void
    ) throws {
        let previous = light.settings(screen.id)
        let hadHardware = light.hasHardware(screen.id)
        let restoreEffects = { [weak self] in
            guard let self, screen.isCurrent else { return }
            self.light.refresh()
            var effects = previous
            // A hardware brightness change made during the preview belongs
            // to the user. Restore the earlier software effects only.
            if hadHardware || self.light.hasHardware(screen.id) {
                effects.brightness = self.light.brightness(screen.id)
            }
            self.light.apply(effects, for: screen.id)
        }
        light.reset(screen.id)
        do {
            if let error = light.notice(screen.id) { throw DisplayError(error) }
            try apply()
        } catch {
            restoreEffects()
            throw error
        }
        confirm {
            let latest = try DisplaySafety.checked(screen, in: Screen.all())
            guard verify(latest) else {
                throw DisplayError(
                    L10n.text(
                        "macOS не подтвердила изменение настроек цвета.", "macOS didn’t confirm the color changes."))
            }
        } undo: {
            _ = try DisplaySafety.checked(screen, in: Screen.all())
            defer { restoreEffects() }
            try revert()
        }
    }

    func changePreset(_ screen: Screen, index: Int) {
        guard !locked else { return }
        do {
            let current = try DisplaySafety.checked(screen, in: Screen.all())
            let old = current.presets.filter { $0.value == current.activePreset }
            guard old.count == 1, let original = old.first?.key, let name = current.presets[index] else {
                throw DisplayError(
                    L10n.text(
                        "Не удалось однозначно определить пресет дисплея.", "Couldn’t identify a unique display preset."
                    ))
            }
            guard original != index else { return }
            try previewColor(current) {
                try Changes.preset(current.id, index: index)
            } verify: {
                $0.activePreset == name
            } revert: {
                try Changes.preset(current.id, index: original)
            }
        } catch { message = error.localizedDescription }
    }

    func changeHDR(_ screen: Screen, to enabled: Bool) {
        guard !locked else { return }
        do {
            let current = try DisplaySafety.checked(screen, in: Screen.all())
            guard current.hdr != (enabled ? 1 : 0) else { return }
            guard current.hdr >= 0, !light.hasTemporaryProfile(screen.id) else {
                throw DisplayError(
                    L10n.text(
                        "HDR недоступен. Если идёт примерка цветового профиля, завершите её.",
                        "HDR is unavailable. If you’re previewing a color profile, finish the preview first."))
            }
            try Changes.hdr(screen.id, enabled: enabled)
            confirm {
                let latest = try DisplaySafety.checked(screen, in: Screen.all())
                guard latest.hdr == (enabled ? 1 : 0) else {
                    throw DisplayError(
                        L10n.text("macOS не подтвердила изменение HDR.", "macOS didn’t confirm the HDR change."))
                }
            } undo: {
                _ = try DisplaySafety.checked(screen, in: Screen.all())
                try Changes.hdr(screen.id, enabled: current.hdr == 1)
            }
        } catch { message = error.localizedDescription }
    }

    func changeICC(_ screen: Screen, url: URL?) {
        guard !locked else { return }
        do {
            let current = try DisplaySafety.checked(screen, in: Screen.all())
            guard !light.hasTemporaryProfile(screen.id) else {
                throw DisplayError(
                    L10n.text(
                        "Сначала завершите примерку цветового профиля в разделе коррекции цвета.",
                        "Finish the color profile preview in Brightness & Color first."))
            }
            let previous = current.customICC.map { URL(fileURLWithPath: $0) }
            guard previous?.path != url?.path else { return }
            try previewColor(current) {
                try Changes.profile(current.id, url: url)
            } verify: { latest in
                let actual = latest.customICC.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
                return actual == url?.resolvingSymlinksInPath()
            } revert: {
                try Changes.profile(current.id, url: previous)
            }
        } catch { message = error.localizedDescription }
    }

    private func confirm(_ keep: @escaping () throws -> Void, undo: @escaping () throws -> Void) {
        curtains.clear()
        pending = (keep, undo)
        remaining = 15
        let end = Date().addingTimeInterval(15)
        showPrompt(true)
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pending != nil else { return }
                self.remaining = max(0, Int(ceil(end.timeIntervalSinceNow)))
                if self.remaining == 0 { self.finish(false) }
            }
        }
        countdown = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func finish(_ requested: Bool) {
        var keep = requested
        guard let change = pending else { return }
        countdown?.invalidate()
        pending = nil
        remaining = 0
        showPrompt(false)
        do {
            if keep { try change.commit() } else { try change.undo() }
        } catch {
            message = error.localizedDescription
            if keep {
                keep = false
                do { try change.undo() } catch {
                    message =
                        L10n.text("Ошибка при возврате настроек. ", "Couldn’t restore your settings. ")
                        + error.localizedDescription
                }
            }
        }
        if !keep && !stopped {
            if automaticAlignment { preferences.adaptive = false }
            undoPolicy?()
        }
        let wasPolicy = undoPolicy != nil
        undoPolicy = nil
        automaticAlignment = false
        if !stopped && !keep && !wasPolicy && preferences.protection != nil {
            preferences.protection = nil
            logEvent(
                L10n.text("Закрепление снято после отмены настроек.", "Reverting the change unpinned the profile."))
        }
        preventAutomaticUntil = Date().addingTimeInterval(3)
        refresh()
        if keep && !stopped {
            if (preferences.adaptive == true && preferences.protection == nil) || wasPolicy {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in self?.queueProtection() }
            }
            for s in screens where s.hdr >= 0 && lastHDR[s.key] != s.hdr {
                if let original = lastHDR[s.key], original >= 0, playback?.profile.appearance?[s.key]?.icc == nil {
                    offerColor(s)
                }
                lastHDR[s.key] = s.hdr
            }
        }
        if playback != nil { advanceScene(keep) }
        if let item = pendingAutoDisplay {
            pendingAutoDisplay = nil
            if keep && studio.isConnected(item) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in self?.nextVirtual() }
            } else {
                autoVirtualQueue.removeAll()
            }
        }
    }

    func stop() {
        stopped = true
        access.revoke()
        actions.cancel()
        curtains.clear()
        followingTimer?.cancel()
        protectionTask?.cancel(); autoVirtualQueue.removeAll()
        finish(false)
        integrations.stop()
        tools.stop()
        mixer.stop()
        console.stop()
        light.restoreAll()
        studio.stopAll()
    }
}

extension Deck {
    func flag(_ key: WritableKeyPath<Preferences, Bool?>) -> Binding<Bool> {
        Binding(get: { self.preferences[keyPath: key] ?? false }, set: { self.preferences[keyPath: key] = $0 })
    }

    func activeGroup(_ screen: Screen) -> DisplayGroup? {
        preferences.extraGroups?.first { $0.enabled && $0.members.contains(screen.key) }
    }
    private func syncByNits(_ screen: Screen) -> Bool {
        activeGroup(screen)?.syncNits ?? preferences.syncNits ?? false
    }
    func adjustNits(_ value: Double, _ screen: Screen) {
        let members = activeGroup(screen)?.plan.behavior("Яркость") == .separate ? [screen] : targets(screen)
        let old = light.brightness(screen.id)
        let previous = light.nits(screen.id)
        guard !members.isEmpty, screen.isCurrent, value.isFinite, light.setNits(value, for: screen.id) else {
            message = L10n.text(
                "Панель не приняла значение яркости в нитах.",
                "The display didn’t accept that brightness level in nits.")
            return
        }
        shareBrightness(from: screen, old: old, oldNits: previous, with: members)
    }

    func create(_ configuration: VirtualConfiguration) {
        guard !studio.isConnected(configuration) else {
            message = L10n.text("Этот экран уже подключён.", "This display is already connected."); return
        }
        let target = studio.mirrorTarget(for: configuration).flatMap { id in Screen.all().first { $0.id == id } }
        addVirtual(
            width: configuration.width, height: configuration.height, hz: configuration.refresh,
            retina: configuration.retina, mirror: target, configuration: configuration)
    }
    private func nextVirtual() {
        guard !stopped, !autoVirtualQueue.isEmpty else { return }
        guard !locked else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.nextVirtual() }
            return
        }
        while !autoVirtualQueue.isEmpty {
            let item = autoVirtualQueue.removeFirst()
            guard !studio.isConnected(item), studio.automaticDisplays.contains(item) else { continue }
            pendingAutoDisplay = item
            create(item)
            break
        }
    }

    func logEvent(_ text: String) {
        history.insert(Date().formatted(date: .omitted, time: .standard) + "   " + text, at: 0)
        history = Array(history.prefix(50))
    }

    func removeReferences(to id: UUID) {
        preferences.rules?.removeAll { $0.profile == id }
        if preferences.protection == id { preferences.protection = nil }
        preferences.keyBindings?[id.uuidString] = nil
        registerKeys()
    }

    private func installRules() {
        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] event in
                guard let self, let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                    let bundle = app.bundleIdentifier
                else { return }
                let old = self.lastApp
                self.lastApp = bundle
                guard old != bundle, bundle != Bundle.main.bundleIdentifier else { return }
                self.fire(.application, detail: bundle)
            }.store(in: &subscriptions)
        center.publisher(for: NSWorkspace.didWakeNotification).debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.integrations.lifecycle(.wake); self?.fire(.wake)
            }.store(in: &subscriptions)
        Timer.publish(every: 15, on: .main, in: .common).autoconnect().sink { [weak self] date in
            guard let self else { return }
            let minute = Int(date.timeIntervalSince1970 / 60)
            guard self.handledMinute != minute else { return }
            self.handledMinute = minute
            let time = Calendar.current.dateComponents([.hour, .minute], from: date)
            self.fire(.clock, detail: String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0))
        }.store(in: &subscriptions)
    }

    private func fire(_ trigger: SceneRule.Trigger, detail: String = "") {
        guard
            let rule = preferences.rules?.first(where: {
                $0.enabled && $0.trigger == trigger && ($0.detail.isEmpty || $0.detail == detail)
            }),
            let profile = preferences.profiles.first(where: { $0.id == rule.profile })
        else { return }
        guard !locked, !reacting, Date() >= preventAutomaticUntil else {
            logEvent(
                L10n.text(
                    "Пропуск «\(profile.name)» во время смены режима.",
                    "Skipped “\(profile.name)” while the display mode was changing."))
            return
        }
        reacting = true
        defer { reacting = false }
        if rule.layout {
            let keys = Set(profile.map.map(\.key))
            guard keys == Set(screens.filter(\.inUse).map(\.key)), keys.count == profile.map.count else {
                logEvent(
                    L10n.text(
                        "Профиль «\(profile.name)» требует другой комплект экранов.",
                        "“\(profile.name)” requires a different set of displays."))
                return
            }
        }
        if trigger == .connect || trigger == .disconnect { handledConnection = true }
        logEvent(trigger.title + " → " + profile.name)
        if rule.layout { apply(profile) } else { applyLight(profile) }
    }

    private func offerColor(_ s: Screen) {
        guard let pair = preferences.profilePair?[s.key], pair.enabled else { return }
        let path = s.hdr == 1 ? pair.hdr : pair.sdr
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.locked, !self.stopped, s.isCurrent, !self.light.hasTemporaryProfile(s.id),
                self.screens.first(where: { $0.key == s.key })?.hdr == s.hdr
            else { return }
            guard path.isEmpty || self.profiles.contains(where: { $0.id == path }) else {
                self.logEvent(L10n.text("Профиль ICC недоступен.", "ICC profile unavailable.")); return
            }
            self.logEvent(L10n.text("Смена ICC на экране «\(s.name)»", "Switching the ICC profile on “\(s.name)”"))
            self.changeICC(s, url: path.isEmpty ? nil : URL(fileURLWithPath: path))
        }
    }
    func startFollowing() {
        followingTimer = nil
        followedLevel = nil
        guard preferences.followBuiltIn == true else { return }
        followingTimer = Timer.publish(every: 1.0, tolerance: 0.25, on: .main, in: .common).autoconnect().sink {
            [weak self] _ in
            guard let self, !self.locked, let source = self.available.first(where: { $0.builtin }), source.isCurrent
            else { return }
            guard self.activeGroup(source)?.plan.behavior("Яркость") != .separate else {
                self.followedLevel = nil; return
            }
            let peers = self.targets(source).filter { $0.id != source.id && $0.isCurrent }
            guard !peers.isEmpty else { self.followedLevel = nil; return }
            self.light.refresh()
            guard self.light.hasHardware(source.id) else { return }
            let level = self.light.brightness(source.id), keys = Set(peers.map(\.key))
            guard keys != self.followedKeys || abs(level - (self.followedLevel ?? -1)) > 0.004 else { return }
            let previous = self.followedLevel
            let previousNits = self.followedNits
            let newSet = keys != self.followedKeys
            self.followedLevel = level
            self.followedKeys = keys
            self.followedNits = self.syncByNits(source) ? self.light.nits(source.id) : nil
            if self.activeGroup(source)?.plan.behavior("Яркость") == .delta && (previous == nil || newSet) { return }
            self.shareBrightness(from: source, old: previous ?? level, oldNits: previousNits, with: peers)
        }
    }

    private func processChange() {
        let before = lastEventScreens.filter(\.inUse), after = screens.filter(\.inUse)
        let oldKeys = Set(before.map(\.key)), newKeys = Set(after.map(\.key))
        integrations.changed(before, after)
        lastEventScreens = screens
        for s in after {
            guard !locked else { continue }
            let previous = lastHDR.updateValue(s.hdr, forKey: s.key)
            if let previous, previous >= 0, previous != s.hdr, s.hdr >= 0, Date() >= preventAutomaticUntil {
                offerColor(s)
            }
        }
        guard !locked, !reacting, Date() >= preventAutomaticUntil else { return }
        if oldKeys != newKeys {
            if !newKeys.subtracting(oldKeys).isEmpty {
                fire(.connect)
                if !locked, preferences.autoHideBuiltIn == true,
                    let internalPanel = after.first(where: { $0.builtin && !$0.main }),
                    after.contains(where: {
                        !$0.builtin && $0.main && !studio.virtualDisplayIDs.contains($0.id) && !oldKeys.contains($0.key)
                    })
                {
                    toggleConnection(internalPanel)
                }
            } else {
                if preferences.autoHideBuiltIn == true,
                    !after.contains(where: { !$0.builtin && !studio.virtualDisplayIDs.contains($0.id) }),
                    let panel = screens.first(where: { $0.builtin && !$0.inUse })
                {
                    do { try setConnection(panel, enabled: true, preview: false) } catch {
                        message = error.localizedDescription
                    }
                }
                fire(.disconnect)
            }
        }
        if !locked, !handledConnection, preferences.onConnection == nil || oldKeys == newKeys {
            let plan = observedPeers(before, after)
            if !plan.isEmpty { tryMap(plan, arrange: false) { [weak self] in self?.updateProtections(plan) } }
        }
        queueProtection()
    }

    func applyAdaptive(automatic: Bool) {
        guard !locked, available.count >= 2, let currentMain = available.first(where: \.main),
            Set(available.map(\.key)).count == available.count
        else { return }
        do {
            let frames = Dictionary(uniqueKeysWithValues: available.map { ($0.key, $0.bounds) })
            let main = preferences.primary.flatMap { frames[$0] == nil ? nil : $0 } ?? currentMain.key
            let positions = try AdaptivePlan.positions(frames, rules: preferences.alignment ?? [], primary: main)
            guard positions != frames.mapValues({ Position($0.origin) }) else {
                if !automatic {
                    message = L10n.text(
                        "Экраны уже расположены по этим правилам.", "The displays already match these rules.")
                }
                return
            }
            move(to: positions, main: main)
            automaticAlignment = automatic && pending != nil
        } catch { if automatic { logEvent(error.localizedDescription) } else { message = error.localizedDescription } }
    }

    func queueProtection() {
        protectionTask?.cancel()
        let id = preferences.protection
        guard !stopped,
            id != nil || preferences.adaptive == true
                || preferences.displayOptions?.values.contains(where: { $0.protected }) == true
        else { return }
        protectionTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
            guard let self, !self.stopped, !self.locked, self.preferences.protection == id,
                Date() >= self.preventAutomaticUntil
            else { return }
            guard NSApp.modalWindow == nil else { return }
            if self.enforceSettings() { return }
            guard let id else {
                if self.preferences.adaptive == true { self.applyAdaptive(automatic: true) }
                return
            }
            guard let p = self.preferences.profiles.first(where: { $0.id == id }) else { return }
            let wanted = p.map.sorted { $0.key < $1.key }
            let current = Mapping.snapshot(Screen.all()).sorted { $0.key < $1.key }
            guard !wanted.isEmpty, current.map(\.key) == wanted.map(\.key), !ModeMatching.sameLayout(current, wanted),
                Set(current.map(\.key)).count == current.count
            else { return }
            self.logEvent(L10n.text("Восстановление расстановки «\(p.name)»", "Restoring the “\(p.name)” layout"))
            self.tryMap(wanted)
        }
    }
}

extension Deck {
    /// Confirm only one correction at a time. If the driver oscillates,
    /// disarm that property instead of repeatedly interrupting the user.
    private func enforceSettings() -> Bool {
        let live = Screen.all().filter(\.inUse)
        guard Set(live.map(\.key)).count == live.count else { return false }
        for s in live where s.isCurrent && CGDisplayIsAsleep(s.id) == 0 {
            guard let p = preferences.displayOptions?[s.key], p.protected else { continue }
            func enforce(_ name: String, remove: @escaping (inout ScreenPolicy) -> Void, action: () -> Void) -> Bool {
                let id = s.key + name
                let cancel = { [weak self] in
                    guard let self, var config = self.preferences.displayOptions?[s.key] else { return }
                    remove(&config)
                    self.preferences.displayOptions?[s.key] = config
                    self.logEvent(L10n.text("Защита снята · ", "Protection turned off · ") + s.name + " · " + name)
                }
                if let recent = policyAttempts[id], Date().timeIntervalSince(recent) < 60 { cancel(); return false }
                policyAttempts[id] = Date()
                action()
                if pending != nil {
                    undoPolicy = cancel; logEvent(L10n.text("Проверка · ", "Checking · ") + s.name + " · " + name);
                    return true
                }
                return false
            }
            if preferences.protection == nil, let target = p.mirror {
                let current = live.first(where: { $0.id == s.mirroredBy })?.key ?? ""
                if target != current {
                    let source = live.first { $0.key == target && $0.mirroredBy == 0 && $0.id != s.id }
                    if target.isEmpty || source != nil {
                        return enforce(L10n.text("Видеоповтор", "Mirroring"), remove: { $0.mirror = nil }) {
                            mirror(s, source: source)
                        }
                    }
                }
            }
            guard s.mirroredBy == 0 else { continue }
            if let rotation = p.protectRotation, s.canRotate, s.rotation != rotation {
                return enforce(L10n.text("Поворот", "Rotation"), remove: { $0.protectRotation = nil }) {
                    rotate(s, degrees: rotation)
                }
            }
            if preferences.protection == nil, let current = s.current,
                let chosen = ModeMatching.protectedMode(current, size: p.size, rate: p.rate, choices: s.modes),
                chosen != current
            {
                return enforce(
                    L10n.text("Режим", "Display Mode"),
                    remove: {
                        $0.size = nil; $0.rate = nil
                    }
                ) {
                    tryMap([Mapping(key: s.key, mode: chosen, origin: Position(s.bounds.origin))], arrange: false)
                }
            }
            guard !light.hasTemporaryProfile(s.id) else { continue }
            if let state = p.hdr, s.hdr >= 0, state != s.hdr {
                return enforce("HDR", remove: { $0.hdr = nil }) { changeHDR(s, to: state == 1) }
            }
            if let name = p.preset, s.activePreset != name,
                let index = s.presets.first(where: { $0.value == name })?.key
            {
                return enforce(L10n.text("Пресет", "Preset"), remove: { $0.preset = nil }) {
                    changePreset(s, index: index)
                }
            }
            if let path = p.profile, preferences.profilePair?[s.key]?.enabled != true, path != (s.customICC ?? ""),
                path.isEmpty || profiles.contains(where: { $0.id == path })
            {
                return enforce(L10n.text("Цвет", "Color"), remove: { $0.profile = nil }) {
                    changeICC(s, url: path.isEmpty ? nil : URL(fileURLWithPath: path))
                }
            }
        }
        return false
    }
}

extension Page {
    var title: String {
        guard L10n.isEnglish else { return rawValue }
        switch self {
        case .overview: return "Overview"
        case .modes: return "Resolution"
        case .light: return "Brightness & Color"
        case .monitor: return "Monitor"
        case .layout: return "Arrangement"
        case .studio: return "Studio"
        case .profiles: return "Profiles"
        case .settings: return "Settings"
        case .remote: return "TV Remote"
        case .overrides: return "EDID & Signal"
        case .automation: return "Automation"
        case .sound: return "Audio"
        }
    }
}
