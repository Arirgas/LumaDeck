import AppKit
import Combine
import DeckCore
import LightKit
import StudioKit
import ServiceManagement

enum Page: String, CaseIterable, Identifiable {
    case overview = "Обзор", modes = "Разрешение", light = "Свет и цвет"
    case monitor = "Монитор", layout = "Расстановка", studio = "Студия"
    case profiles = "Профили", settings = "Настройки"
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
        }
    }
}

struct SceneProfile: Identifiable, Codable {
    var id = UUID()
    let name: String
    let map: [Mapping]
    let light: [String: LightSettings]
    var date = Date()
}

struct Preferences: Codable {
    var profiles: [SceneProfile] = []
    var favorites: [String: [PixelSize]] = [:]
    var group: Set<String> = []
    var shortcuts = false
    var sync = false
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
    @Published var remaining = 0
    @Published var busy = false
    @Published var loginStatus: SMAppService.Status = .notRegistered
    @Published var profiles: [ICCFile] = []
    var open: (Page) -> Void = { _ in }
    var quit: () -> Void = {}
    var registerKeys: () -> Void = {}
    var showPrompt: (Bool) -> Void = { _ in }
    var hud: (String, String, Double?) -> Void = { _, _, _ in }
    let light = LightController()
    let studio = StudioController()
    var current: Screen? { screens.first { $0.id == selected } ?? screens.first }
    var available: [Screen] { screens.filter { $0.active && $0.mirroredBy == 0 } }
    var locked: Bool { remaining > 0 || busy }
    private static let prefsKey = "LumaDeck.Preferences.v1"
    private var subscriptions = Set<AnyCancellable>()
    private var pending: (commit: () throws -> Void, undo: () throws -> Void)?
    private var countdown: Timer?
    private var lastAutoTemp: Double?
    private var lastSet = Set<String>()

    init() {
        let data = UserDefaults.standard.data(forKey: Self.prefsKey) ?? Data()
        preferences = (try? JSONDecoder().decode(Preferences.self, from: data)) ?? Preferences()
        light.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        studio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        refresh()
    }

    func start() {
        loginStatus = SMAppService.mainApp.status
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
        }
    }

    func refresh(connectionEvent: Bool = false) {
        let next = Screen.all()
        screens = next
        if !next.contains(where: { $0.id == selected }) { selected = next.first?.id ?? 0 }
        light.refresh()
        let connected = Set(available.map(\.key))
        defer { lastSet = connected }
        guard connected != lastSet, connectionEvent, !locked else { return }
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

    private func targets(_ screen: Screen) -> [Screen] {
        let group = preferences.group
        if preferences.sync && group.contains(screen.key) {
            let members = available.filter { group.contains($0.key) }
            guard Set(members.map(\.key)).count == members.count else {
                message = "Не удалось синхронизировать экраны с одинаковыми идентификаторами."
                return []
            }
            return members
        }
        return [screen]
    }

    func adjust(_ value: Double, _ path: WritableKeyPath<LightSettings, Double>, _ screen: Screen) {
        for target in targets(screen) where target.isCurrent {
            if path == \.brightness {
                light.setBrightness(min(1, max(0, value)), for: target.id)
            } else {
                if path == \.boost && !light.supportsBoost(target.id) { continue }
                var settings = light.settings(target.id)
                settings[keyPath: path] = value
                light.apply(settings, for: target.id)
            }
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

    func save(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !locked else { return }
        let map = Mapping.snapshot(screens)
        guard Set(map.map(\.key)).count == map.count else {
            message = "У двух экранов совпадают идентификаторы. Не удалось сохранить профиль."
            return
        }
        var state: [String: LightSettings] = [:]
        for screen in available { state[screen.key] = light.settings(screen.id) }
        preferences.profiles.insert(.init(name: name, map: map, light: state), at: 0)
    }

    func applyLight(_ profile: SceneProfile) {
        guard !locked else { return }
        guard Set(available.map(\.key)).count == available.count else {
            message = "Профиль не применён. У нескольких дисплеев совпадают идентификаторы."
            return
        }
        var count = 0
        for screen in available where screen.isCurrent {
            if let settings = profile.light[screen.key] { light.apply(settings, for: screen.id); count += 1 }
        }
        if count == 0 {
            message = "Дисплеи из профиля не подключены."
        } else {
            hud("square.stack.3d.up", profile.name, nil)
        }
    }

    func useMode(_ mode: Mode, screen: Screen) {
        guard !locked, mode != screen.current else { return }
        let item = Mapping(key: screen.key, mode: mode, origin: Position(screen.bounds.origin))
        tryMap([item], arrange: false)
    }

    func apply(_ profile: SceneProfile) {
        guard !locked else { return }
        if profile.map.sorted(by: { $0.key < $1.key }) == Mapping.snapshot(screens).sorted(by: { $0.key < $1.key }) {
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

    private func tryMap(_ map: [Mapping], arrange: Bool = true, onKeep: @escaping () -> Void = {}) {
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
    func addVirtual(width: Int, height: Int, hz: Double, retina: Bool, mirror: Screen? = nil) {
        guard !locked else { return }
        message = nil
        busy = true
        let previousSelection = selected
        Task {
            defer { busy = false }
            var created: UInt32?
            do {
                let live = Screen.all()
                if let mirror { _ = try DisplaySafety.checked(mirror, in: live) }
                let virtual = try studio.createVirtualDisplay(width: width, height: height, refresh: hz, retina: retina)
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
                    throw DisplayError("macOS не зарегистрировала новый экран. Попробуйте меньший размер или частоту.")
                }
                if let mirror {
                    let target = try DisplaySafety.checked(mirror, in: screens)
                    guard mode.size.isHiDPI else { throw DisplayError("macOS не предоставила режим HiDPI.") }
                    if target.mirroredBy != virtual {
                        let map = [
                            Mapping(key: source.key, mode: mode, origin: Position(mirror.bounds.origin)),
                            Mapping(
                                key: target.key, mode: nil, origin: Position(mirror.bounds.origin), mirror: source.key),
                        ]
                        try Changes.apply(map, screens: screens, preview: true)
                    }
                    selected = virtual
                }
                confirm {
                    guard source.isCurrent else { throw DisplayError("Виртуальный экран отключён.") }
                    if let mirror, !mirror.isCurrent || CGDisplayMirrorsDisplay(mirror.id) != virtual {
                        throw DisplayError("Система не подтвердила видеоповтор.")
                    }
                } undo: {
                    // Releasing the virtual display tears down its mirror set.
                    // Do not write a physical layout while the set is disappearing.
                    self.studio.removeVirtualDisplay(virtual)
                    self.selected = previousSelection
                }
            } catch {
                if let created { studio.removeVirtualDisplay(created) }
                refresh()
                message = error.localizedDescription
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
            throw DisplayError("macOS не подтвердила состояние подключения дисплея.")
        }
        if !confirming && current.inUse == enabled {
            if preview { throw DisplayError("Состояние дисплея уже изменилось. Обновите список.") }
            return
        }
        if !enabled {
            let active = live.filter { $0.active && $0.mirroredBy == 0 }.map(\.id)
            guard DisplaySafety.canDisconnect(current.id, active: active, virtual: studio.virtualDisplayIDs) else {
                throw DisplayError("Перед отключением подключите ещё один физический дисплей.")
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
                if latest.rotation != degrees { throw DisplayError("Поворот не подтверждён системой.") }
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
            guard verify(latest) else { throw DisplayError("macOS не подтвердила изменение настроек цвета.") }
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
                throw DisplayError("Не удалось однозначно определить пресет дисплея.")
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
            try Changes.hdr(screen.id, enabled: enabled)
            confirm {
                let latest = try DisplaySafety.checked(screen, in: Screen.all())
                guard latest.hdr == (enabled ? 1 : 0) else {
                    throw DisplayError("macOS не подтвердила изменение HDR.")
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

    func finish(_ keep: Bool) {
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
                do { try change.undo() } catch {
                    message = "Ошибка при возврате настроек. " + error.localizedDescription
                }
            }
        }
        refresh()
    }

    func stop() {
        finish(false)
        light.restoreAll()
        studio.stopAll()
    }
}
