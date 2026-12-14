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
            throw DisplayError("Набор дисплеев изменился. Применение профиля остановлено.")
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
                    throw DisplayError("Экран профиля больше не подключён.")
                }
                return screen
            }
            while let next = session.steps.first {
                session.steps.removeFirst()
                switch next {
                case .layout:
                    if ModeMatching.sameLayout(profile.map, Mapping.snapshot(screens)) { continue }
                    sceneLabel = "Расположение и режимы экранов"
                    tryMap(profile.map)
                case .rotate(let key, let angle):
                    let s = try display(key)
                    if s.rotation == angle { continue }
                    sceneLabel = "\(s.name) · поворот на \(angle)°"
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
                        throw DisplayError("Пресет Apple «\(name)» недоступен.")
                    }
                    sceneLabel = "\(s.name) · \(name)"
                    changePreset(s, index: choice)
                case .color(let key, let path):
                    let s = try display(key)
                    if (s.customICC ?? "") == path { continue }
                    let file = profiles.first(where: { $0.id == path })
                    guard path.isEmpty || file != nil else {
                        throw DisplayError("Файл ICC для «\(s.name)» отсутствует среди установленных профилей.")
                    }
                    sceneLabel = "\(s.name) · \(file?.title ?? "Заводской профиль")"
                    changeICC(s, url: file?.url)
                }
                guard remaining > 0 else { throw DisplayError(message ?? "Не удалось изменить настройку дисплея.") }
                return
            }
            guard ModeMatching.sameLayout(profile.map, Mapping.snapshot(screens)) else {
                throw DisplayError("Система изменила один из режимов при восстановлении профиля.")
            }
            for (key, wanted) in profile.appearance ?? [:] {
                let s = try display(key)
                guard wanted.matches(.init(screen: s, color: true, rotation: true)) else {
                    throw DisplayError("Экран «\(s.name)» не подтвердил все настройки профиля.")
                }
            }
            playback = nil
            applyLight(profile)
        } catch {
            playback = nil
            sceneLabel = nil
            message = error.localizedDescription
            logEvent("Профиль «\(profile.name)» остановлен. " + error.localizedDescription)
        }
    }
}
