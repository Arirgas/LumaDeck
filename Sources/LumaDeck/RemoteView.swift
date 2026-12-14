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
                            Label("Открепить", systemImage: "macwindow.on.rectangle")
                        }.glassAction().help("Открепить пульт поверх окон")
                    }
                    Button("Звук") {
                        deck.selected = screen.id; deck.open(.sound)
                    }.glassAction().tint(nil)
                }
                Text("Буфер изображения  \(mode.size.pixels)  ·  \(mode.frequency)").monospacedDigit()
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
                    Button("Все режимы") {
                        deck.selected = screen.id; deck.open(.modes)
                    }.buttonStyle(.link)
                }
            }
        }
        Picker("Подключение", selection: $network) {
            Text("HDMI-CEC").tag(false)
            Text("Локальная сеть").tag(true)
        }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
        if network {
            if deck.offline {
                Surface {
                    Label("Автономный режим", systemImage: "network.slash").font(.headline)
                    Text("Сетевые пульты ТВ и Yamaha MusicCast отключены. Управление по HDMI-CEC доступно.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Настройки") { deck.open(.settings) }.glassAction()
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
                Label("Связь с телевизором", systemImage: "cable.connector").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if external {
                    Button(ready ? "Проверить ответ ТВ" : "Проверить порт") { run(ready ? .check : nil) }.disabled(busy)
                }
            }
            if external {
                Text(status).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            } else {
                Text("Для управления по HDMI выберите внешний экран.").foregroundStyle(.secondary)
                ForEach(deck.screens.filter { !$0.builtin && !deck.studio.virtualDisplayIDs.contains($0.id) }) { item in
                    Button(item.name) { deck.selected = item.id }
                }
            }
            if !ready {
                HStack {
                    Button("Настроить сетевой пульт") { network = true }.glassAction(prominent: true)
                    Button("Программный звук") { deck.open(.sound) }.glassAction().tint(nil)
                    Spacer()
                    if !deck.offline {
                        Link("Поддержка CEC", destination: URL(string: "https://support.apple.com/en-gb/108928")!)
                    }
                }
            }
        }
        .task(id: displayID) { if external { await transmit(nil) } }
        if ready {
            Surface {
                HStack {
                    Label("Пульт", systemImage: "appletvremote.gen3").font(.headline)
                    Spacer()
                    Toggle("Звук через ресивер", isOn: $receiver).toggleStyle(.switch)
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
                "Передать команду телевизору?",
                isPresented: .init(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
            ) { command in
                Button("Отмена", role: .cancel) {}
                Button(command.title, role: .destructive) { run(command) }
            } message: { _ in
                Text("Изображение и звук с Mac могут пропасть.")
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
    private func state(_ value: Bool?) -> String { value.map { $0 ? "Да" : "Нет" } ?? "—" }
    var body: some View {
        Surface {
            DisclosureGroup("Диагностика линии · DPCD", isExpanded: $open) {
                VStack(alignment: .leading, spacing: 9) {
                    if let report {
                        LabeledContent("Версия DPCD", value: report.revision ?? "—")
                        LabeledContent("Линии", value: report.lanes.map { String($0) } ?? "—")
                        LabeledContent("Скорость на линию", value: report.gigabitsPerLane.map { "\($0) Гбит/с" } ?? "—")
                        LabeledContent(
                            "Поддержка DSC / задействовано",
                            value: state(report.dscSupported) + " / " + state(report.dscEnabled))
                        LabeledContent(
                            "Поддержка HDMI-CEC / включено",
                            value: state(report.cecSupported) + " / " + state(report.cecEnabled))
                        LabeledContent("Адрес CEC проигрывателя", value: report.cecAddress.map { String($0) } ?? "—")
                        Text(
                            "Показан участок DisplayPort до приёмника или преобразователя HDMI. Последнее устройство в цепочке может использовать другую скорость."
                        ).font(.caption).foregroundStyle(.secondary)
                        Button("Скопировать JSON") {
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
                        ).accessibilityLabel("Яркость")
                        Text("\(Int((deck.light.brightness(displayID)*100).rounded())) %").monospacedDigit().frame(
                            width: 48)
                    }.padding(14).floatingPane(radius: 18)
                    RemoteView(displayID: displayID, screenName: s.name, floating: true)
                } else {
                    ContentUnavailableView(
                        "Экран отключён", systemImage: "tv.slash",
                        description: Text("После подключения заново откройте пульт."))
                }
            }.padding(14).disabled(deck.locked)
        }.background(DeckBackground()).tint(.lagoon)
    }
}
