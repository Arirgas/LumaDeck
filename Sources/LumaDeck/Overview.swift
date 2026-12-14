import SwiftUI
import DeckCore
import LightKit
import DeviceKit

struct Levels: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    var compact = false

    func control(
        _ title: String, _ symbol: String, _ color: Color, _ key: WritableKeyPath<LightSettings, Double>,
        range: ClosedRange<Double>, step: Double = 0.01
    ) -> some View {
        let binding = Binding(
            get: { deck.light.settings(screen.id)[keyPath: key] },
            set: { deck.adjust($0, key, screen) })
        let value = binding.wrappedValue
        let formatted = key == \.temperature ? "\(Int(value)) K" : "\(Int((value * 100).rounded())) %"
        return HStack(spacing: compact ? 9 : 12) {
            Image(systemName: symbol).frame(width: 19).foregroundStyle(color).font(.system(size: 15))
            if !compact { Text(title).frame(width: 114, alignment: .leading) }
            Slider(value: binding, in: range, step: step)
                .accessibilityLabel(title).accessibilityValue(formatted)
            Text(formatted).font(.system(size: 12, weight: .medium)).monospacedDigit()
                .frame(width: 57, alignment: .trailing)
        }.help(title)
    }

    var body: some View {
        let settings = deck.light.settings(screen.id)
        VStack(spacing: compact ? 10 : 14) {
            control(
                deck.light.hasHardware(screen.id) ? "Яркость" : "Яркость ПО", "sun.max.fill", .orange,
                \.brightness, range: 0...1)
            control("Затемнение", "moon.fill", .indigo, \.dimming, range: 0...0.9)
            control("Температура", "thermometer.medium", .pink, \.temperature, range: 2500...9000, step: 50)
            if let error = deck.light.notice(screen.id) {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if deck.light.supportsBoost(screen.id) {
                Divider()
                HStack {
                    Image(systemName: "sun.max.trianglebadge.exclamationmark").foregroundStyle(.orange).frame(width: 19)
                    Text("Усиление XDR").fontWeight(.medium)
                    Text(settings.boost > 1 ? String(format: "%.2f×", settings.boost) : "Эксперимент")
                        .foregroundStyle(.secondary).font(.caption)
                    Spacer()
                    Toggle(
                        "Усиление XDR",
                        isOn: .init(
                            get: { settings.boost > 1 },
                            set: { deck.adjust($0 ? 1.25 : 1, \.boost, screen) })
                    )
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .help("Включает усиление 1,25×. Повышает расход энергии и может изменить цвета HDR.")
                }
            }
        }
    }
}

struct ModeSelectors: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    var compact = false
    var body: some View {
        if let current = screen.current {
            VStack(spacing: compact ? 9 : 13) {
                HStack(spacing: 9) {
                    if !compact {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 19).foregroundStyle(
                            .secondary)
                    }
                    Text("Разрешение")
                    Spacer()
                    Star(screen: screen, size: current.size)
                    Menu {
                        let stars = screen.sizes.filter { deck.hasStar($0, for: screen) }
                        if !stars.isEmpty {
                            Section("Избранное") { ForEach(stars, id: \.self) { item($0, current) } }
                        }
                        Section("HiDPI") { ForEach(screen.sizes.filter(\.isHiDPI), id: \.self) { item($0, current) } }
                        Section("1×") { ForEach(screen.sizes.filter { !$0.isHiDPI }, id: \.self) { item($0, current) } }
                    } label: {
                        Text(current.size.detail)
                    }
                    .tint(nil).frame(width: compact ? 158 : 214, alignment: .trailing)
                }
                HStack(spacing: 9) {
                    if !compact { Image(systemName: "waveform.path.ecg").frame(width: 19).foregroundStyle(.secondary) }
                    Text(compact ? "Частота" : "Частота обновления")
                    Spacer()
                    Menu(current.frequency) {
                        ForEach(screen.variants(current.size)) { choice in
                            Button((choice == current ? "✓  " : "") + choice.frequency) {
                                deck.useMode(choice, screen: screen)
                            }
                        }
                    }.tint(nil).frame(width: compact ? 158 : 214, alignment: .trailing)
                }
            }
        }
    }

    private func item(_ size: PixelSize, _ current: Mode) -> some View {
        Button((size == current.size ? "✓  " : "") + size.detail) {
            if let choice = screen.mode(for: size) { deck.useMode(choice, screen: screen) }
        }
    }
}

struct Overview: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen

    var body: some View {
        ScreenHero(screen: screen)
        if !screen.builtin && !deck.studio.virtualDisplayIDs.contains(screen.id) {
            HStack(spacing: 10) {
                Button {
                    deck.page = .remote
                } label: {
                    Label("Пульт ТВ", systemImage: "tv")
                }.glassAction()
                Button {
                    deck.page = .sound
                } label: {
                    Label("Звук", systemImage: "speaker.wave.2")
                }.glassAction()
                Spacer()
                if screen.hdr >= 0 {
                    Toggle("HDR", isOn: .init(get: { screen.hdr == 1 }, set: { deck.changeHDR(screen, to: $0) }))
                        .toggleStyle(.switch)
                }
            }
        }
        Surface {
            HStack {
                Text("Свет и цвет").font(.headline)
                Spacer()
                Button("Сбросить эффекты") { deck.light.reset(screen.id) }.buttonStyle(.link)
                Button {
                    deck.page = .light
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.borderless).help("Все настройки изображения")
            }
            Levels(screen: screen)
        }
        Surface {
            HStack {
                Text("Режим экрана").font(.headline)
                Spacer()
                Button("Все режимы") { deck.page = .modes }.buttonStyle(.link)
                Button {
                    deck.page = .modes
                } label: {
                    Image(systemName: "chevron.right")
                }.buttonStyle(.borderless)
            }
            ModeSelectors(screen: screen)
        }
        AccessoryControls(screen: screen, hub: deck.integrations)
        ScreenExtras(screen: screen)
        if let name = screen.activePreset {
            HStack {
                Label(name, systemImage: "display").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Сменить пресет") { deck.page = .light }.buttonStyle(.link)
            }.padding(.horizontal, 4)
        }
    }
}

struct QuickPanel: View {
    @EnvironmentObject var deck: Deck
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("LumaDeck").font(.system(size: 16, weight: .semibold))
                Spacer()
                FloatingGroup {
                    HStack(spacing: 9) {
                        Button {
                            deck.open(.settings)
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .glassAction().help("Настройки")
                        Button {
                            deck.quit()
                        } label: {
                            Image(systemName: "power")
                        }
                        .glassAction().help("Завершить LumaDeck")
                    }
                }
            }.buttonStyle(.borderless).font(.system(size: 15)).tint(nil)
            Notice()
            if let screen = deck.current {
                HStack {
                    Image(systemName: screen.icon)
                    Menu(screen.name) {
                        ForEach(deck.screens) { item in Button(item.name) { deck.selected = item.id } }
                    }.menuStyle(.borderlessButton).tint(nil).lineLimit(1)
                    Spacer()
                    if !screen.builtin {
                        Button {
                            deck.open(.remote)
                        } label: {
                            Image(systemName: "tv")
                        }.help("Пульт ТВ").glassAction()
                        Button {
                            deck.open(.sound)
                        } label: {
                            Image(systemName: "speaker.wave.2")
                        }.help("Звук").glassAction()
                    }
                    if screen.current?.size.isHiDPI == true { Text("HiDPI").foregroundStyle(.secondary).font(.caption) }
                }
                if screen.active && screen.mirroredBy == 0 {
                    Levels(screen: screen, compact: true)
                    Divider()
                    ModeSelectors(screen: screen, compact: true)
                    FavoriteProfiles(screen: screen, compact: true)
                } else {
                    Button("Управление подключением") { deck.open(.layout) }
                }
            }
            QuickMixer(mixer: deck.mixer)
            if deck.studio.isStreaming {
                Divider()
                HStack {
                    Label("Идёт показ", systemImage: "pip").fontWeight(.medium)
                    Spacer()
                    Button("Остановить") { deck.studio.stopPreview() }.glassAction()
                }
            }
            Divider()
            HStack {
                Button("Открыть LumaDeck") { deck.open(.overview) }
                    .glassAction(prominent: true)
                Spacer()
                Menu("Профили") {
                    ForEach(deck.preferences.profiles) { profile in
                        Button(profile.name) { deck.apply(profile) }
                    }
                    Divider()
                    Button("Управлять…") { deck.open(.profiles) }
                }.tint(nil).fixedSize()
            }
        }.padding(17).frame(width: 344).background(DeckBackground().opacity(0.45)).tint(.lagoon).disabled(deck.locked)
    }
}

struct ColorControls: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    var body: some View {
        Surface {
            Text("Системный цвет").font(.headline)
            if let preset = screen.activePreset, !screen.presets.isEmpty {
                HStack {
                    Text("Пресет Apple")
                    Spacer()
                    Menu(preset) {
                        ForEach(screen.presets.keys.sorted(), id: \.self) { idx in
                            if let name = screen.presets[idx] {
                                Button((preset == name ? "✓  " : "") + name) { deck.changePreset(screen, index: idx) }
                            }
                        }
                    }.tint(nil).frame(width: 310)
                }
                Text("В эталонных режимах macOS может заблокировать яркость и другие регулировки.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("Профиль ICC")
                Spacer()
                Menu(
                    screen.customICC.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
                        ?? "Заводской · \(screen.colorName)"
                ) {
                    Button("Вернуть заводской") { deck.changeICC(screen, url: nil) }
                    Divider()
                    ForEach(deck.profiles) { file in
                        Button(file.title) { deck.changeICC(screen, url: file.url) }
                    }
                }.tint(nil).frame(width: 310)
            }
            FavoriteProfiles(screen: screen)
            if screen.hdr >= 0 {
                Toggle(
                    "Расширенный диапазон HDR",
                    isOn: .init(get: { screen.hdr == 1 }, set: { deck.changeHDR(screen, to: $0) })
                )
                .toggleStyle(.switch)
            }
        }
        LightView(
            controller: deck.light, displayID: screen.id,
            adjust: { value, path in
                deck.adjust(value, path, screen)
            }, adjustNits: { level in deck.adjustNits(level, screen) },
            changePreset: { deck.changePreset(screen, index: $0) },
            filterTargets: { deck.targets(screen, reportConflict: false).filter(\.isCurrent).map(\.id) })
    }
}

private struct QuickMixer: View {
    @ObservedObject var mixer: AudioMixer
    var body: some View {
        if mixer.isActive {
            Divider()
            HStack {
                Button {
                    mixer.toggleMute()
                } label: {
                    Image(systemName: mixer.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }.glassAction().help("Включить или выключить звук")
                Slider(value: $mixer.volume, in: 0...1, step: 0.01).accessibilityLabel("Программная громкость")
                Text("\(Int((mixer.volume*100).rounded())) %").monospacedDigit()
            }
        }
    }
}
