import LumaLanguage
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
        L10n.text("Показать или скрыть окно", "Show or Hide LumaDeck"), L10n.text("Ярче", "Increase Brightness"),
        L10n.text("Темнее", "Decrease Brightness"), L10n.text("Предыдущий избранный режим", "Previous Favorite Mode"),
        L10n.text("Следующий избранный режим", "Next Favorite Mode"),
        L10n.text("Сбросить эффекты", "Reset Adjustments"),
        L10n.text("Пульт ТВ", "TV Remote"), L10n.text("Переключить HDR", "Toggle HDR"),
        L10n.text("Профили", "Profiles"), L10n.text("Панель звука", "Audio Controls"), L10n.text("Монитор", "Monitor"),
        L10n.text("Переключить Night Shift", "Toggle Night Shift"),
        L10n.text("Микшер · громче", "Mixer · Volume Up"), L10n.text("Микшер · тише", "Mixer · Volume Down"),
        L10n.text("Микшер · без звука", "Mixer · Toggle Mute"), L10n.text("Чёрный экран", "Blackout"),
        L10n.text("Плавающий пульт ТВ", "Floating TV Remote"), L10n.text("Теплее", "Make Warmer"),
        L10n.text("Холоднее", "Make Cooler"), L10n.text("Следующий ICC", "Next ICC Profile"),
        L10n.text("Отключить сон на час или отменить таймер", "Prevent Sleep for One Hour or Cancel Timer"),
        L10n.text("Применить привязки", "Apply Alignment Rules"), L10n.text("Остановить показ", "Stop Stream"),
        L10n.text("Студия", "Studio"),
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
                    id: item.id.uuidString, label: L10n.text("Профиль · ", "Profile · ") + item.name,
                    binding: preferences.keyBindings?[item.id.uuidString]
                        ?? KeyBinding(code: kVK_ANSI_1, enabled: false), profile: item.id))
        }
        for item in preferences.accessories ?? []
        where item.enabled && (!offline || item.localOnly(reading: false))
            && (item.style == .button || item.style == .toggle)
        {
            list.append(
                KeyAction(
                    id: item.id.uuidString, label: L10n.text("Интеграция · ", "Integration · ") + item.name,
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
                    conflictText = L10n.text(
                        "Запишите новое сочетание с ⌃, ⌥ или ⌘.", "Record a shortcut that includes ⌃, ⌥, or ⌘.")
                    conflictID = action.id
                    return
                }
                if let other = ShortcutInput.conflict(candidate, id: action.id, among: deck.keyActions) {
                    conflictText = L10n.text(
                        "Сочетание \(ShortcutInput.label(candidate)) занято действием «\(other)».",
                        "\(ShortcutInput.label(candidate)) is already assigned to “\(other)”.")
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
            Toggle(
                L10n.text("Управлять экраном под указателем", "Control the display under the pointer"),
                isOn: deck.flag(\.followPointer))
            Text(
                L10n.text(
                    "Нажмите поле и введите сочетание с ⌃, ⌥ или ⌘. F1–F20 можно назначить отдельно. Esc отменяет запись, Delete снимает назначение.",
                    "Click a field and press a shortcut with ⌃, ⌥, or ⌘. F1–F20 work on their own. Press Esc to cancel or Delete to clear a shortcut."
                )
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
                        Picker(L10n.text("Модификаторы", "Modifiers"), selection: value.modifier) {
                            if ShortcutInput.functions.contains(action.binding.code) {
                                Text(L10n.text("Без модификаторов", "No Modifiers")).tag(0)
                            }
                            ForEach(ShortcutInput.modifiers, id: \.1) { entry in Text(entry.0).tag(entry.1) }
                        }
                        Picker(L10n.text("Клавиша", "Key"), selection: value.code) {
                            ForEach(ShortcutInput.keys, id: \.1) { entry in
                                Text(entry.0).tag(entry.1).disabled(
                                    action.binding.modifier == 0 && !ShortcutInput.functions.contains(entry.1))
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(
                        L10n.text("Выбрать вручную", "Choose Manually"))
                }
                if conflictID == action.id {
                    Label(conflictText, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if let other = ShortcutInput.conflict(action.binding, id: action.id, among: actions) {
                    Label(
                        L10n.text(
                            "Сочетание повторяется у «\(other)». Оба назначения приостановлены.",
                            "“\(other)” uses the same shortcut. Both shortcuts are paused."),
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(L10n.text("Вернуть стандартные сочетания", "Restore Default Shortcuts")) {
                conflictID = nil; deck.preferences.keyBindings = nil; deck.registerKeys()
            }.buttonStyle(.link)
        }
        Divider()
        Picker(
            L10n.text("Уведомления на экране", "Onscreen Indicators"),
            selection: .init(get: { deck.preferences.hudStyle ?? "glass" }, set: { deck.preferences.hudStyle = $0 })
        ) {
            Text(L10n.text("Стекло", "Glass")).tag("glass")
            Text(L10n.text("Компактные", "Compact")).tag("compact")
            Text(L10n.text("Выключены", "Off")).tag("off")
        }
        if deck.preferences.hudStyle != "off" {
            Picker(
                L10n.text("Положение", "Position"),
                selection: .init(
                    get: { deck.preferences.hudLocation ?? "bottom" }, set: { deck.preferences.hudLocation = $0 })
            ) {
                Text(L10n.text("У выреза · с кнопками", "Around the Notch with Controls")).tag("notch")
                Text(L10n.text("Сверху", "Top")).tag("top")
                Text(L10n.text("В центре", "Center")).tag("middle")
                Text(L10n.text("Снизу", "Bottom")).tag("bottom")
            }
            Toggle(
                L10n.text("Яркость в нитах, если доступно", "Show brightness in nits when available"),
                isOn: deck.flag(\.showNits))
            Button(L10n.text("Пример", "Preview")) {
                deck.hud("sun.max.fill", L10n.text("Яркость  75 %", "Brightness  75%"), 0.75)
            }.glassAction()
        }
        Toggle(
            L10n.text(
                "Передавать индикаторы другим приложениям на Mac", "Share indicator events with other apps on this Mac"),
            isOn: deck.flag(\.externalFeedback))
    }
}
