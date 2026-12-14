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
        for item in preferences.accessories ?? [] where item.enabled && (item.style == .button || item.style == .toggle)
        {
            list.append(
                KeyAction(
                    id: item.id.uuidString, label: "Интеграция · " + item.name,
                    binding: preferences.keyBindings?[item.id.uuidString]
                        ?? KeyBinding(code: kVK_ANSI_D, enabled: false), control: item.id))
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
    private func setting<T>(_ key: WritableKeyPath<KeyBinding, T>, for action: KeyAction) -> Binding<T> {
        Binding(
            get: { action.binding[keyPath: key] },
            set: { new in
                var value = action.binding
                value[keyPath: key] = new
                var list = deck.preferences.keyBindings ?? [:]
                list[action.id] = value
                deck.preferences.keyBindings = list
                deck.registerKeys()
            })
    }
    var body: some View {
        if deck.preferences.shortcuts {
            Toggle("Управлять экраном под указателем", isOn: deck.flag(\.followPointer))
            ForEach(deck.keyActions) { action in
                HStack {
                    Toggle(action.label, isOn: setting(\.enabled, for: action)).lineLimit(1)
                    Spacer()
                    Picker("Модификаторы", selection: setting(\.modifier, for: action)) {
                        ForEach(KeyBinding.modifiers, id: \.1) { e in Text(e.0).tag(e.1) }
                    }.labelsHidden().frame(width: 96)
                    Picker("Клавиша", selection: setting(\.code, for: action)) {
                        ForEach(KeyBinding.keys, id: \.1) { e in Text(e.0).tag(e.1) }
                    }.labelsHidden().frame(width: 68)
                }
            }
            Button("Вернуть стандартные сочетания") {
                deck.preferences.keyBindings = nil; deck.registerKeys()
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
