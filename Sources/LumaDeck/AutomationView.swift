import LumaLanguage
import SwiftUI
import DeckCore

struct DisplayGroup: Codable, Identifiable {
    var id = UUID()
    var name: String
    var members: Set<String>
    var enabled = true
    var settings: SyncPlan?
    var matchScale = false
    var matchRate: Bool?
    var matchResolution: Bool?
    var syncNits = false
}

struct SceneRule: Identifiable, Codable {
    enum Trigger: String, CaseIterable, Codable {
        case connect = "Подключение дисплея", disconnect = "Отключение дисплея", wake = "Пробуждение Mac", application =
            "Переход в приложение", clock = "Каждый день"
    }
    var id = UUID()
    var trigger: Trigger
    var detail: String
    var profile: UUID
    var layout: Bool
    var enabled = true
}

struct ICCSwitch: Codable {
    var enabled = false
    var sdr = ""
    var hdr = ""
}

struct GroupEditor: View {
    @EnvironmentObject var deck: Deck
    @State private var draft = DisplayGroup(name: "", members: [])
    var body: some View {
        Surface {
            Text(L10n.text("Именованные группы", "Display Groups")).font(.headline)
            Text(
                L10n.text(
                    "Для экрана действует первая включённая группа, в которую он входит. Её параметры имеют приоритет над общей синхронизацией.",
                    "If a display belongs to several groups, the first enabled group takes priority. Its settings override the global sync settings."
                )
            ).foregroundStyle(.secondary)
            ForEach(deck.preferences.extraGroups ?? []) { group in
                HStack {
                    Toggle(
                        group.name,
                        isOn: .init(
                            get: { group.enabled },
                            set: { value in
                                update(group.id) { $0.enabled = value }
                            })
                    ).toggleStyle(.switch)
                    Spacer()
                    Text(
                        L10n.text(
                            "\(group.members.count) экр.",
                            "\(group.members.count) \(group.members.count == 1 ? "display" : "displays")")
                    ).foregroundStyle(.secondary)
                    Button(L10n.text("Править", "Edit")) { draft = group }
                    Button {
                        deck.preferences.extraGroups?.removeAll { $0.id == group.id }
                        if draft.id == group.id { draft = DisplayGroup(name: "", members: []) }
                    } label: {
                        Image(systemName: "trash")
                    }.help(L10n.text("Удалить группу", "Delete Group"))
                }
            }
            Divider()
            TextField(L10n.text("Название группы", "Group Name"), text: $draft.name).textFieldStyle(.roundedBorder)
            ForEach(deck.available) { s in
                Toggle(
                    s.name,
                    isOn: Binding(
                        get: { draft.members.contains(s.key) },
                        set: { value in
                            if value { draft.members.insert(s.key) } else { draft.members.remove(s.key) }
                        }))
            }
            Toggle(L10n.text("Сопоставлять яркость в нитах", "Match brightness in nits"), isOn: $draft.syncNits)
            Toggle(L10n.text("Подбирать одинаковый масштаб", "Match interface size"), isOn: $draft.matchScale)
            Toggle(
                L10n.text("Совпадение разрешения в точках", "Match resolution in points"),
                isOn: .init(get: { draft.matchResolution == true }, set: { draft.matchResolution = $0 }))
            Toggle(
                L10n.text("Совпадение частоты", "Match refresh rate"),
                isOn: .init(get: { draft.matchRate == true }, set: { draft.matchRate = $0 }))
            GroupTuning(group: $draft)
            HStack {
                Button(L10n.text("Сохранить группу", "Save Group")) {
                    if draft.settings == nil { draft.settings = SyncPlan() }
                    var list = deck.preferences.extraGroups ?? []
                    if let i = list.firstIndex(where: { $0.id == draft.id }) {
                        list[i] = draft
                    } else {
                        list.append(draft)
                    }
                    deck.preferences.extraGroups = list
                    draft = DisplayGroup(name: "", members: [])
                }.glassAction(prominent: true).disabled(
                    draft.members.count < 2 || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(L10n.text("Очистить", "Clear")) { draft = DisplayGroup(name: "", members: []) }.glassAction()
            }
        }
    }
    private func update(_ id: UUID, edit: (inout DisplayGroup) -> Void) {
        var list = deck.preferences.extraGroups ?? []
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[index]); deck.preferences.extraGroups = list
    }
}

struct AutomationView: View {
    @EnvironmentObject var deck: Deck
    @State private var trigger = SceneRule.Trigger.connect
    @State private var clock = Date()
    @State private var bundle = ""
    @State private var profile: UUID?
    @State private var layout = false
    private var detail: String {
        switch trigger {
        case .clock:
            let c = Calendar.current.dateComponents([.hour, .minute], from: clock)
            return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        case .application: return bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        default: return ""
        }
    }
    var body: some View {
        Surface {
            Label(L10n.text("Автоматические профили", "Profile Automation"), systemImage: "wand.and.stars").font(
                .headline)
            if deck.preferences.profiles.isEmpty {
                Text(
                    L10n.text(
                        "Сохраните профиль экрана, чтобы привязать его к событию или времени.",
                        "Save a display profile, then choose when to apply it.")
                ).foregroundStyle(.secondary)
                Button(L10n.text("Создать профиль", "Create Profile")) { deck.page = .profiles }.glassAction(
                    prominent: true)
            } else {
                rules
                editor
                Divider()
                Picker(
                    L10n.text("Закрепить расположение и режимы", "Pin layout and display modes"),
                    selection: $deck.preferences.protection
                ) {
                    Text(L10n.text("Выключено", "Off")).tag(UUID?.none)
                    ForEach(deck.preferences.profiles) { p in Text(p.name).tag(Optional(p.id)) }
                }.onChange(of: deck.preferences.protection) { _, _ in deck.queueProtection() }
                Text(
                    L10n.text(
                        "Если другие приложения поменяют раскладку, LumaDeck предложит вернуть выбранный профиль. Отмена снимет закрепление.",
                        "If another app changes the layout, LumaDeck will offer to restore this profile. Reverting the change unpins the profile."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle(
                L10n.text(
                    "Предлагать отключить встроенный экран при подключении нового основного дисплея",
                    "Offer to turn off the built-in display when a new main display connects"),
                isOn: deck.flag(\.autoHideBuiltIn))
            Text(
                L10n.text(
                    "При смене расположения, подключений или режима у вас будет 15 секунд на подтверждение.",
                    "You’ll have 15 seconds to confirm changes to display connections, layout, or mode.")
            )
            .foregroundStyle(.secondary).font(.caption)
        }
        if let s = deck.current { AccessoryEditor(screen: s).id(s.key) }
        if let s = deck.current, s.hdr >= 0 { ICCEditor(screen: s).id(s.key) }
        Surface {
            Label(L10n.text("Управление из других программ", "Control from Other Apps"), systemImage: "terminal").font(
                .headline)
            Toggle(
                L10n.text(
                    "Разрешить изменения через CLI, MCP, HTTP и консоль",
                    "Allow changes from the CLI, MCP, HTTP, and console"), isOn: deck.flag(\.allowRemote)
            ).toggleStyle(
                .switch)
            Text(
                L10n.text(
                    "Разрешает другим процессам вашей учётной записи управлять запущенным LumaDeck. Подтверждение смены видеорежима остаётся включённым.",
                    "Other processes running under your account can control LumaDeck. Display mode changes still require confirmation."
                )
            ).foregroundStyle(.secondary)
            HStack {
                Button(L10n.text("Скопировать путь к CLI", "Copy CLI Path")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Bundle.main.executablePath ?? "", forType: .string)
                }.glassAction()
                Button(L10n.text("Скопировать настройки MCP", "Copy MCP Configuration")) {
                    guard let path = Bundle.main.executablePath,
                        let data = try? JSONSerialization.data(
                            withJSONObject: ["mcpServers": ["LumaDeck": ["command": path, "args": ["mcp"]]]],
                            options: [.prettyPrinted, .withoutEscapingSlashes])
                    else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
                }.glassAction()
            }
        }
        HTTPConsoleView()
        if !deck.history.isEmpty {
            Surface {
                HStack {
                    Text(L10n.text("События этого сеанса", "Session Activity")).font(.headline)
                    Spacer()
                    Button(L10n.text("Очистить", "Clear")) { deck.history = [] }.buttonStyle(.link)
                }
                ForEach(Array(deck.history.enumerated()), id: \.offset) { entry in
                    Text(entry.element).monospacedDigit().textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private var editor: some View {
        Picker(L10n.text("Событие", "Trigger"), selection: $trigger) {
            ForEach(SceneRule.Trigger.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
        }
        if trigger == .clock {
            DatePicker(L10n.text("Время", "Time"), selection: $clock, displayedComponents: .hourAndMinute)
        }
        if trigger == .application {
            HStack {
                TextField(L10n.text("Идентификатор приложения", "App Bundle ID"), text: $bundle).textFieldStyle(
                    .roundedBorder)
                Button(L10n.text("Выбрать приложение…", "Choose App…")) {
                    let dialog = NSOpenPanel()
                    dialog.allowedContentTypes = [.applicationBundle]
                    dialog.directoryURL = URL(fileURLWithPath: "/Applications")
                    if dialog.runModal() == .OK, let url = dialog.url, let id = Bundle(url: url)?.bundleIdentifier {
                        bundle = id
                    }
                }
            }
        }
        Picker(L10n.text("Профиль", "Profile"), selection: $profile) {
            Text(L10n.text("Выбрать…", "Choose…")).tag(UUID?.none)
            ForEach(deck.preferences.profiles) { p in Text(p.name).tag(Optional(p.id)) }
        }
        Toggle(
            L10n.text("Также восстановить режимы и расположение", "Restore display modes and layout too"), isOn: $layout
        )
        Button(L10n.text("Добавить правило", "Add Rule")) {
            guard let profile else { return }
            var list = deck.preferences.rules ?? []
            list.append(SceneRule(trigger: trigger, detail: detail, profile: profile, layout: layout))
            deck.preferences.rules = list
        }.glassAction(prominent: true).disabled(
            profile == nil || (trigger == .application && detail.isEmpty)
                || (deck.preferences.rules ?? []).contains { $0.trigger == trigger && $0.detail == detail })
    }

    @ViewBuilder private var rules: some View {
        ForEach(deck.preferences.rules ?? []) { rule in
            HStack {
                Toggle(
                    L10n.text("Включено", "Enabled"),
                    isOn: .init(
                        get: { rule.enabled },
                        set: { enabled in
                            if let i = deck.preferences.rules?.firstIndex(where: { $0.id == rule.id }) {
                                deck.preferences.rules?[i].enabled = enabled
                            }
                        })
                ).toggleStyle(.switch).labelsHidden()
                VStack(alignment: .leading) {
                    Text(rule.trigger.title + " " + rule.detail).fontWeight(.medium)
                    Text(
                        (deck.preferences.profiles.first { $0.id == rule.profile }?.name ?? "—")
                            + (rule.layout
                                ? L10n.text(" · Весь профиль", " · Full Profile")
                                : L10n.text(" · Только свет", " · Brightness & Color Only"))
                    ).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    deck.preferences.rules?.removeAll { $0.id == rule.id }
                } label: {
                    Image(systemName: "trash")
                }.help(L10n.text("Удалить правило", "Delete Rule"))
            }
            Divider()
        }
    }
}

private struct ICCEditor: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    func value<T>(_ path: WritableKeyPath<ICCSwitch, T>) -> Binding<T> {
        Binding(
            get: { (deck.preferences.profilePair?[screen.key] ?? ICCSwitch())[keyPath: path] },
            set: { new in
                var entries = deck.preferences.profilePair ?? [:]
                entries[screen.key, default: ICCSwitch()][keyPath: path] = new
                deck.preferences.profilePair = entries
            })
    }
    var body: some View {
        Surface {
            Toggle(
                L10n.text("Разные ICC для SDR и HDR · ", "SDR and HDR Color Profiles · ") + screen.name,
                isOn: value(\.enabled)
            ).font(.headline).toggleStyle(
                .switch)
            Text(
                L10n.text(
                    "При переходе в другой режим macOS будет предложено сменить цветовой профиль.",
                    "When macOS switches between SDR and HDR, LumaDeck will offer to switch color profiles.")
            ).foregroundStyle(
                .secondary)
            forMode("SDR", \.sdr)
            forMode("HDR", \.hdr)
        }
    }
    private func forMode(_ title: String, _ path: WritableKeyPath<ICCSwitch, String>) -> some View {
        Picker(title, selection: value(path)) {
            Text(L10n.text("Заводской", "Factory Default")).tag("")
            ForEach(deck.profiles) { item in Text(item.title).tag(item.id) }
        }
    }
}

extension SceneRule.Trigger {
    var title: String {
        guard L10n.isEnglish else { return rawValue }
        switch self {
        case .connect: return "Display Connected"
        case .disconnect: return "Display Disconnected"
        case .wake: return "Mac Wakes Up"
        case .application: return "App Becomes Active"
        case .clock: return "Every Day"
        }
    }
}
