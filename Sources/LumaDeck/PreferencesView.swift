import LumaLanguage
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
            Text(L10n.text("Сохранить текущие настройки", "Save Current Settings")).font(.headline)
            Text(
                L10n.text(
                    "Профиль запомнит расположение, видеоповтор, разрешения, частоты, яркость и эффекты.",
                    "Profiles store display positions, mirroring, resolutions, refresh rates, brightness, and effects.")
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(
                L10n.text("Сохранить HDR, пресеты Apple и профиль ICC", "Include HDR, Apple presets, and ICC profiles"),
                isOn: $saveColor)
            Toggle(L10n.text("Сохранить поворот экранов", "Include display rotation"), isOn: $saveRotation)
            if saveColor || saveRotation {
                Text(
                    L10n.text(
                        "Для расширенного профиля нужен тот же комплект дисплеев. Подтверждайте изменения по очереди. При отмене сохранятся принятые шаги, а оставшиеся не выполнятся.",
                        "These options require the same set of displays. Confirm each change separately. Canceling stops the remaining steps and keeps changes you’ve already confirmed."
                    )
                ).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                TextField(L10n.text("Название профиля", "Profile Name"), text: $name).textFieldStyle(.roundedBorder)
                    .onSubmit { save() }
                Button(L10n.text("Сохранить", "Save"), action: save).glassAction(prominent: true)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        if !deck.preferences.profiles.isEmpty {
            Surface {
                Text(L10n.text("Мои профили", "My Profiles")).font(.headline)
                ForEach(deck.preferences.profiles) { profile in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.name).lineLimit(1).fontWeight(.medium)
                            if let items = profile.appearance {
                                Text(
                                    [
                                        items.values.contains { $0.icc != nil }
                                            ? L10n.text("Цвет и HDR", "Color and HDR") : nil,
                                        items.values.contains { $0.rotation != nil }
                                            ? L10n.text("Поворот", "Rotation") : nil,
                                    ].compactMap { $0 }.joined(separator: " · ")
                                ).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(
                                profile.date.formatted(
                                    .dateTime.year().month(.abbreviated).day().hour().minute().locale(
                                        Locale(identifier: L10n.language)))
                                    + L10n.text(
                                        "  ·  Экраны  \(profile.map.count)",
                                        "  ·  \(profile.map.count) \(profile.map.count == 1 ? "display" : "displays")")
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L10n.text("Только свет", "Brightness & Color Only")) { deck.applyLight(profile) }
                        Button(L10n.text("Применить", "Apply")) { deck.apply(profile) }
                        Button {
                            deleting = profile
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless).help(L10n.text("Удалить профиль", "Delete Profile"))
                    }
                }
                Divider()
                Picker(
                    L10n.text("При подключении экранов", "When Displays Connect"),
                    selection: $deck.preferences.onConnection
                ) {
                    Text(L10n.text("Не менять", "Keep Current Settings")).tag(UUID?.none)
                    ForEach(deck.preferences.profiles) { profile in Text(profile.name).tag(Optional(profile.id)) }
                }
                if deck.preferences.onConnection != nil {
                    Toggle(
                        L10n.text(
                            "Восстанавливать также расположение и режимы", "Also restore layout and display modes"),
                        isOn: Binding(
                            get: { deck.preferences.includeLayoutOnConnection ?? false },
                            set: { deck.preferences.includeLayoutOnConnection = $0 })
                    )
                    .toggleStyle(.switch).controlSize(.small)
                }
                Text(
                    L10n.text(
                        "Настройки применяются при совпадении комплекта экранов. Для изменения расположения и режимов потребуется подтверждение.",
                        "This profile applies when the same displays are connected. Layout and mode changes require confirmation."
                    )
                )
                .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
            }.alert(
                L10n.text("Удалить профиль?", "Delete profile?"),
                isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { profile in
                Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
                Button(L10n.text("Удалить", "Delete"), role: .destructive) {
                    if deck.preferences.onConnection == profile.id { deck.preferences.onConnection = nil }
                    deck.preferences.profiles.removeAll { $0.id == profile.id }
                    deck.removeReferences(to: profile.id)
                }
            } message: { profile in
                Text(
                    L10n.text(
                        "Профиль «\(profile.name)» будет удалён с этого Mac.",
                        "“\(profile.name)” will be removed from this Mac."))
            }
        }
        Surface {
            Toggle(L10n.text("Синхронизация экранов", "Sync Displays"), isOn: $deck.preferences.sync).toggleStyle(
                .switch
            ).font(.headline)
            Toggle(
                L10n.text("Следовать за изменениями подсветки MacBook", "Follow MacBook brightness changes"),
                isOn: deck.flag(\.followBuiltIn)
            )
            .onChange(of: deck.preferences.followBuiltIn) { _, _ in deck.startFollowing() }
            Toggle(L10n.text("Сопоставлять яркость в нитах", "Match brightness in nits"), isOn: deck.flag(\.syncNits))
            Toggle(
                L10n.text("Сопоставлять физический размер интерфейса", "Match the physical size of interface elements"),
                isOn: deck.flag(\.matchScale))
            Text(
                L10n.text(
                    "Если дисплей не передаёт яркость в нитах, используются проценты. Масштаб подбирается по размеру экрана в миллиметрах.",
                    "If a display doesn’t report nits, LumaDeck uses percentages. To match interface sizes, it uses the physical dimensions of each screen."
                )
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(
                L10n.text("Синхронизировать разрешение в точках", "Match resolution in points"),
                isOn: deck.flag(\.matchResolution))
            Toggle(
                L10n.text("Совпадение частоты при наличии режима", "Match refresh rates when available"),
                isOn: deck.flag(\.matchRate))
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

private struct LanguagePicker: View {
    private static let launchPreference = preference()
    private static func preference() -> String {
        guard let id = Bundle.main.bundleIdentifier,
            let values = UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String],
            let language = values.first
        else { return "system" }
        return L10n.resolve([language])
    }

    @State private var selection = preference()

    var body: some View {
        Picker(L10n.text("Язык", "Language"), selection: $selection) {
            Text(L10n.text("Как в macOS", "System Default")).tag("system")
            Text("English").tag("en")
            Text("Русский").tag("ru")
        }
        .fixedSize()
        .onChange(of: selection) { _, value in
            if value == "system" {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([value], forKey: "AppleLanguages")
            }
        }
        if selection != Self.launchPreference {
            Text(
                L10n.text(
                    "Чтобы сменить язык, завершите LumaDeck и откройте снова.",
                    "Quit and reopen LumaDeck to apply your language change.")
            )
            .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct PreferencesView: View {
    @AppStorage("LumaDeck.Appearance") private var theme = "system"
    @EnvironmentObject var deck: Deck
    var body: some View {
        Surface {
            Text(L10n.text("Приложение", "General")).font(.headline)
            LanguagePicker()
            Toggle(
                L10n.text("Автономный режим", "Offline Mode"),
                isOn: Binding(get: { deck.offline }, set: deck.setOffline)
            )
            .toggleStyle(.switch).disabled(deck.forcedOffline)
            Text(
                L10n.text(
                    "Отключает сетевые пульты ТВ и Yamaha, внешние HTTP-запросы и запуск Bash. Локальные команды, уведомления, localhost, DDC и HDMI-CEC остаются доступны.",
                    "Pauses network remotes, external HTTP requests, and Bash scripts. Local commands, notifications, localhost, DDC, and HDMI-CEC still work."
                )
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if deck.forcedOffline {
                Label(
                    L10n.text(
                        "Включён при запуске с --offline. Для изменения перезапустите без этого флага.",
                        "LumaDeck started with --offline. To change this setting, reopen it without that option."),
                    systemImage: "lock"
                )
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text(L10n.text("Оформление", "Appearance"))
                Spacer()
                Picker(L10n.text("Оформление", "Appearance"), selection: $theme) {
                    Text(L10n.text("Как в macOS", "System")).tag("system")
                    Text(L10n.text("Светлое", "Light")).tag("light")
                    Text(L10n.text("Тёмное", "Dark")).tag("dark")
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .onChange(of: theme) { _, _ in AppTheme.update() }
            }
            Toggle(
                L10n.text("Запускать при входе в систему", "Open at login"),
                isOn: .init(
                    get: { deck.loginStatus == .enabled },
                    set: { deck.setLogin($0) })
            ).toggleStyle(.switch)
            if deck.loginStatus == .requiresApproval {
                Button(L10n.text("Разрешить в системных настройках", "Allow in System Settings")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            Divider()
            Toggle(L10n.text("Увеличить элементы управления", "Use larger controls"), isOn: deck.flag(\.largeControls))
                .toggleStyle(.switch)
            Toggle(
                L10n.text("Показывать изменения в строке меню", "Show changes in the menu bar"),
                isOn: deck.flag(\.menuFeedback)
            ).toggleStyle(.switch)
            Toggle(
                L10n.text("Глобальные сочетания клавиш", "Global Keyboard Shortcuts"), isOn: $deck.preferences.shortcuts
            ).toggleStyle(.switch)
                .onChange(of: deck.preferences.shortcuts) { _, _ in deck.registerKeys() }
            MediaKeySettings()
            KeyEditor()
        }
        PlaybackView()
        Surface {
            Toggle(
                L10n.text("Температура по расписанию", "Color Temperature Schedule"), isOn: $deck.preferences.autoLight
            ).font(.headline).toggleStyle(.switch)
            Text(
                L10n.text(
                    "На всех активных экранах. Ручные изменения действуют до следующего перехода.",
                    "Applies to all active displays. Manual adjustments last until the next scheduled change.")
            )
            .foregroundStyle(.secondary)
            period(L10n.text("День", "Day"), $deck.preferences.dayStart, $deck.preferences.dayTemp)
            period(L10n.text("Вечер", "Evening"), $deck.preferences.eveningStart, $deck.preferences.eveningTemp)
            if deck.preferences.dayStart == deck.preferences.eveningStart {
                Text(
                    L10n.text(
                        "Выберите разное время начала дня и вечера.",
                        "Choose different start times for day and evening.")
                ).foregroundStyle(.orange)
            }
        }.onChange(of: deck.preferences.autoLight) { _, _ in deck.scheduleTemperature(force: true) }
            .onChange(of: deck.preferences.dayStart) { _, _ in deck.scheduleTemperature(force: true) }
            .onChange(of: deck.preferences.eveningStart) { _, _ in deck.scheduleTemperature(force: true) }
        Surface {
            HStack {
                Brand()
                Spacer()
                Text("0.6.0  ·  MIT").foregroundStyle(.secondary)
            }
            Text(
                L10n.text(
                    "LumaDeck работает локально. Для трансляции требуется доступ к записи экрана. Виртуальные дисплеи, усиление XDR, DDC и часть режимов зависят от оборудования и версии macOS.",
                    "LumaDeck runs locally on your Mac. Streaming requires Screen Recording access. Virtual displays, XDR boost, DDC, and some modes depend on your hardware and macOS version."
                )
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L10n.text("Дисплеи в macOS", "Open Displays Settings")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Button(L10n.text("Завершить LumaDeck", "Quit LumaDeck")) { deck.quit() }
            }
        }
    }
    private func period(_ title: String, _ hour: Binding<Int>, _ temp: Binding<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 55, alignment: .leading)
            Picker(L10n.text("С", "Starts at"), selection: hour) {
                ForEach(0..<24, id: \.self) { i in Text(String(format: "%02d:00", i)).tag(i) }
            }.frame(width: L10n.isEnglish ? 142 : 105)
            Slider(value: temp, in: 2500...9000, step: 100) { editing in
                if !editing { deck.scheduleTemperature(force: true) }
            }
            .accessibilityLabel(L10n.text("Температура · \(title)", "\(title) Temperature"))
            Text(L10n.text("\(Int(temp.wrappedValue)) К", "\(Int(temp.wrappedValue)) K")).monospacedDigit().frame(
                width: 64)
        }
    }
}
