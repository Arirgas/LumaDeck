import LumaLanguage
import SwiftUI
import Combine
import DeckCore

@MainActor final class IntegrationHub: ObservableObject {
    @Published var values = [UUID: Int]()
    @Published var running = Set<UUID>()
    @Published var notices = [UUID: String]()
    private var jobs = [UUID: Task<Void, Never>]()
    private var last = [UUID: Date]()
    private var ticker: AnyCancellable?
    private weak var deck: Deck?
    func start(_ deck: Deck) {
        self.deck = deck
        ticker = Timer.publish(every: 5, on: .main, in: .common).autoconnect().sink { [weak self] date in
            guard let self, let deck = self.deck, !deck.locked else { return }
            for item in deck.preferences.accessories ?? [] where item.enabled && item.canRead && item.interval >= 10 {
                guard !deck.offline || item.localOnly(reading: true),
                    date.timeIntervalSince(self.last[item.id] ?? .distantPast) >= Double(item.interval),
                    let s = deck.available.first(where: { $0.key == item.key })
                else { continue }
                self.run(item, s, read: true)
            }
        }
    }
    func stop() {
        ticker = nil; for task in jobs.values { task.cancel() }; jobs.removeAll(); running.removeAll(); deck = nil
    }
    func save(_ item: Accessory, remove: Bool = false) {
        guard let deck else { return }
        if jobs[item.id] != nil { return }
        var list = deck.preferences.accessories ?? []
        list.removeAll { $0.id == item.id }
        if !remove { list.append(item) }
        values[item.id] = nil; notices[item.id] = nil; last[item.id] = nil
        deck.preferences.accessories = list
        if remove { deck.preferences.keyBindings?[item.id.uuidString] = nil }
        deck.registerKeys()
    }
    func run(_ item: Accessory, _ screen: Screen, read: Bool = false, value: Int? = nil) {
        guard let deck, item.enabled, screen.key == item.key, deck.preferences.accessories?.contains(item) == true,
            !running.contains(item.id), screen.isCurrent || (item.style == .event && item.event == .disconnect)
        else { return }
        guard !deck.offline || item.localOnly(reading: read) else {
            notices[item.id] = L10n.text("Недоступно в автономном режиме.", "Unavailable in offline mode.")
            return
        }
        let access = deck.access
        let current = values[item.id] ?? item.bounds.lowerBound
        let sent = value ?? (read ? current : item.style == .toggle ? 1 - current : 1)
        running.insert(item.id)
        last[item.id] = Date()
        jobs[item.id] = Task { [weak self] in
            defer { self?.jobs[item.id] = nil; self?.running.remove(item.id) }
            do {
                let v = try await item.perform(value: sent, display: screen.id, reading: read, access: access)
                guard !Task.isCancelled else { return }
                self?.values[item.id] = v
                self?.notices[item.id] =
                    read
                    ? L10n.text("Значение прочитано", "Value updated") : L10n.text("Команда отправлена", "Command sent")
                if !read { self?.deck?.logEvent(L10n.text("Интеграция · ", "Integration · ") + item.name) }
            } catch {
                if Task.isCancelled || (self?.deck?.offline == true && !item.localOnly(reading: read)) {
                    self?.notices[item.id] = L10n.text("Запрос отменён.", "Request canceled.")
                    return
                }
                self?.notices[item.id] = L10n.text("Операция не выполнена", "Action failed")
                self?.deck?.logEvent(L10n.text("Сбой интеграции · ", "Integration failed · ") + item.name)
            }
        }
    }
    func lifecycle(_ event: Accessory.Event) {
        for screen in deck?.available ?? [] { fire(event, screen) }
    }
    private func fire(_ event: Accessory.Event, _ screen: Screen) {
        for item in deck?.preferences.accessories ?? []
        where item.style == .event && item.enabled && item.event == event && item.key == screen.key {
            run(item, screen)
        }
    }
    func changed(_ previous: [Screen], _ now: [Screen]) {
        for old in previous where !now.contains(where: { $0.key == old.key }) { fire(.disconnect, old) }
        for s in now {
            guard let old = previous.first(where: { $0.key == s.key }) else { fire(.connect, s); continue }
            if s.hdr != old.hdr && s.hdr >= 0 { fire(s.hdr == 1 ? .hdr : .sdr, s) }
            if s.current != old.current { fire(.mode, s) }
        }
    }
}

struct AccessoryControls: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    @ObservedObject var hub: IntegrationHub
    var body: some View {
        let list = (deck.preferences.accessories ?? []).filter {
            $0.key == screen.key && $0.enabled && $0.style != .event
        }
        if !list.isEmpty {
            Surface {
                Label(L10n.text("Мои регуляторы", "My Controls"), systemImage: "slider.horizontal.3").font(.headline)
                ForEach(list) { item in
                    ControlLine(item: item, screen: screen, hub: hub)
                }
            }
        }
    }
}
private struct ControlLine: View {
    let item: Accessory
    let screen: Screen
    @ObservedObject var hub: IntegrationHub
    @EnvironmentObject var deck: Deck
    @State private var draft: Int?
    var body: some View {
        let v = draft ?? hub.values[item.id] ?? item.bounds.lowerBound
        HStack {
            Group {
                if item.style == .slider {
                    Text(item.name)
                    Slider(
                        value: Binding(get: { Double(v) }, set: { draft = Int($0.rounded()) }),
                        in: Double(item.bounds.lowerBound)...Double(item.bounds.upperBound), step: 1,
                        onEditingChanged: { editing in
                            if !editing, let wanted = draft { hub.run(item, screen, value: wanted); draft = nil }
                        }
                    ).accessibilityLabel(item.name)
                    Text("\(v)").monospacedDigit()
                    Button(L10n.text("Задать", "Set")) {
                        hub.run(item, screen, value: v); draft = nil
                    }.buttonStyle(.link)
                } else if item.style == .toggle {
                    Toggle(item.name, isOn: .init(get: { v != 0 }, set: { hub.run(item, screen, value: $0 ? 1 : 0) }))
                        .toggleStyle(.switch)
                } else {
                    Button(item.name) { hub.run(item, screen) }.glassAction()
                }
            }.disabled(deck.offline && !item.localOnly(reading: false))
            if item.canRead {
                Button {
                    hub.run(item, screen, read: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help(L10n.text("Прочитать значение", "Read Value")).disabled(
                    deck.offline && !item.localOnly(reading: true))
            }
            if hub.running.contains(item.id) { ProgressView().controlSize(.small) }
        }.disabled(hub.running.contains(item.id))
        if deck.offline && (!item.localOnly(reading: false) || (item.canRead && !item.localOnly(reading: true))) {
            Text(
                L10n.text(
                    "Автономный режим · внешние действия приостановлены", "Offline Mode · External actions paused")
            ).font(.caption).foregroundStyle(.secondary)
        } else if let note = hub.notices[item.id] {
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AccessoryEditor: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    @State private var draft: Accessory
    @State private var problem: String?
    init(screen: Screen) { self.screen = screen; _draft = State(initialValue: Accessory(key: screen.key)) }
    var body: some View {
        Surface {
            Label(L10n.text("Интеграции · ", "Integrations · ") + screen.name, systemImage: "switch.2").font(.headline)
            Text(
                L10n.text(
                    "Регуляторы появляются в обзоре. События выполняют действие в фоне. Управление доступно только из приложения.",
                    "Controls appear in Overview. Event actions run in the background. Manage them here in LumaDeck.")
            ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if deck.offline {
                Label(
                    L10n.text(
                        "Автономный режим. Внешние HTTP-запросы и Bash приостановлены. Их настройки сохраняются.",
                        "Offline mode pauses external HTTP requests and Bash scripts. Your settings are saved."),
                    systemImage: "network.slash"
                ).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ForEach((deck.preferences.accessories ?? []).filter { $0.key == screen.key }) { item in
                HStack {
                    Toggle(
                        item.name,
                        isOn: .init(
                            get: { item.enabled },
                            set: { enabled in
                                var updated = item; updated.enabled = enabled; deck.integrations.save(updated)
                            }))
                    Spacer()
                    Text(item.style == .event ? item.event.title : item.transport.title).foregroundStyle(
                        .secondary)
                    Button(L10n.text("Изменить", "Edit")) {
                        draft = item; draft.enabled = false; problem = nil
                    }
                    Button {
                        deck.integrations.save(item, remove: true); if item.id == draft.id { clear() }
                    } label: {
                        Image(systemName: "trash")
                    }.help(L10n.text("Удалить", "Delete"))
                }
                if let note = deck.integrations.notices[item.id] { Text(note).font(.caption) }
            }
            DisclosureGroup(L10n.text("Редактор действия", "Action Editor")) {
                VStack(alignment: .leading, spacing: 12) {
                    TextField(L10n.text("Название", "Name"), text: $draft.name)
                    Picker(L10n.text("Тип", "Type"), selection: $draft.style) {
                        ForEach(Accessory.Style.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    if draft.style == .slider {
                        HStack {
                            Text(L10n.text("От", "From"))
                            TextField(L10n.text("Мин.", "Min"), value: $draft.minValue, format: .number)
                            Text(L10n.text("До", "To"))
                            TextField(L10n.text("Макс.", "Max"), value: $draft.maxValue, format: .number)
                        }
                    }
                    if draft.style == .event {
                        Picker(L10n.text("Событие", "Trigger"), selection: $draft.event) {
                            ForEach(Accessory.Event.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    Picker(
                        L10n.text("Канал", "Method"),
                        selection: Binding(
                            get: { draft.transport },
                            set: { new in
                                draft.transport = new; draft.endpoint = ""; draft.readback = ""; draft.digest = ""
                            })
                    ) { ForEach(Accessory.Transport.allCases, id: \.self) { Text($0.title).tag($0) } }
                    endpoint
                    if draft.canRead {
                        Picker(L10n.text("Чтение", "Read Back"), selection: $draft.interval) {
                            Text(L10n.text("По кнопке", "On Demand")).tag(0)
                            ForEach([10, 30, 60, 300], id: \.self) {
                                Text(L10n.text("Каждые \($0) с", "Every \($0) Seconds")).tag($0)
                            }
                        }
                    }
                    Text(
                        L10n.text(
                            "После сохранения действие выключено. Проверьте адрес или код перед включением. Не вводите пароли или ключи доступа.",
                            "Saving an action turns it off. Check the URL or script before enabling one. Don’t include passwords or access keys."
                        )
                    ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(L10n.text("Сохранить", "Save")) {
                            do {
                                try draft.validate(); draft.enabled = false; deck.integrations.save(draft); clear()
                            } catch { problem = error.localizedDescription }
                        }.glassAction(prominent: true)
                        Button(L10n.text("Очистить", "Clear")) { clear() }.glassAction()
                        if let problem { Text(problem).foregroundStyle(.orange) }
                    }
                }.padding(.top, 10)
            }
        }
    }
    @ViewBuilder private var endpoint: some View {
        if draft.transport == .script {
            HStack {
                Button(L10n.text("Выбрать файл…", "Choose File…")) {
                    let dialog = NSOpenPanel()
                    dialog.canChooseDirectories = false
                    guard dialog.runModal() == .OK, let url = dialog.url else { return }
                    do {
                        draft.digest = try Accessory.loadScript(url).digest; draft.endpoint = url.path; problem = nil
                    } catch { problem = error.localizedDescription }
                }
                Text(draft.endpoint).lineLimit(1).truncationMode(.middle)
            }
            Text(
                L10n.text(
                    "Bash запускается с вашими правами. Аргументы по порядку — set или get, значение, ID экрана, название события. Чтение ожидает число в stdout.",
                    "Bash runs with your permissions. It receives the operation (set or get), value, display ID, and event name, in that order. For get, print a number to standard output."
                )
            ).fixedSize(horizontal: false, vertical: true)
            if draft.style == .slider || draft.style == .toggle {
                Toggle(
                    L10n.text("Поддерживает чтение", "Read values back"),
                    isOn: .init(get: { !draft.readback.isEmpty }, set: { draft.readback = $0 ? "get" : "" }))
            }
        } else {
            if draft.transport == .url {
                TextField(
                    L10n.text("URL для GET · http://host/set?level={value}", "GET URL · http://host/set?level={value}"),
                    text: $draft.endpoint)
                if draft.style == .slider || draft.style == .toggle {
                    TextField(
                        L10n.text("URL чтения числа, необязательно", "URL to read a number (optional)"),
                        text: $draft.readback)
                }
            } else {
                TextField(
                    L10n.text("Имя распределённого уведомления", "Distributed Notification Name"), text: $draft.endpoint
                )
                TextField(L10n.text("Текст", "Message"), text: $draft.payload)
            }
            Text(
                L10n.text(
                    "Вместо {value} подставится число, вместо {display} — ID дисплея.",
                    "LumaDeck replaces {value} with the number and {display} with the display ID.")
            ).font(.callout).foregroundStyle(
                .secondary)
        }
    }
    private func clear() { draft = Accessory(key: screen.key); problem = nil }
}
