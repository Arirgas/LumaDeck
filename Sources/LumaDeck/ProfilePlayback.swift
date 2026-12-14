import LumaLanguage
import AppKit
import DeckCore

@MainActor final class ProfilePlayback {
    let profile: SceneProfile
    var steps: [ProfileStep]
    let devices: [String: UInt32]
    init(_ profile: SceneProfile, live: [Screen]) throws {
        self.profile = profile
        let online = live.filter(\.inUse)
        steps = try ProfileStep.steps(
            for: profile.appearance ?? [:], keys: profile.map.map(\.key), online: online.map(\.key))
        devices = Dictionary(uniqueKeysWithValues: online.map { ($0.key, $0.id) })
    }
    func check(_ live: [Screen]) throws {
        let online = live.filter(\.inUse)
        guard devices.count == online.count, Set(online.map(\.key)).count == online.count,
            online.allSatisfy({ devices[$0.key] == $0.id && $0.isCurrent })
        else {
            throw DisplayError(
                L10n.text(
                    "Набор дисплеев изменился. Применение профиля остановлено.",
                    "The connected displays changed. LumaDeck stopped applying this profile."))
        }
    }
}

extension PanelAppearance {
    @MainActor init(screen: Screen, color: Bool, rotation: Bool) {
        self.init(
            rotation: rotation ? screen.rotation : nil,
            preset: color && screen.presets.values.contains(where: { $0 == screen.activePreset })
                ? screen.activePreset : nil,
            hdr: color && screen.hdr >= 0 ? screen.hdr == 1 : nil,
            icc: color ? (screen.customICC ?? "") : nil)
    }
}

extension Deck {
    func advanceScene(_ allow: Bool) {
        guard let session = playback else { return }
        sceneLabel = nil
        guard allow, !stopped, !locked else { playback = nil; return }
        let profile = session.profile
        do {
            refresh()
            try session.check(screens)
            func display(_ key: String) throws -> Screen {
                guard let screen = screens.first(where: { $0.key == key && $0.inUse && $0.isCurrent }) else {
                    throw DisplayError(
                        L10n.text(
                            "Экран профиля больше не подключён.", "A display in this profile is no longer connected."))
                }
                return screen
            }
            while let next = session.steps.first {
                session.steps.removeFirst()
                switch next {
                case .layout:
                    if ModeMatching.sameLayout(profile.map, Mapping.snapshot(screens)) { continue }
                    sceneLabel = L10n.text("Расположение и режимы экранов", "Layout and Display Modes")
                    tryMap(profile.map)
                case .rotate(let key, let angle):
                    let s = try display(key)
                    if s.rotation == angle { continue }
                    sceneLabel = L10n.text("\(s.name) · поворот на \(angle)°", "\(s.name) · Rotate to \(angle)°")
                    rotate(s, degrees: angle)
                case .hdr(let key, let enabled):
                    let s = try display(key)
                    if s.hdr == (enabled ? 1 : 0) { continue }
                    sceneLabel = "\(s.name) · \(enabled ? "HDR":"SDR")"
                    changeHDR(s, to: enabled)
                case .preset(let key, let name):
                    let s = try display(key)
                    if s.activePreset == name { continue }
                    let options = s.presets.filter { $0.value == name }
                    guard options.count == 1, let choice = options.first?.key else {
                        throw DisplayError(
                            L10n.text("Пресет Apple «\(name)» недоступен.", "Apple preset “\(name)” is unavailable."))
                    }
                    sceneLabel = "\(s.name) · \(name)"
                    changePreset(s, index: choice)
                case .color(let key, let path):
                    let s = try display(key)
                    if (s.customICC ?? "") == path { continue }
                    let file = profiles.first(where: { $0.id == path })
                    guard path.isEmpty || file != nil else {
                        throw DisplayError(
                            L10n.text(
                                "Файл ICC для «\(s.name)» отсутствует среди установленных профилей.",
                                "The ICC profile for “\(s.name)” isn’t installed."))
                    }
                    sceneLabel = L10n.text(
                        "\(s.name) · \(file?.title ?? "Заводской профиль")",
                        "\(s.name) · \(file?.title ?? "Factory Default")")
                    changeICC(s, url: file?.url)
                }
                guard remaining > 0 else {
                    throw DisplayError(
                        message
                            ?? L10n.text(
                                "Не удалось изменить настройку дисплея.", "Couldn’t change the display setting."))
                }
                return
            }
            guard ModeMatching.sameLayout(profile.map, Mapping.snapshot(screens)) else {
                throw DisplayError(
                    L10n.text(
                        "Система изменила один из режимов при восстановлении профиля.",
                        "macOS changed a display mode while restoring the profile."))
            }
            for (key, wanted) in profile.appearance ?? [:] {
                let s = try display(key)
                guard wanted.matches(.init(screen: s, color: true, rotation: true)) else {
                    throw DisplayError(
                        L10n.text(
                            "Экран «\(s.name)» не подтвердил все настройки профиля.",
                            "“\(s.name)” didn’t confirm all the settings in this profile."))
                }
            }
            playback = nil
            applyLight(profile)
        } catch {
            playback = nil
            sceneLabel = nil
            message = error.localizedDescription
            logEvent(
                L10n.text("Профиль «\(profile.name)» остановлен. ", "Stopped applying “\(profile.name)”. ")
                    + error.localizedDescription)
        }
    }
}
