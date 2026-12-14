import AppKit
import SwiftUI
import DeckCore
import LightKit
import MonitorKit

struct CustomAction: Codable, Identifiable {
    enum Verb: String, CaseIterable, Codable {
        case brighter = "Ярче", darker = "Темнее", contrastUp = "Больше контраста", contrastDown = "Меньше контраста"
        case gammaUp = "Повысить гамму", gammaDown = "Снизить гамму", warmer = "Теплее", cooler = "Холоднее"
        case dim = "Усилить затемнение", clear = "Уменьшить затемнение", suspend =
            "Приостановить или вернуть коррекцию", boost = "Переключить усиление HDR", tone = "Переключить True Tone",
            ambient = "Автояркость"
        case louder = "Микшер · увеличить громкость", quieter = "Микшер · уменьшить громкость", mute =
            "Микшер · выключить звук", unmute = "Микшер · включить звук"
        case larger = "Увеличить интерфейс", smaller = "Уменьшить интерфейс", mode = "Конкретный режим", scale =
            "Сменить HiDPI и 1×", refresh = "Следующая частота", icc = "Избранный ICC", hdr = "Переключить HDR"
        case rotate = "Поворот по часовой стрелке", left = "Поворот против часовой стрелки", upright = "Повернуть в 0°",
            primary = "Сделать главным", connect = "Подключить или отключить", identify = "Опознать дисплеи", virtual =
            "Создать виртуальный экран", input = "Переключить видеовход DDC", power = "Питание DDC", group =
            "Переключить группу", match = "Сопоставить масштаб группы"
        case pause = "Показ · пауза", flipX = "Показ · телесуфлёр", flipY = "Показ · отразить по вертикали", turn =
            "Показ · повернуть", cropLeft = "Показ · обрезать слева", cropRight = "Показ · обрезать справа", cropTop =
            "Показ · обрезать сверху", cropBottom = "Показ · обрезать снизу", resetCrop = "Показ · сбросить обрезку",
            fullScreen = "Показ · полный экран"
        var step: Bool {
            [
                Self.brighter, .darker, .contrastUp, .contrastDown, .gammaUp, .gammaDown, .warmer, .cooler, .dim,
                .clear, .louder, .quieter,
            ].contains(self)
        }
        var stream: Bool {
            [Self.pause, .flipX, .flipY, .turn, .cropLeft, .cropRight, .cropTop, .cropBottom, .resetCrop, .fullScreen]
                .contains(self)
        }
        var needsDisplay: Bool {
            !stream && ![Self.tone, .louder, .quieter, .mute, .unmute, .identify, .virtual, .group].contains(self)
        }
    }
    var id = UUID()
    var verb = Verb.brighter
    var target = "pointer"
    var number = 1
    var selection = ""
    var fixed: Mode?
    var label: String {
        verb.rawValue + (verb.step ? " · \(number)" + ([Verb.cooler, .warmer].contains(verb) ? " К" : " %") : "")
    }
}
@MainActor final class ActionContext {
    var paused = [String: LightSettings]()
    var preview: (key: String, original: Mode, next: Mode)?
    private var commit: Task<Void, Never>?
    func cancel() { commit?.cancel(); commit = nil; preview = nil }
    func request(_ s: Screen, larger: Bool, deck: Deck) {
        guard let current = s.current else { return }
        let pending = preview
        cancel()
        let options = s.sizes.filter {
            $0.isHiDPI == current.size.isHiDPI
                && abs(Double($0.width) / Double($0.height) - Double(current.size.width) / Double(current.size.height))
                    < 0.02
        }
        let start = pending.flatMap { $0.key == s.key && $0.original == current ? $0.next : nil } ?? current
        guard options.count > 1, let index = options.firstIndex(of: start.size),
            let mode = s.mode(for: options[max(0, min(options.count - 1, index + (larger ? -1 : 1)))])
        else { return }
        guard mode != current else { deck.hud("display", current.size.detail, nil); return }
        preview = (s.key, current, mode)
        deck.hud("display", mode.size.detail, nil)
        commit = Task { [weak self, weak deck] in
            do { try await Task.sleep(nanoseconds: 950_000_000) } catch { return }
            guard let self, let deck, !Task.isCancelled else { return }
            self.preview = nil
            guard !deck.locked, NSApp.modalWindow == nil, s.isCurrent,
                let latest = Screen.all().first(where: { $0.key == s.key && $0.id == s.id }), latest.current == current,
                latest.active, latest.mirroredBy == 0, latest.modes.contains(mode)
            else { return }
            deck.useMode(mode, screen: latest)
        }
    }
}

extension Deck {
    func chooseScreen(_ key: String) -> Screen? {
        switch key {
        case "pointer":
            let point = NSEvent.mouseLocation
            guard let display = NSScreen.screens.first(where: { $0.frame.contains(point) }),
                let id = display.deviceDescription[.init("NSScreenNumber")] as? UInt32
            else { return nil }
            return available.first { $0.id == id }
        case "main": return available.first(where: \.main)
        case "selected": return current
        case "built": return screens.first(where: \.builtin)
        default:
            let found = screens.filter { $0.key == key }
            return found.count == 1 ? found.first : nil
        }
    }
    func performShortcut(_ action: CustomAction) {
        guard !locked, NSApp.modalWindow == nil else { return }
        let type = action.verb
        func absent() { hud("exclamationmark.triangle", "Действие недоступно", nil) }
        if type.stream {
            if !studio.streamAction(String(describing: type)) { absent() }
            return
        }
        let step = Double(action.number) / 100
        switch type {
        case .group:
            guard let index = preferences.extraGroups?.firstIndex(where: { $0.id.uuidString == action.selection })
            else { absent(); return }
            preferences.extraGroups?[index].enabled.toggle()
            if let group = preferences.extraGroups?[index] {
                hud("rectangle.3.group", group.name + (group.enabled ? " · вкл." : " · выкл."), nil)
            }
            return
        case .virtual:
            guard let choice = studio.savedDisplays.first(where: { $0.id.uuidString == action.selection }) else {
                absent(); return
            }
            create(choice); return
        case .identify: curtains.identify(available); return
        case .tone:
            if let value = light.trueTone(), light.setTrueTone(!value) {
                hud("sun.max", value ? "True Tone выкл." : "True Tone вкл.", nil)
            } else {
                absent()
            }
            return
        case .louder, .quieter, .mute, .unmute:
            guard mixer.isActive else { open(.sound); return }
            if type == .mute || type == .unmute {
                mixer.isMuted = type == .mute
            } else {
                mixer.volume += type == .louder ? step : -step
            }
            let value = mixer.isMuted ? 0 : mixer.volume
            hud("speaker.wave.2", "Громкость \(Int((100*value).rounded())) %", value)
            return
        default: break
        }
        guard let s = chooseScreen(action.target), s.isCurrent else { absent(); return }
        if type == .connect {
            guard !s.main, Changes.canEnable, s.mirroredBy == 0, !studio.virtualDisplayIDs.contains(s.id) else {
                absent(); return
            }
            toggleConnection(s); return
        }
        guard s.active, s.mirroredBy == 0, let mode = s.current else { absent(); return }
        func change(_ path: WritableKeyPath<LightSettings, Double>, _ delta: Double) {
            let bounds = limits(path, s)
            let v = min(bounds.upperBound, max(bounds.lowerBound, light.settings(s.id)[keyPath: path] + delta))
            adjust(v, path, s)
            let title = path == \.temperature ? "\(Int(v)) К" : "\(linkName(path)) · \(Int((v*100).rounded())) %"
            hud(
                "slider.horizontal.3", title,
                (v - bounds.lowerBound) / max(0.001, bounds.upperBound - bounds.lowerBound))
        }
        switch type {
        case .brighter, .darker: light.refresh(); change(\.brightness, type == .brighter ? step : -step)
        case .contrastUp, .contrastDown: change(\.contrast, type == .contrastUp ? step : -step)
        case .gammaUp, .gammaDown: change(\.gamma, type == .gammaUp ? step : -step)
        case .warmer, .cooler: change(\.temperature, Double(action.number) * (type == .warmer ? -1 : 1))
        case .dim, .clear: change(\.dimming, type == .dim ? step : -step)
        case .boost:
            guard light.supportsBoost(s.id) else { absent(); return }
            adjust(light.settings(s.id).boost > 1 ? 1 : light.gainLimit(s.id), \.boost, s)
        case .suspend:
            let level = light.brightness(s.id)
            if var held = actions.paused.removeValue(forKey: s.key) {
                held.brightness = level; light.apply(held, for: s.id)
            } else {
                actions.paused[s.key] = light.settings(s.id); var neutral = LightSettings(); neutral.brightness = level;
                light.apply(neutral, for: s.id)
            }
            hud("sun.haze", actions.paused[s.key] == nil ? "Коррекция включена" : "Коррекция на паузе", nil)
        case .ambient:
            guard let old = light.autoBrightness(s.id), light.setAutoBrightness(!old, for: s.id) else {
                absent(); return
            }
        case .hdr: if s.hdr >= 0 { changeHDR(s, to: s.hdr == 0) } else { absent() }
        case .larger, .smaller: actions.request(s, larger: type == .larger, deck: self)
        case .mode:
            guard let saved = action.fixed, let actual = s.resolving(saved) else { absent(); return }
            useMode(actual, screen: s)
        case .scale:
            guard
                let size = s.sizes.first(where: {
                    $0.width == mode.size.width && $0.height == mode.size.height && $0.isHiDPI != mode.size.isHiDPI
                }), let choice = s.mode(for: size)
            else { absent(); return }
            useMode(choice, screen: s)
        case .refresh:
            let rates = s.variants(mode.size)
            guard rates.count > 1, let index = rates.firstIndex(of: mode) else { absent(); return }
            useMode(rates[(index + 1) % rates.count], screen: s)
        case .icc:
            let stars = preferences.displayOptions?[s.key]?.favoriteICC ?? []
            guard action.number > 0, stars.indices.contains(action.number - 1),
                let file = profiles.first(where: { $0.id == stars[action.number - 1] })
            else { absent(); return }
            changeICC(s, url: file.url)
        case .rotate, .left, .upright:
            guard s.canRotate else { absent(); return }
            rotate(s, degrees: type == .upright ? 0 : (s.rotation + (type == .left ? 270 : 90)) % 360)
        case .primary:
            guard !s.main, Set(available.map(\.key)).count == available.count else { return }
            move(
                to: Dictionary(uniqueKeysWithValues: available.map { ($0.key, Position($0.bounds.origin)) }),
                main: s.key)
        case .match: useMode(mode, screen: s, forceScale: true)
        case .input, .power:
            guard !s.builtin, !studio.virtualDisplayIDs.contains(s.id), let raw = UInt16(exactly: action.number) else {
                absent(); return
            }
            let alert = NSAlert()
            alert.messageText = "\(type.rawValue) · \(s.name) · \(raw)"
            alert.informativeText = "Изображение может пропасть. Для возврата может потребоваться физический пульт."
            alert.addButton(withTitle: "Отменить"); alert.addButton(withTitle: "Отправить")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn, s.isCurrent, !locked else { return }
            Task {
                do {
                    _ = try await MonitorControl.setVCP(type == .input ? "input" : "power", value: raw, for: s.id);
                    hud("display", "Команда отправлена", nil)
                } catch { message = error.localizedDescription }
            }
        default: break
        }
    }
}
struct CustomActionEditor: View {
    @EnvironmentObject var deck: Deck
    @State private var draft = CustomAction()
    var body: some View {
        DisclosureGroup("Пользовательские действия") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(deck.preferences.actions ?? []) { item in
                    HStack {
                        Text(item.label)
                        Spacer()
                        Button("Изменить") { draft = item }
                        Button {
                            deck.preferences.actions?.removeAll { $0.id == item.id };
                            deck.preferences.keyBindings?[item.id.uuidString] = nil; deck.registerKeys();
                            if draft.id == item.id { draft = CustomAction() }
                        } label: {
                            Image(systemName: "trash")
                        }.help("Убрать действие")
                    }
                }
                Picker(
                    "Действие",
                    selection: Binding(
                        get: { draft.verb },
                        set: { v in
                            draft.verb = v; draft.selection = ""; draft.fixed = nil;
                            draft.number = [.warmer, .cooler].contains(v) ? 250 : v == .input ? 17 : 1
                        })
                ) {
                    ForEach(CustomAction.Verb.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if draft.verb.needsDisplay {
                    Picker("Экран", selection: $draft.target) {
                        Text("Под указателем").tag("pointer")
                        Text("Выбранный").tag("selected")
                        Text("Главный").tag("main")
                        Text("Встроенный").tag("built")
                        ForEach(deck.screens) { s in Text(s.name + " · \(s.id)").tag(s.key) }
                    }
                }
                details
                HStack {
                    Button("Сохранить действие") {
                        var list = deck.preferences.actions ?? []
                        if let index = list.firstIndex(where: { $0.id == draft.id }) {
                            list[index] = draft
                        } else {
                            list.append(draft)
                        }
                        deck.preferences.actions = list
                        draft = CustomAction()
                        deck.registerKeys()
                    }.disabled(!valid).glassAction(prominent: true)
                    Button("Отменить") { draft = CustomAction() }.glassAction()
                }
                Text(
                    "После сохранения назначьте сочетание в списке ниже. Смена разрешения, подключение и команды питания требуют подтверждения."
                ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.top, 10)
        }
    }
    private var valid: Bool {
        switch draft.verb {
        case .mode: return draft.fixed != nil
        case .virtual, .group: return !draft.selection.isEmpty
        case .input: return (1...255).contains(draft.number)
        default: return true
        }
    }
    @ViewBuilder private var details: some View {
        if draft.verb.step {
            let k = [CustomAction.Verb.warmer, .cooler].contains(draft.verb)
            Stepper(
                "Шаг · \(draft.number)" + (k ? " К" : " %"), value: $draft.number, in: k ? 25...1500 : 1...25,
                step: k ? 25 : 1)
        } else if draft.verb == .mode {
            Menu(draft.fixed.map { $0.size.detail + " · " + $0.frequency } ?? "Режим…") {
                ForEach(deck.available) { s in
                    Menu(s.name) {
                        ForEach(s.sizes, id: \.self) { size in
                            Menu(size.detail) {
                                ForEach(s.variants(size)) { m in
                                    Button(m.frequency) {
                                        draft.fixed = m; draft.target = s.key
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else if draft.verb == .group {
            Picker("Группа", selection: $draft.selection) {
                Text("Выберите группу").tag("");
                ForEach(deck.preferences.extraGroups ?? []) { g in Text(g.name).tag(g.id.uuidString) }
            }
        } else if draft.verb == .virtual {
            Picker("Шаблон", selection: $draft.selection) {
                Text("Выберите экран").tag("");
                ForEach(deck.studio.savedDisplays) { s in Text(s.name).tag(s.id.uuidString) }
            }
        } else if draft.verb == .icc {
            Stepper("Место в избранном · \(draft.number)", value: $draft.number, in: 1...5)
        } else if draft.verb == .input {
            TextField("Номер входа VCP 0x60", value: $draft.number, format: .number)
        } else if draft.verb == .power {
            Picker("Питание", selection: $draft.number) {
                Text("Вкл.").tag(1); Text("Ожидание").tag(2); Text("Сон").tag(3); Text("Выкл.").tag(4)
            }
        }
    }
}
