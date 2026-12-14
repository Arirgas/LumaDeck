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
            notices[item.id] = "Недоступно в автономном режиме."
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
                self?.notices[item.id] = read ? "Значение прочитано" : "Команда отправлена"
                if !read { self?.deck?.logEvent("Интеграция · " + item.name) }
            } catch {
                if Task.isCancelled || (self?.deck?.offline == true && !item.localOnly(reading: read)) {
                    self?.notices[item.id] = "Запрос отменён."
                    return
                }
                self?.notices[item.id] = "Операция не выполнена"
                self?.deck?.logEvent("Сбой интеграции · " + item.name)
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
                Label("Мои регуляторы", systemImage: "slider.horizontal.3").font(.headline)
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
                    Button("Задать") {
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
                }.help("Прочитать значение").disabled(deck.offline && !item.localOnly(reading: true))
            }
            if hub.running.contains(item.id) { ProgressView().controlSize(.small) }
        }.disabled(hub.running.contains(item.id))
        if deck.offline && (!item.localOnly(reading: false) || (item.canRead && !item.localOnly(reading: true))) {
            Text("Автономный режим · внешние действия приостановлены").font(.caption).foregroundStyle(.secondary)
        } else if let note = hub.notices[item.id] { Text(note).font(.caption).foregroundStyle(.secondary) }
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
            Label("Интеграции · " + screen.name, systemImage: "switch.2").font(.headline)
            Text(
                "Регуляторы появляются в обзоре. События выполняют действие в фоне. Управление доступно только из приложения."
            ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if deck.offline {
                Label("Автономный режим. Внешние HTTP-запросы и Bash приостановлены. Их настройки сохраняются.",
                    systemImage: "network.slash").font(.callout).fixedSize(horizontal: false, vertical: true)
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
                    Text(item.style == .event ? item.event.rawValue : item.transport.rawValue).foregroundStyle(
                        .secondary)
                    Button("Изменить") {
                        draft = item; draft.enabled = false; problem = nil
                    }
                    Button {
                        deck.integrations.save(item, remove: true); if item.id == draft.id { clear() }
                    } label: {
                        Image(systemName: "trash")
                    }.help("Удалить")
                }
                if let note = deck.integrations.notices[item.id] { Text(note).font(.caption) }
            }
            DisclosureGroup("Редактор действия") {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Название", text: $draft.name)
                    Picker("Тип", selection: $draft.style) {
                        ForEach(Accessory.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    if draft.style == .slider {
                        HStack {
                            Text("От")
                            TextField("Мин.", value: $draft.minValue, format: .number)
                            Text("До")
                            TextField("Макс.", value: $draft.maxValue, format: .number)
                        }
                    }
                    if draft.style == .event {
                        Picker("Событие", selection: $draft.event) {
                            ForEach(Accessory.Event.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                    Picker(
                        "Канал",
                        selection: Binding(
                            get: { draft.transport },
                            set: { new in
                                draft.transport = new; draft.endpoint = ""; draft.readback = ""; draft.digest = ""
                            })
                    ) { ForEach(Accessory.Transport.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    endpoint
                    if draft.canRead {
                        Picker("Чтение", selection: $draft.interval) {
                            Text("По кнопке").tag(0)
                            ForEach([10, 30, 60, 300], id: \.self) { Text("Каждые \($0) с").tag($0) }
                        }
                    }
                    Text(
                        "После сохранения действие выключено. Проверьте адрес или код перед включением. Не вводите пароли или ключи доступа."
                    ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Сохранить") {
                            do {
                                try draft.validate(); draft.enabled = false; deck.integrations.save(draft); clear()
                            } catch { problem = error.localizedDescription }
                        }.glassAction(prominent: true)
                        Button("Очистить") { clear() }.glassAction()
                        if let problem { Text(problem).foregroundStyle(.orange) }
                    }
                }.padding(.top, 10)
            }
        }
    }
    @ViewBuilder private var endpoint: some View {
        if draft.transport == .script {
            HStack {
                Button("Выбрать файл…") {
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
                "Bash запускается с вашими правами. Аргументы по порядку — set или get, значение, ID экрана, название события. Чтение ожидает число в stdout."
            ).fixedSize(horizontal: false, vertical: true)
            if draft.style == .slider || draft.style == .toggle {
                Toggle(
                    "Поддерживает чтение",
                    isOn: .init(get: { !draft.readback.isEmpty }, set: { draft.readback = $0 ? "get" : "" }))
            }
        } else {
            if draft.transport == .url {
                TextField("URL для GET · http://host/set?level={value}", text: $draft.endpoint)
                if draft.style == .slider || draft.style == .toggle {
                    TextField("URL чтения числа, необязательно", text: $draft.readback)
                }
            } else {
                TextField("Имя распределённого уведомления", text: $draft.endpoint)
                TextField("Текст", text: $draft.payload)
            }
            Text("Вместо {value} подставится число, вместо {display} — ID дисплея.").font(.callout).foregroundStyle(
                .secondary)
        }
    }
    private func clear() { draft = Accessory(key: screen.key); problem = nil }
}
