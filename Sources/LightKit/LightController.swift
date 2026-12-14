import LumaLanguage
import AppKit
import Combine
import Metal

extension NSScreen {
    var lightDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func forLight(_ id: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.lightDisplayID == id }
    }
}

@MainActor
private final class ScreenLight {
    let id: CGDirectDisplayID
    private var table: TableSession
    private var shade: EffectPanel?
    var roomDimming = 0.0
    private var marker: HeadroomRequest?
    private(set) var standby = false
    private var warmupFrames = 0
    private var lastGain = 1.0
    private(set) var hasHardware = false
    private(set) var minimum = 0.0
    private(set) var settings = LightSettings()
    private(set) var message: String?

    init(id: CGDirectDisplayID) {
        self.id = id
        table = TableSession(access: .display(id))
        readPanel()
    }

    func readPanel() {
        if let level = PanelBrightness.shared?.brightness(id) {
            hasHardware = true
            if minimum > 0 {
                if settings.brightness <= minimum, abs(level - minimum) <= 0.01 { return }
                if level < minimum {
                    minimum = 0
                    message = L10n.text(
                        "Порог подсветки отключён после внешнего изменения яркости.",
                        "The minimum backlight setting was turned off because brightness changed outside LumaDeck.")
                }
            }
            settings.brightness = level
        } else if hasHardware {
            // A sleeping panel may become temporarily unreadable. A previous hardware
            // level must never accidentally be reinterpreted as software dimming.
            hasHardware = false
            minimum = 0
            settings.brightness = 1
        }
    }

    func syncShade(_ screen: NSScreen) {
        let base =
            hasHardware && minimum > 0
            ? CombinedBrightness(level: settings.brightness, minimum: minimum, extra: settings.dimming).opacity
            : settings.shadeOpacity(hardware: hasHardware)
        let opacity = RoomCurve.combined(base, roomDimming)
        guard opacity > 0 else {
            shade?.removeEffect()
            shade = nil
            return
        }
        let panel = shade ?? EffectPanel(frame: screen.frame)
        shade = panel
        panel.backgroundColor = .black
        panel.alphaValue = opacity
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
        if !panel.isVisible { panel.showEffect() }
    }

    func setMinimum(_ value: Double) {
        guard hasHardware, (0...1).contains(value), value != minimum else { return }
        readPanel()
        guard hasHardware else { return }
        let before = max(settings.brightness, minimum)
        let after = max(0.01, settings.brightness, value)
        if abs(before - after) > 0.0001, PanelBrightness.shared?.set(after, for: id) != true {
            message = L10n.text(
                "Не удалось изменить нижний порог подсветки.", "Couldn’t change the minimum backlight level.")
            return
        }
        message = nil
        minimum = value
    }

    func apply(_ value: LightSettings, on screen: NSScreen, allowBoost: Bool) {
        message = nil
        var next = value.bounded()
        if hasHardware && next.brightness != settings.brightness {
            // Keep a small hardware floor so a preset cannot switch off the only screen.
            next.brightness = max(0.01, next.brightness)
            let target = max(minimum, next.brightness)
            if target != max(minimum, settings.brightness), PanelBrightness.shared?.set(target, for: id) != true {
                next.brightness = settings.brightness
                message = L10n.text(
                    "Не удалось изменить яркость панели. Попробуйте дополнительное затемнение.",
                    "Couldn’t change the display’s brightness. Try increasing Dimming.")
            }
        }
        if next.boost > 1, !allowBoost {
            next.boost = 1
            message = L10n.text(
                "Усиление недоступно для этого экрана или режима.",
                "Brightness boost is unavailable for this display or mode.")
        }
        settings = next
        syncShade(screen)
        if settings.boost > 1 {
            updateBoost(on: screen, force: true)
        } else {
            stopMarker()
            updateCurve(gain: 1)
        }
    }

    func updateBoost(on screen: NSScreen, force: Bool = false) {
        guard settings.boost > 1 else { return }
        guard ![.serious, .critical].contains(ProcessInfo.processInfo.thermalState) else {
            disableBoost(
                L10n.text(
                    "Усиление приостановлено из-за нагрева Mac.",
                    "Brightness boost paused because your Mac is too warm."))
            return
        }
        if marker == nil { marker = HeadroomRequest(screen: screen) }
        if ScreenshotPause.shared.paused { return }
        guard marker?.present(on: screen) == true else {
            disableBoost(L10n.text("Metal не смог запустить усиление.", "Metal couldn’t start brightness boost."))
            return
        }
        let gain = min(settings.boost, max(1, Double(screen.maximumExtendedDynamicRangeColorComponentValue)))
        warmupFrames = gain <= 1.001 ? warmupFrames + 1 : 0
        if warmupFrames > 25 {
            disableBoost(
                L10n.text("Сейчас у дисплея нет запаса яркости EDR.", "This display has no EDR headroom right now."))
            return
        }
        // Avoid rewriting the table on every frame or for tiny headroom fluctuations.
        if force || abs(gain - lastGain) >= 0.01 || (gain == 1 && lastGain != 1) {
            updateCurve(gain: gain)
        }
    }

    func prepare(_ enabled: Bool) {
        standby = enabled
        if !enabled && settings.boost == 1 { stopMarker() }
    }

    func maintain(on screen: NSScreen) {
        guard standby, settings.boost == 1, !ScreenshotPause.shared.paused else { return }
        guard ![.serious, .critical].contains(ProcessInfo.processInfo.thermalState) else {
            prepare(false)
            message = L10n.text(
                "Готовность EDR отключена из-за нагрева.",
                "Keep EDR Ready was turned off because your Mac is too warm.")
            return
        }
        if marker == nil { marker = HeadroomRequest(screen: screen) }
        if marker?.present(on: screen) != true {
            prepare(false)
            message = L10n.text("Metal не подтвердил готовность EDR.", "Metal couldn’t confirm that EDR is ready.")
        }
    }

    private func disableBoost(_ reason: String) {
        standby = false
        stopMarker()
        message = reason
        updateCurve(gain: 1)
    }

    private func stopMarker() {
        if !standby { marker?.stop(); marker = nil }
        warmupFrames = 0
        settings.boost = 1
    }

    private func updateCurve(gain: Double) {
        do {
            try table.update(settings, headroom: gain)
            lastGain = gain
        } catch {
            stopMarker()
            settings = settings.clearingColor()
            lastGain = 1
            if (error as? TableSession.Failure) == .replaced {
                message = L10n.text(
                    "Другая программа или macOS изменила цвет. Коррекция LumaDeck отключена.",
                    "macOS or another app changed the colors. LumaDeck turned off color adjustments.")
                return
            }
            do {
                try table.restore()
                message = L10n.text(
                    "Дисплей не принял коррекцию цвета или усиление. Проверьте профиль и режим HDR.",
                    "The display rejected color adjustments or brightness boost. Check the color profile and HDR settings."
                )
            } catch {
                message = L10n.text(
                    "Не удалось восстановить цвета. Снова выберите профиль экрана в настройках macOS.",
                    "Couldn’t restore the colors. Select the display’s color profile again in System Settings.")
            }
        }
    }

    func reset() {
        standby = false
        setMinimum(0)
        stopMarker()
        shade?.removeEffect()
        shade = nil
        let brightness = settings.brightness
        settings = LightSettings()
        if hasHardware { settings.brightness = brightness }
        message = nil
        updateCurve(gain: 1)
    }
}

/// All display writes are explicit user changes, maintenance of a requested EDR
/// session, or restoration of a table previously applied by this instance.
@MainActor
public final class LightController: ObservableObject {
    @Published private var lights: [CGDirectDisplayID: ScreenLight] = [:]
    let desktopProfiles = DesktopProfiles()
    let live = LiveDesktop()
    let environment = LightingEnvironment()
    let reference = WhiteReference()
    let panelControls = PanelControls()
    @Published private var calibration: [CGDirectDisplayID: Double] = [:]
    private var timer: AnyCancellable?
    private var observers: Set<AnyCancellable> = []
    private lazy var metalAvailable = MTLCreateSystemDefaultDevice() != nil

    public init() {
        environment.applyDimming = { [weak self] id, level in
            guard let light = self?.lights[id], let screen = NSScreen.forLight(id), light.roomDimming != level else {
                return
            }
            light.roomDimming = level
            light.syncShade(screen)
        }
        environment.controlsChanged = { [weak self] in self?.objectWillChange.send() }
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for event in [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            center.publisher(for: event)
                .sink { [weak self] _ in self?.suspendEffects() }
                .store(in: &observers)
        }
    }

    /// Reconcile devices and read existing brightness. Does not write any panel level.
    public func refresh() {
        let screens = NSScreen.screens
        let current = Set(screens.compactMap(\.lightDisplayID))
        var changed = false
        for id in Set(lights.keys).subtracting(current) {
            live.stop(id, clear: true)
            panelControls.restore(id)
            if reference.id == id { reference.stop() }
            environment.clear(id)
            calibration[id] = nil
            desktopProfiles.restore(id)
            lights.removeValue(forKey: id)?.reset()
            changed = true
        }
        for screen in screens {
            guard let id = screen.lightDisplayID else { continue }
            if let light = lights[id] {
                let previous = light.settings
                let hardware = light.hasHardware
                light.readPanel()
                light.syncShade(screen)
                if previous != light.settings || hardware != light.hasHardware { changed = true }
            } else {
                lights[id] = ScreenLight(id: id)
                changed = true
            }
        }
        updateTimer()
        if changed { objectWillChange.send() }
    }

    public func hasTemporaryProfile(_ id: CGDirectDisplayID) -> Bool { desktopProfiles.sessions[id] != nil }
    public func hasHardware(_ id: CGDirectDisplayID) -> Bool { lights[id]?.hasHardware ?? false }
    public func brightness(_ id: CGDirectDisplayID) -> Double { settings(id).brightness }
    public func settings(_ id: CGDirectDisplayID) -> LightSettings { lights[id]?.settings ?? LightSettings() }
    public func notice(_ id: CGDirectDisplayID) -> String? { lights[id]?.message }

    public func supportsBoost(_ id: CGDirectDisplayID) -> Bool {
        guard let screen = NSScreen.forLight(id), screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1,
            CGDisplayIsInMirrorSet(id) == 0, CGDisplayGammaTableCapacity(id) >= 256
        else { return false }
        return metalAvailable
    }

    public func availableHeadroom(_ id: CGDirectDisplayID) -> Double {
        Double(NSScreen.forLight(id)?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
    }

    public func potentialHeadroom(_ id: CGDirectDisplayID) -> Double {
        Double(NSScreen.forLight(id)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
    }

    public func gainLimit(_ id: CGDirectDisplayID) -> Double { calibration[id] ?? 2 }
    func standby(_ id: CGDirectDisplayID) -> Bool { lights[id]?.standby == true }
    func prepareEDR(_ on: Bool, for id: CGDirectDisplayID) {
        guard !on || supportsBoost(id) else { return }
        objectWillChange.send()
        lights[id]?.prepare(on)
        updateTimer()
    }
    public func minimumBrightness(_ id: CGDirectDisplayID) -> Double { lights[id]?.minimum ?? 0 }

    public func setMinimumBrightness(_ level: Double, for id: CGDirectDisplayID) {
        guard let screen = NSScreen.forLight(id), let light = lights[id], light.hasHardware,
            level == 0 || (0.05...1).contains(level)
        else { return }
        objectWillChange.send()
        panelControls.restoreLevel(id)
        light.setMinimum(level)
        light.syncShade(screen)
    }

    func setGainLimit(_ gain: Double, for id: CGDirectDisplayID) {
        guard (1.01...2).contains(gain) else { return }
        calibration[id] = gain
    }

    public func setBrightness(_ value: Double, for id: CGDirectDisplayID) {
        guard value.isFinite else { return }
        var state = settings(id)
        state.brightness = value
        apply(state, for: id)
    }

    public func apply(_ value: LightSettings, for id: CGDirectDisplayID) {
        guard let screen = NSScreen.forLight(id) else { return }
        if lights[id] == nil { refresh() }
        if value.hasColor || value.boost > 1 {
            guard desktopProfiles.restore(id) else { return }
        }
        objectWillChange.send()
        var next = value
        if next.brightness != settings(id).brightness || next.boost > 1 {
            panelControls.restoreLevel(id)
        }
        if next.boost > 1 {
            if reference.id == id { reference.stop() }
            next.boost = min(next.boost, gainLimit(id))
            live.stop(id)
        }
        lights[id]?.apply(next, on: screen, allowBoost: next.boost <= 1 || supportsBoost(id))
        updateTimer()
    }

    /// Clear the overlay, boost and color changes. Leave explicit panel settings alone.
    public func reset(_ id: CGDirectDisplayID) {
        objectWillChange.send()
        if reference.id == id { reference.stop() }
        live.cancelStart()
        live.stop(id, clear: true)
        panelControls.restore(id)
        desktopProfiles.restore(id)
        environment.clear(id)
        lights[id]?.reset()
        updateTimer()
    }

    public func restoreAll() {
        timer = nil
        live.stopAll(clear: true)
        reference.stop()
        environment.reset()
        panelControls.restoreAll()
        objectWillChange.send()
        desktopProfiles.restoreAll()
        for light in lights.values { light.reset() }
    }

    private func suspendEffects() {
        live.stopAll()
        reference.stop()
        environment.reset()
        panelControls.restoreAll()
        desktopProfiles.restoreAll()
        for light in lights.values { light.prepare(false) }
        for (id, light) in lights where light.settings.boost > 1 || light.settings.hasColor {
            reset(id)
        }
    }

    private func updateTimer() {
        guard lights.values.contains(where: { $0.settings.boost > 1 || $0.standby }) else {
            timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Timer.publish(every: 0.2, tolerance: 0.025, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.tick() }
    }

    private func tick() {
        for (id, light) in lights where light.settings.boost > 1 || light.standby {
            if light.settings.boost == 1 {
                guard let screen = NSScreen.forLight(id), supportsBoost(id), CGDisplayIsAsleep(id) == 0 else {
                    prepareEDR(false, for: id)
                    continue
                }
                light.maintain(on: screen)
                if !light.standby { objectWillChange.send() }
                continue
            }
            guard let screen = NSScreen.forLight(id), supportsBoost(id), CGDisplayIsAsleep(id) == 0 else {
                reset(id)
                continue
            }
            light.updateBoost(on: screen)
            if light.settings.boost == 1 { objectWillChange.send() }
        }
        updateTimer()
    }
}
