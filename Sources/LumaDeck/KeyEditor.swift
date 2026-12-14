import Carbon.HIToolbox
import SwiftUI

struct KeyBinding: Codable, Hashable {
    var code: Int
    var modifier: Int = controlKey | optionKey
    var enabled = true
    static let bases = [
        kVK_ANSI_L, kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_ANSI_0,
        kVK_ANSI_T, kVK_ANSI_H, kVK_ANSI_P, kVK_ANSI_A, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_9, kVK_ANSI_8, kVK_ANSI_7,
        kVK_ANSI_B, kVK_ANSI_R, kVK_ANSI_W, kVK_ANSI_C, kVK_ANSI_I, kVK_ANSI_S, kVK_ANSI_G, kVK_ANSI_X, kVK_ANSI_V,
    ]
    static let actions = [
        "Показать или скрыть окно", "Ярче", "Темнее", "Предыдущий избранный режим", "Следующий избранный режим",
        "Сбросить эффекты",
        "Пульт ТВ", "Переключить HDR", "Профили", "Панель звука", "Монитор", "Переключить Night Shift",
        "Микшер · громче", "Микшер · тише", "Микшер · без звука", "Чёрный экран",
        "Плавающий пульт ТВ", "Теплее", "Холоднее", "Следующий ICC", "Отключить сон на час или отменить таймер",
        "Применить привязки", "Остановить показ", "Студия",
    ]
    static let keys: [(String, Int)] = [
        ("↑", kVK_UpArrow), ("↓", kVK_DownArrow), ("←", kVK_LeftArrow), ("→", kVK_RightArrow),
        ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
        ("5", kVK_ANSI_5),
        ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
        ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D), ("E", kVK_ANSI_E),
        ("F", kVK_ANSI_F),
        ("G", kVK_ANSI_G), ("H", kVK_ANSI_H), ("I", kVK_ANSI_I), ("J", kVK_ANSI_J), ("K", kVK_ANSI_K),
        ("L", kVK_ANSI_L),
        ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O), ("P", kVK_ANSI_P), ("Q", kVK_ANSI_Q),
        ("R", kVK_ANSI_R),
        ("S", kVK_ANSI_S), ("T", kVK_ANSI_T), ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W),
        ("X", kVK_ANSI_X),
        ("Y", kVK_ANSI_Y), ("Z", kVK_ANSI_Z),
    ]
    static let modifiers: [(String, Int)] = [
        ("⌃ ⌥", controlKey | optionKey), ("⌃ ⇧", controlKey | shiftKey), ("⌥ ⇧", optionKey | shiftKey),
        ("⌃ ⌘", controlKey | cmdKey), ("⌥ ⌘", optionKey | cmdKey), ("⇧ ⌘", shiftKey | cmdKey),
        ("⌃ ⌥ ⌘", controlKey | optionKey | cmdKey),
    ]
}
struct KeyAction: Identifiable {
    let id: String
    let label: String
    let binding: KeyBinding
    var profile: UUID?
    var control: UUID?
}
extension Deck {
    var keyActions: [KeyAction] {
        var list = [KeyAction]()
        for (i, code) in KeyBinding.bases.enumerated() {
            list.append(
                KeyAction(
                    id: String(i), label: KeyBinding.actions[i],
                    binding: preferences.keyBindings?[String(i)] ?? KeyBinding(code: code, enabled: i < 6)))
        }
        for item in preferences.profiles {
            list.append(
                KeyAction(
                    id: item.id.uuidString, label: "Профиль · " + item.name,
                    binding: preferences.keyBindings?[item.id.uuidString]
                        ?? KeyBinding(code: kVK_ANSI_1, enabled: false), profile: item.id))
        }
        for item in preferences.accessories ?? [] where item.enabled && (!offline || item.localOnly(reading: false))
            && (item.style == .button || item.style == .toggle)
        {
            list.append(
                KeyAction(
                    id: item.id.uuidString, label: "Интеграция · " + item.name,
                    binding: preferences.keyBindings?[item.id.uuidString]
                        ?? KeyBinding(code: kVK_ANSI_D, enabled: false), control: item.id))
        }
        for item in preferences.actions ?? [] {
            let target = available.first { $0.key == item.target }?.name
            list.append(
                KeyAction(
                    id: item.id.uuidString, label: item.label + (target.map { " · " + $0 } ?? ""),
                    binding: preferences.keyBindings?[item.id.uuidString]
                        ?? KeyBinding(code: kVK_ANSI_1, enabled: false)))
        }
        return list
    }
    func selectPointerDisplay() {
        let point = NSEvent.mouseLocation
        if let native = NSScreen.screens.first(where: { $0.frame.contains(point) }),
            let id = native.deviceDescription[.init("NSScreenNumber")] as? UInt32,
            available.contains(where: { $0.id == id })
        {
            selected = id
        }
    }
}
struct KeyEditor: View {
    @EnvironmentObject var deck: Deck
    @State private var conflictID: String?
    @State private var conflictText = ""

    private func assignment(_ action: KeyAction) -> Binding<KeyBinding> {
        Binding(
            get: { deck.preferences.keyBindings?[action.id] ?? action.binding },
            set: { candidate in
                if candidate.enabled && !ShortcutInput.supported(candidate) {
                    conflictText = "Запишите новое сочетание с ⌃, ⌥ или ⌘."
                    conflictID = action.id
                    return
                }
                if let other = ShortcutInput.conflict(candidate, id: action.id, among: deck.keyActions) {
                    conflictText = "Сочетание " + ShortcutInput.label(candidate) + " занято действием «" + other + "»."
                    conflictID = action.id
                    return
                }
                conflictID = nil
                var list = deck.preferences.keyBindings ?? [:]
                list[action.id] = candidate
                deck.preferences.keyBindings = list
                if !ShortcutRecorder.isRecording { deck.registerKeys() }
            })
    }

    var body: some View {
        if deck.preferences.shortcuts {
            Toggle("Управлять экраном под указателем", isOn: deck.flag(\.followPointer))
            Text(
                "Нажмите поле и введите сочетание с ⌃, ⌥ или ⌘. F1–F20 можно назначить отдельно. Esc отменяет запись, Delete снимает назначение."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            CustomActionEditor()
            let actions = deck.keyActions
            ForEach(actions) { action in
                let value = assignment(action)
                HStack {
                    Toggle(action.label, isOn: value.enabled).lineLimit(1).help(action.label)
                    Spacer()
                    ShortcutRecorder(binding: value)
                    Menu {
                        Picker("Модификаторы", selection: value.modifier) {
                            if ShortcutInput.functions.contains(action.binding.code) {
                                Text("Без модификаторов").tag(0)
                            }
                            ForEach(ShortcutInput.modifiers, id: \.1) { entry in Text(entry.0).tag(entry.1) }
                        }
                        Picker("Клавиша", selection: value.code) {
                            ForEach(ShortcutInput.keys, id: \.1) { entry in
                                Text(entry.0).tag(entry.1).disabled(
                                    action.binding.modifier == 0 && !ShortcutInput.functions.contains(entry.1))
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Выбрать вручную")
                }
                if conflictID == action.id {
                    Label(conflictText, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if let other = ShortcutInput.conflict(action.binding, id: action.id, among: actions) {
                    Label(
                        "Сочетание повторяется у «\(other)». Оба назначения приостановлены.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button("Вернуть стандартные сочетания") {
                conflictID = nil; deck.preferences.keyBindings = nil; deck.registerKeys()
            }.buttonStyle(.link)
        }
        Divider()
        Picker(
            "Уведомления на экране",
            selection: .init(get: { deck.preferences.hudStyle ?? "glass" }, set: { deck.preferences.hudStyle = $0 })
        ) {
            Text("Стекло").tag("glass")
            Text("Компактные").tag("compact")
            Text("Выключены").tag("off")
        }
        if deck.preferences.hudStyle != "off" {
            Picker(
                "Положение",
                selection: .init(
                    get: { deck.preferences.hudLocation ?? "bottom" }, set: { deck.preferences.hudLocation = $0 })
            ) {
                Text("У выреза · с кнопками").tag("notch")
                Text("Сверху").tag("top")
                Text("В центре").tag("middle")
                Text("Снизу").tag("bottom")
            }
            Toggle("Яркость в нитах, если доступно", isOn: deck.flag(\.showNits))
            Button("Пример") { deck.hud("sun.max.fill", "Яркость  75 %", 0.75) }.glassAction()
        }
        Toggle("Передавать индикаторы другим приложениям на Mac", isOn: deck.flag(\.externalFeedback))
    }
}
