import LumaLanguage
import SwiftUI
import DeviceKit
import DeckCore

struct RemoteView: View {
    @EnvironmentObject var deck: Deck
    let displayID: UInt32
    let screenName: String
    var floating = false
    @State private var network = false
    var body: some View {
        if let screen = deck.available.first(where: { $0.id == displayID }), !screen.builtin, let mode = screen.current,
            screen.mirroredBy == 0
        {
            Surface {
                HStack {
                    Label(screenName, systemImage: "tv").font(.headline)
                    Spacer()
                    Text(mode.size.detail).foregroundStyle(.secondary)
                    if !floating {
                        Button {
                            deck.showRemote(screen)
                        } label: {
                            Label(L10n.text("Открепить", "Pop Out"), systemImage: "macwindow.on.rectangle")
                        }.glassAction().help(
                            L10n.text("Открепить пульт поверх окон", "Keep the remote above other windows"))
                    }
                    Button(L10n.text("Звук", "Audio")) {
                        deck.selected = screen.id; deck.open(.sound)
                    }.glassAction().tint(nil)
                }
                Text(
                    L10n.text(
                        "Буфер изображения  \(mode.size.pixels)  ·  \(mode.frequency)",
                        "Render size  \(mode.size.pixels)  ·  \(mode.frequency)")
                ).monospacedDigit()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 70))]) {
                    ForEach(screen.variants(mode.size)) { item in
                        Button {
                            deck.useMode(item, screen: screen)
                        } label: {
                            HStack(spacing: 2) {
                                if mode == item {
                                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(Color.lagoon)
                                }
                                Text(item.frequency).lineLimit(1).minimumScaleFactor(0.8)
                            }.frame(maxWidth: .infinity)
                        }.glassAction(prominent: mode == item).tint(mode == item ? Color.lagoon : nil)
                    }
                }
                HStack {
                    if screen.hdr >= 0 {
                        Toggle("HDR", isOn: .init(get: { screen.hdr == 1 }, set: { deck.changeHDR(screen, to: $0) }))
                            .toggleStyle(.switch)
                    }
                    Spacer()
                    Button(L10n.text("Все режимы", "All Modes")) {
                        deck.selected = screen.id; deck.open(.modes)
                    }.buttonStyle(.link)
                }
            }
        }
        Picker(L10n.text("Подключение", "Connection"), selection: $network) {
            Text("HDMI-CEC").tag(false)
            Text(L10n.text("Локальная сеть", "Local Network")).tag(true)
        }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
        if network {
            if deck.offline {
                Surface {
                    Label(L10n.text("Автономный режим", "Offline Mode"), systemImage: "network.slash").font(.headline)
                    Text(
                        L10n.text(
                            "Сетевые пульты ТВ и Yamaha MusicCast отключены. Управление по HDMI-CEC доступно.",
                            "Network remotes for TVs and Yamaha MusicCast are off. You can still use HDMI-CEC on supported devices."
                        )
                    )
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(L10n.text("Настройки", "Settings")) { deck.open(.settings) }.glassAction()
                }
            } else {
                NetworkRemoteView(access: deck.access)
            }
        } else {
            CECPad(displayID: displayID, network: $network).id(displayID)
        }
    }
}

private struct CECPad: View {
    @EnvironmentObject var deck: Deck
    let displayID: UInt32
    @Binding var network: Bool
    @State private var ready = false
    @State private var busy = false
    @State private var receiver = false
    @State private var status = ""
    @State private var pending: RemoteButton?
    private var external: Bool {
        deck.screens.first(where: { $0.id == displayID })?.builtin == false
            && !deck.studio.virtualDisplayIDs.contains(displayID)
    }
    var body: some View {
        Surface {
            HStack {
                Label(L10n.text("Связь с телевизором", "TV Connection"), systemImage: "cable.connector").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if external {
                    Button(
                        ready
                            ? L10n.text("Проверить ответ ТВ", "Check TV Response")
                            : L10n.text("Проверить порт", "Check Port")
                    ) { run(ready ? .check : nil) }.disabled(busy)
                }
            }
            if external {
                Text(status).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            } else {
                Text(
                    L10n.text(
                        "Для управления по HDMI выберите внешний экран.",
                        "Select an external display to use HDMI controls.")
                ).foregroundStyle(.secondary)
                ForEach(deck.screens.filter { !$0.builtin && !deck.studio.virtualDisplayIDs.contains($0.id) }) { item in
                    Button(item.name) { deck.selected = item.id }
                }
            }
            if !ready {
                HStack {
                    Button(L10n.text("Настроить сетевой пульт", "Set Up Network Remote")) { network = true }
                        .glassAction(prominent: true)
                    Button(L10n.text("Программная громкость", "Software Volume")) { deck.open(.sound) }.glassAction()
                        .tint(nil)
                    Spacer()
                    if !deck.offline {
                        Link(
                            L10n.text("Поддержка CEC", "HDMI-CEC Support"),
                            destination: URL(string: "https://support.apple.com/en-gb/108928")!)
                    }
                }
            }
        }
        .task(id: displayID) { if external { await transmit(nil) } }
        if ready {
            Surface {
                HStack {
                    Label(L10n.text("Пульт", "Remote"), systemImage: "appletvremote.gen3").font(.headline)
                    Spacer()
                    Toggle(L10n.text("Управлять громкостью ресивера", "Control receiver volume"), isOn: $receiver)
                        .toggleStyle(.switch)
                }
                FloatingGroup {
                    VStack(spacing: 10) {
                        row([.quieter, .mute, .louder])
                        Divider()
                        row([.back, .up, .menu])
                        row([.left, .enter, .right])
                        row([.play, .down, .pause])
                        Divider()
                        row([.hdmi1, .hdmi2, .hdmi3, .hdmi4])
                        row([.wake, .source, .standby])
                    }
                }.disabled(busy)
            }.alert(
                L10n.text("Передать команду телевизору?", "Send this command to the TV?"),
                isPresented: .init(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
            ) { command in
                Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
                Button(command.title, role: .destructive) { run(command) }
            } message: { _ in
                Text(
                    L10n.text(
                        "Изображение и звук с Mac могут пропасть.", "You may lose picture and sound from your Mac."))
            }
        }
    }
    private func row(_ commands: [RemoteButton]) -> some View {
        HStack(spacing: 10) {
            ForEach(commands) { command in
                Button {
                    if command.confirm || command == .source { pending = command } else { run(command) }
                } label: {
                    Text(command.title).frame(maxWidth: .infinity).padding(.vertical, 4)
                }.glassAction(prominent: command == .enter).tint(command == .enter ? Color.lagoon : nil)
            }
        }
    }
    private func run(_ button: RemoteButton?) { Task { await transmit(button) } }
    private func transmit(_ button: RemoteButton?) async {
        guard !busy, deck.screens.first(where: { $0.id == displayID })?.isCurrent == true else { return }
        busy = true
        defer { busy = false }
        do {
            status = try await CEC.send(button, to: displayID, receiver: receiver)
            ready = true
        } catch { status = error.localizedDescription; if button == nil { ready = false } }
    }
}

struct LinkDetails: View {
    let displayID: UInt32
    @State private var report: LinkStatus?
    @State private var error: String?
    @State private var open = false
    private func state(_ value: Bool?) -> String {
        value.map { $0 ? L10n.text("Да", "Yes") : L10n.text("Нет", "No") } ?? "—"
    }
    var body: some View {
        Surface {
            DisclosureGroup(L10n.text("Диагностика линии · DPCD", "DisplayPort Link Details (DPCD)"), isExpanded: $open)
            {
                VStack(alignment: .leading, spacing: 9) {
                    if let report {
                        LabeledContent(L10n.text("Версия DPCD", "DPCD Version"), value: report.revision ?? "—")
                        LabeledContent(L10n.text("Линии", "Lanes"), value: report.lanes.map { String($0) } ?? "—")
                        LabeledContent(
                            L10n.text("Скорость на линию", "Link Rate per Lane"),
                            value: report.gigabitsPerLane.map { L10n.text("\($0) Гбит/с", "\($0) Gbps") } ?? "—")
                        LabeledContent(
                            L10n.text("Поддержка DSC / задействовано", "DSC Supported / Active"),
                            value: state(report.dscSupported) + " / " + state(report.dscEnabled))
                        LabeledContent(
                            L10n.text("Поддержка HDMI-CEC / включено", "HDMI-CEC Supported / Enabled"),
                            value: state(report.cecSupported) + " / " + state(report.cecEnabled))
                        LabeledContent(
                            L10n.text("Адрес CEC проигрывателя", "CEC Playback Device Address"),
                            value: report.cecAddress.map { String($0) } ?? "—")
                        Text(
                            L10n.text(
                                "Показан участок DisplayPort до приёмника или преобразователя HDMI. Последнее устройство в цепочке может использовать другую скорость.",
                                "These values describe the DisplayPort link to the receiver or HDMI adapter. The final connection may run at a different speed."
                            )
                        ).font(.caption).foregroundStyle(.secondary)
                        Button(L10n.text("Скопировать JSON", "Copy JSON")) {
                            if let data = try? JSONEncoder().encode(report) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
                            }
                        }
                    } else if let error {
                        Text(error).foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }.padding(.top, 10)
            }
        }.task(id: open) {
            guard open else { return }
            do { report = try await CEC.link(displayID) } catch { self.error = error.localizedDescription }
        }
    }
}

struct PinnedRemote: View {
    @EnvironmentObject var deck: Deck
    let displayID: UInt32
    let key: String
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let s = deck.available.first(where: { $0.key == key && $0.id == displayID }) {
                    HStack {
                        Image(systemName: "sun.min.fill")
                        Slider(
                            value: Binding(
                                get: { deck.light.brightness(displayID) }, set: { deck.adjust($0, \.brightness, s) }),
                            in: 0.01...1
                        ).accessibilityLabel(L10n.text("Яркость", "Brightness"))
                        Text(
                            L10n.text(
                                "\(Int((deck.light.brightness(displayID)*100).rounded())) %",
                                "\(Int((deck.light.brightness(displayID)*100).rounded()))%")
                        ).monospacedDigit().frame(
                            width: 48)
                    }.padding(14).floatingPane(radius: 18)
                    RemoteView(displayID: displayID, screenName: s.name, floating: true)
                } else {
                    ContentUnavailableView(
                        L10n.text("Экран отключён", "Display Disconnected"), systemImage: "tv.slash",
                        description: Text(
                            L10n.text(
                                "После подключения заново откройте пульт.",
                                "Reopen the remote after reconnecting the display.")))
                }
            }.padding(14).disabled(deck.locked)
        }.background(DeckBackground()).tint(.lagoon)
    }
}
