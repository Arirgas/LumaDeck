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
            Text("Именованные группы").font(.headline)
            Text(
                "Для экрана действует первая включённая группа, в которую он входит. Её параметры имеют приоритет над общей синхронизацией."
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
                    Text("\(group.members.count) экр.").foregroundStyle(.secondary)
                    Button("Править") { draft = group }
                    Button {
                        deck.preferences.extraGroups?.removeAll { $0.id == group.id }
                        if draft.id == group.id { draft = DisplayGroup(name: "", members: []) }
                    } label: {
                        Image(systemName: "trash")
                    }.help("Удалить группу")
                }
            }
            Divider()
            TextField("Название группы", text: $draft.name).textFieldStyle(.roundedBorder)
            ForEach(deck.available) { s in
                Toggle(
                    s.name,
                    isOn: Binding(
                        get: { draft.members.contains(s.key) },
                        set: { value in
                            if value { draft.members.insert(s.key) } else { draft.members.remove(s.key) }
                        }))
            }
            Toggle("Сопоставлять яркость в нитах", isOn: $draft.syncNits)
            Toggle("Подбирать одинаковый масштаб", isOn: $draft.matchScale)
            Toggle(
                "Совпадение разрешения в точках",
                isOn: .init(get: { draft.matchResolution == true }, set: { draft.matchResolution = $0 }))
            Toggle("Совпадение частоты", isOn: .init(get: { draft.matchRate == true }, set: { draft.matchRate = $0 }))
            GroupTuning(group: $draft)
            HStack {
                Button("Сохранить группу") {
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
                Button("Очистить") { draft = DisplayGroup(name: "", members: []) }.glassAction()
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
            Label("Автоматические профили", systemImage: "wand.and.stars").font(.headline)
            if deck.preferences.profiles.isEmpty {
                Text("Сохраните профиль экрана, чтобы привязать его к событию или времени.").foregroundStyle(.secondary)
                Button("Создать профиль") { deck.page = .profiles }.glassAction(prominent: true)
            } else {
                rules
                editor
                Divider()
                Picker("Закрепить расположение и режимы", selection: $deck.preferences.protection) {
                    Text("Выключено").tag(UUID?.none)
                    ForEach(deck.preferences.profiles) { p in Text(p.name).tag(Optional(p.id)) }
                }.onChange(of: deck.preferences.protection) { _, _ in deck.queueProtection() }
                Text(
                    "Если другие приложения поменяют раскладку, LumaDeck предложит вернуть выбранный профиль. Отмена снимет закрепление."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle(
                "Предлагать отключить встроенный экран при подключении нового основного дисплея",
                isOn: deck.flag(\.autoHideBuiltIn))
            Text("При смене расположения, подключений или режима у вас будет 15 секунд на подтверждение.")
                .foregroundStyle(.secondary).font(.caption)
        }
        if let s = deck.current { AccessoryEditor(screen: s).id(s.key) }
        if let s = deck.current, s.hdr >= 0 { ICCEditor(screen: s).id(s.key) }
        Surface {
            Label("Управление из других программ", systemImage: "terminal").font(.headline)
            Toggle("Разрешить изменения через CLI, MCP, HTTP и консоль", isOn: deck.flag(\.allowRemote)).toggleStyle(
                .switch)
            Text(
                "Разрешает другим процессам вашей учётной записи управлять запущенным LumaDeck. Подтверждение смены видеорежима остаётся включённым."
            ).foregroundStyle(.secondary)
            HStack {
                Button("Скопировать путь к CLI") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Bundle.main.executablePath ?? "", forType: .string)
                }.glassAction()
                Button("Скопировать настройки MCP") {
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
                    Text("События этого сеанса").font(.headline)
                    Spacer()
                    Button("Очистить") { deck.history = [] }.buttonStyle(.link)
                }
                ForEach(Array(deck.history.enumerated()), id: \.offset) { entry in
                    Text(entry.element).monospacedDigit().textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private var editor: some View {
        Picker("Событие", selection: $trigger) {
            ForEach(SceneRule.Trigger.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
        }
        if trigger == .clock { DatePicker("Время", selection: $clock, displayedComponents: .hourAndMinute) }
        if trigger == .application {
            HStack {
                TextField("Идентификатор приложения", text: $bundle).textFieldStyle(.roundedBorder)
                Button("Выбрать приложение…") {
                    let dialog = NSOpenPanel()
                    dialog.allowedContentTypes = [.applicationBundle]
                    dialog.directoryURL = URL(fileURLWithPath: "/Applications")
                    if dialog.runModal() == .OK, let url = dialog.url, let id = Bundle(url: url)?.bundleIdentifier {
                        bundle = id
                    }
                }
            }
        }
        Picker("Профиль", selection: $profile) {
            Text("Выбрать…").tag(UUID?.none)
            ForEach(deck.preferences.profiles) { p in Text(p.name).tag(Optional(p.id)) }
        }
        Toggle("Также восстановить режимы и расположение", isOn: $layout)
        Button("Добавить правило") {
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
                    "Включено",
                    isOn: .init(
                        get: { rule.enabled },
                        set: { enabled in
                            if let i = deck.preferences.rules?.firstIndex(where: { $0.id == rule.id }) {
                                deck.preferences.rules?[i].enabled = enabled
                            }
                        })
                ).toggleStyle(.switch).labelsHidden()
                VStack(alignment: .leading) {
                    Text(rule.trigger.rawValue + " " + rule.detail).fontWeight(.medium)
                    Text(
                        (deck.preferences.profiles.first { $0.id == rule.profile }?.name ?? "—")
                            + (rule.layout ? " · Весь профиль" : " · Только свет")
                    ).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    deck.preferences.rules?.removeAll { $0.id == rule.id }
                } label: {
                    Image(systemName: "trash")
                }.help("Удалить правило")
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
            Toggle("Разные ICC для SDR и HDR · " + screen.name, isOn: value(\.enabled)).font(.headline).toggleStyle(
                .switch)
            Text("При переходе в другой режим macOS будет предложено сменить цветовой профиль.").foregroundStyle(
                .secondary)
            forMode("SDR", \.sdr)
            forMode("HDR", \.hdr)
        }
    }
    private func forMode(_ title: String, _ path: WritableKeyPath<ICCSwitch, String>) -> some View {
        Picker(title, selection: value(path)) {
            Text("Заводской").tag("")
            ForEach(deck.profiles) { item in Text(item.title).tag(item.id) }
        }
    }
}
