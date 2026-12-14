import SwiftUI
import DeckCore
import ServiceManagement

struct ProfilesView: View {
    @EnvironmentObject var deck: Deck
    @State private var name = ""
    @State private var deleting: SceneProfile?
    @State private var saveColor = false
    @State private var saveRotation = false
    var body: some View {
        Surface {
            Text("Сохранить текущие настройки").font(.headline)
            Text(
                "Профиль запомнит расположение, видеоповтор, разрешения, частоты, яркость и эффекты."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Сохранить HDR, пресеты Apple и профиль ICC", isOn: $saveColor)
            Toggle("Сохранить поворот экранов", isOn: $saveRotation)
            if saveColor || saveRotation {
                Text(
                    "Для расширенного профиля нужен тот же комплект дисплеев. Подтверждайте изменения по очереди. При отмене сохранятся принятые шаги, а оставшиеся не выполнятся."
                ).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                TextField("Название профиля", text: $name).textFieldStyle(.roundedBorder)
                    .onSubmit { save() }
                Button("Сохранить", action: save).glassAction(prominent: true)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        if !deck.preferences.profiles.isEmpty {
            Surface {
                Text("Мои профили").font(.headline)
                ForEach(deck.preferences.profiles) { profile in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.name).lineLimit(1).fontWeight(.medium)
                            if let items = profile.appearance {
                                Text(
                                    [
                                        items.values.contains { $0.icc != nil } ? "Цвет и HDR" : nil,
                                        items.values.contains { $0.rotation != nil } ? "Поворот" : nil,
                                    ].compactMap { $0 }.joined(separator: " · ")
                                ).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(
                                profile.date.formatted(date: .abbreviated, time: .shortened)
                                    + "  ·  Экраны  \(profile.map.count)"
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Только свет") { deck.applyLight(profile) }
                        Button("Применить") { deck.apply(profile) }
                        Button {
                            deleting = profile
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless).help("Удалить профиль")
                    }
                }
                Divider()
                Picker("При подключении экранов", selection: $deck.preferences.onConnection) {
                    Text("Не менять").tag(UUID?.none)
                    ForEach(deck.preferences.profiles) { profile in Text(profile.name).tag(Optional(profile.id)) }
                }
                if deck.preferences.onConnection != nil {
                    Toggle(
                        "Восстанавливать также расположение и режимы",
                        isOn: Binding(
                            get: { deck.preferences.includeLayoutOnConnection ?? false },
                            set: { deck.preferences.includeLayoutOnConnection = $0 })
                    )
                    .toggleStyle(.switch).controlSize(.small)
                }
                Text(
                    "Настройки применяются при совпадении комплекта экранов. Для изменения расположения и режимов потребуется подтверждение."
                )
                .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
            }.alert(
                "Удалить профиль?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { profile in
                Button("Отмена", role: .cancel) {}
                Button("Удалить", role: .destructive) {
                    if deck.preferences.onConnection == profile.id { deck.preferences.onConnection = nil }
                    deck.preferences.profiles.removeAll { $0.id == profile.id }
                    deck.removeReferences(to: profile.id)
                }
            } message: { profile in
                Text("Профиль «\(profile.name)» будет удалён с этого Mac.")
            }
        }
        Surface {
            Toggle("Синхронизация экранов", isOn: $deck.preferences.sync).toggleStyle(.switch).font(.headline)
            Toggle("Следовать за изменениями подсветки MacBook", isOn: deck.flag(\.followBuiltIn))
                .onChange(of: deck.preferences.followBuiltIn) { _, _ in deck.startFollowing() }
            Toggle("Сопоставлять яркость в нитах", isOn: deck.flag(\.syncNits))
            Toggle("Сопоставлять физический размер интерфейса", isOn: deck.flag(\.matchScale))
            Text(
                "Если дисплей не передаёт яркость в нитах, используются проценты. Масштаб подбирается по размеру экрана в миллиметрах."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Синхронизировать разрешение в точках", isOn: deck.flag(\.matchResolution))
            Toggle("Совпадение частоты при наличии режима", isOn: deck.flag(\.matchRate))
            MatchNow()
            ForEach(deck.available) { screen in
                Toggle(
                    screen.name,
                    isOn: .init(
                        get: { deck.preferences.group.contains(screen.key) },
                        set: { include in
                            if include {
                                deck.preferences.group.insert(screen.key)
                            } else {
                                deck.preferences.group.remove(screen.key)
                            }
                        }))
            }
        }
        GroupEditor()
    }

    private func save() { deck.save(name, color: saveColor, rotation: saveRotation); name = "" }
}

struct PreferencesView: View {
    @AppStorage("LumaDeck.Appearance") private var theme = "system"
    @EnvironmentObject var deck: Deck
    var body: some View {
        Surface {
            Text("Приложение").font(.headline)
            Toggle("Автономный режим", isOn: Binding(get: { deck.offline }, set: deck.setOffline))
                .toggleStyle(.switch).disabled(deck.forcedOffline)
            Text("Отключает сетевые пульты ТВ и Yamaha, внешние HTTP-запросы и запуск Bash. Локальные команды, уведомления, localhost, DDC и HDMI-CEC остаются доступны.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if deck.forcedOffline {
                Label("Включён при запуске с --offline. Для изменения перезапустите без этого флага.", systemImage: "lock")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text("Оформление")
                Spacer()
                Picker("Оформление", selection: $theme) {
                    Text("Как в macOS").tag("system")
                    Text("Светлое").tag("light")
                    Text("Тёмное").tag("dark")
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .onChange(of: theme) { _, _ in AppTheme.update() }
            }
            Toggle(
                "Запускать при входе в систему",
                isOn: .init(
                    get: { deck.loginStatus == .enabled },
                    set: { deck.setLogin($0) })
            ).toggleStyle(.switch)
            if deck.loginStatus == .requiresApproval {
                Button("Разрешить в системных настройках") { SMAppService.openSystemSettingsLoginItems() }
            }
            Divider()
            Toggle("Увеличить элементы управления", isOn: deck.flag(\.largeControls)).toggleStyle(.switch)
            Toggle("Показывать изменения в строке меню", isOn: deck.flag(\.menuFeedback)).toggleStyle(.switch)
            Toggle("Глобальные сочетания клавиш", isOn: $deck.preferences.shortcuts).toggleStyle(.switch)
                .onChange(of: deck.preferences.shortcuts) { _, _ in deck.registerKeys() }
            MediaKeySettings()
            KeyEditor()
        }
        PlaybackView()
        Surface {
            Toggle("Температура по расписанию", isOn: $deck.preferences.autoLight).font(.headline).toggleStyle(.switch)
            Text("На всех активных экранах. Ручные изменения действуют до следующего перехода.")
                .foregroundStyle(.secondary)
            period("День", $deck.preferences.dayStart, $deck.preferences.dayTemp)
            period("Вечер", $deck.preferences.eveningStart, $deck.preferences.eveningTemp)
            if deck.preferences.dayStart == deck.preferences.eveningStart {
                Text("Выберите разное время начала дня и вечера.").foregroundStyle(.orange)
            }
        }.onChange(of: deck.preferences.autoLight) { _, _ in deck.scheduleTemperature(force: true) }
            .onChange(of: deck.preferences.dayStart) { _, _ in deck.scheduleTemperature(force: true) }
            .onChange(of: deck.preferences.eveningStart) { _, _ in deck.scheduleTemperature(force: true) }
        Surface {
            HStack {
                Brand()
                Spacer()
                Text("0.5.0  ·  MIT").foregroundStyle(.secondary)
            }
            Text(
                "LumaDeck работает локально. Для трансляции требуется доступ к записи экрана. Виртуальные дисплеи, усиление XDR, DDC и часть режимов зависят от оборудования и версии macOS."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Дисплеи в macOS") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Button("Завершить LumaDeck") { deck.quit() }
            }
        }
    }
    private func period(_ title: String, _ hour: Binding<Int>, _ temp: Binding<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 55, alignment: .leading)
            Picker("С", selection: hour) {
                ForEach(0..<24, id: \.self) { i in Text(String(format: "%02d:00", i)).tag(i) }
            }.frame(width: 105)
            Slider(value: temp, in: 2500...9000, step: 100) { editing in
                if !editing { deck.scheduleTemperature(force: true) }
            }
            .accessibilityLabel("Температура · \(title)")
            Text("\(Int(temp.wrappedValue)) К").monospacedDigit().frame(width: 64)
        }
    }
}
