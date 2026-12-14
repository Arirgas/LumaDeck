import LumaLanguage
import SwiftUI
import DeckCore
import StudioKit
import LightKit
import MonitorKit
import DeviceKit

struct Dashboard: View {
    @EnvironmentObject var deck: Deck

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: deck.preferences.largeControls == true ? 224 : 212)
                .floatingPane(radius: 23)
                .padding(.leading, 9).padding(.vertical, 9)
            VStack(spacing: 0) {
                HStack(spacing: 13) {
                    Text(deck.page.title).font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                    Spacer()
                    if deck.busy { ProgressView().controlSize(.small) }
                    FloatingGroup {
                        HStack(spacing: 10) {
                            if deck.page != .profiles && deck.page != .settings {
                                Button {
                                    deck.page = .profiles
                                } label: {
                                    Label(L10n.text("Сохранить профиль", "Save Profile"), systemImage: "plus").padding(
                                        .horizontal, 4)
                                }.glassAction()
                            }
                            Button {
                                deck.message = nil; deck.refresh()
                            } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 17, height: 17)
                            }.glassAction().tint(nil).help(L10n.text("Обновить список дисплеев", "Refresh Displays"))
                                .keyboardShortcut("r")
                        }.controlSize(.large)
                    }
                }.padding(.horizontal, 23).padding(.top, 18).padding(.bottom, 16)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Notice()
                        content
                    }.frame(maxWidth: 780, alignment: .leading)
                        .padding(.horizontal, 25).padding(.bottom, 24).padding(.top, 1)
                        .frame(maxWidth: .infinity)
                }.id(deck.page)
            }
        }.controlSize(deck.preferences.largeControls == true ? .large : .regular).background(DeckBackground()).frame(
            minWidth: 854, minHeight: 628
        ).disabled(deck.locked).tint(.lagoon)
    }

    @ViewBuilder private var content: some View {
        if deck.page == .settings {
            PreferencesView()
        } else if deck.page == .profiles {
            ProfilesView()
        } else if deck.page == .layout {
            LayoutView()
        } else if deck.page == .studio {
            StudioView(controller: deck.studio, displayID: deck.selected) { config in
                deck.create(config)
            }
        } else if deck.page == .automation {
            AutomationView()
        } else if deck.page == .remote {
            RemoteView(displayID: deck.selected, screenName: deck.current?.name ?? "")
        } else if deck.page == .sound {
            SystemAudioView()
            AudioMixerView(controller: deck.mixer)
        } else if let screen = deck.current {
            if deck.page == .monitor {
                if !screen.builtin { LinkDetails(displayID: screen.id).id(screen.id) }
                MonitorView(displayID: screen.id) { name, previous, level, limit in
                    deck.propagateHardware(from: screen, name: name, previous: previous, level: level, limit: limit)
                }
            } else if deck.page == .overrides {
                OverridesView(displayID: screen.id)
            } else if screen.active && screen.mirroredBy == 0 {
                switch deck.page {
                case .modes: ModeView(screen: screen).id(screen.key)
                case .light: ColorControls(screen: screen)
                default: Overview(screen: screen)
                }
            } else {
                Surface {
                    Text(screen.name).font(.headline)
                    Text(
                        screen.mirroredBy != 0
                            ? L10n.text(
                                "Экран повторяет изображение другого дисплея.",
                                "This display is mirroring another display.")
                            : L10n.text("Этот экран отключён.", "This display is disconnected.")
                    )
                    Button(L10n.text("Перейти к расстановке", "Open Arrangement")) { deck.page = .layout }
                }
            }
        } else {
            ContentUnavailableView(
                L10n.text("Нет подключённых дисплеев", "No Displays Connected"),
                systemImage: "display.trianglebadge.exclamationmark")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            Brand().padding(.leading, 4).padding(.bottom, 10)
            heading(L10n.text("Дисплеи", "Displays"))
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(deck.screens) { screen in
                        Button {
                            deck.selected = screen.id
                            if [.layout, .profiles, .settings].contains(deck.page) { deck.page = .overview }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: screen.icon).font(.system(size: 17)).frame(width: 23)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(screen.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    Text(screen.inUse ? screen.symbol : L10n.text("Отключён", "Disconnected"))
                                        .foregroundStyle(.secondary).font(
                                            .caption)
                                }
                                Spacer(minLength: 0)
                                if screen.id == deck.selected {
                                    Circle().fill(Color.lagoon).frame(width: 6, height: 6)
                                }
                            }.padding(9).contentShape(Rectangle())
                                .background(
                                    .primary.opacity(screen.id == deck.selected ? 0.065 : 0),
                                    in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: min(96, CGFloat(deck.screens.count) * 54))
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    heading(L10n.text("Управление", "Controls")).padding(.top, 6)
                    ForEach([Page.overview, .modes, .light, .monitor, .sound, .remote]) { nav($0) }
                    heading(L10n.text("Инструменты", "Tools")).padding(.top, 8)
                    ForEach([Page.layout, .studio, .profiles, .overrides, .automation]) { nav($0) }
                }
            }.scrollIndicators(.automatic)
            Divider().padding(.bottom, 6)
            nav(.settings)
        }.padding(.horizontal, 12).padding(.top, 32).padding(.bottom, 13)
    }
    private func heading(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1).foregroundStyle(.secondary)
            .padding(.horizontal, 9).padding(.bottom, 5)
    }
    private func nav(_ page: Page) -> some View {
        let active = deck.page == page
        return Button {
            if page == .remote, deck.current?.builtin == true {
                let external = deck.available.filter { !$0.builtin && !deck.studio.virtualDisplayIDs.contains($0.id) }
                if external.count == 1 { deck.selected = external[0].id }
            }
            deck.page = page
        } label: {
            HStack(spacing: 10) {
                Image(systemName: page.icon).frame(width: 21).font(.system(size: 14))
                Text(page.title).fontWeight(active ? .semibold : .regular)
                Spacer()
                if page == .studio && deck.studio.isStreaming { Circle().fill(.red).frame(width: 7, height: 7) }
            }.foregroundStyle(active ? Color.white : Color.primary)
                .padding(.horizontal, 10).frame(height: deck.preferences.largeControls == true ? 40 : 28).contentShape(
                    Rectangle()
                )
                .background(active ? Color.lagoon : .clear, in: Capsule())
        }.buttonStyle(.plain)
    }
}

struct Confirmation: View {
    @EnvironmentObject var deck: Deck
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "display").font(.system(size: 31)).foregroundStyle(Color.lagoon)
            Text(L10n.text("Оставить изменения?", "Keep these changes?")).font(.title3.bold())
            if let label = deck.sceneLabel {
                Text(label).font(.headline).lineLimit(2)
                Text(
                    L10n.text(
                        "Отмена остановит профиль. Принятые шаги сохранятся.",
                        "Reverting stops the profile. Changes you’ve already confirmed will stay in effect.")
                ).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            Text(
                L10n.text(
                    "Возврат к предыдущим настройкам через \(deck.remaining) с",
                    "Reverting in \(deck.remaining) \(deck.remaining == 1 ? "second" : "seconds")")
            )
            .monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button(L10n.text("Вернуть", "Revert")) { deck.finish(false) }.keyboardShortcut(.cancelAction)
                Button(L10n.text("Оставить", "Keep Changes")) { deck.finish(true) }.keyboardShortcut(.defaultAction)
                    .glassAction(prominent: true)
            }.controlSize(.large)
        }.padding(24).frame(width: 395).tint(.lagoon)
    }
}
