import AppKit
import QuartzCore
import SwiftUI
import DeckCore

struct ScreenPolicy: Codable, Equatable {
    var awake = false
    var roundness = 0
    var hideNotch = false
    var pinRefresh = false
    var protectRotation: Int?
    var size: PixelSize?
    var rate: Int?
    var hdr: Int?
    var preset: String?
    var profile: String?
    var mirror: String?
    var protected: Bool {
        protectRotation != nil || size != nil || rate != nil || hdr != nil || preset != nil || profile != nil
            || mirror != nil
    }
    mutating func clearGuards() {
        protectRotation = nil; size = nil; rate = nil; hdr = nil; preset = nil; profile = nil; mirror = nil
    }
    var favoriteICC: [String] = []
}
@MainActor private final class TrimPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    init(_ frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        setAccessibilityElement(false)
    }
}
@MainActor private final class EdgeMask: NSView {
    var curve: CGFloat = 0
    var top: CGFloat = 0
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0), xRadius: curve, yRadius: curve))
        path.windingRule = .evenOdd
        NSColor.black.setFill()
        if curve > 0 { path.fill() }
        if top > 0 { NSRect(x: 0, y: bounds.height - top, width: bounds.width, height: top).fill() }
    }
}
@MainActor private final class RateDriver: NSObject {
    let area: NSRect
    let panel: TrimPanel
    var link: CADisplayLink?
    private var phase = false
    init(_ screen: NSScreen) {
        area = screen.frame
        panel = TrimPanel(.init(x: area.minX + 12, y: area.minY + 12, width: 1, height: 1))
        super.init()
        let display = screen.displayLink(target: self, selector: #selector(tick))
        let maxFPS = Float(screen.maximumFramesPerSecond)
        guard maxFPS > 0 else { return }
        display.preferredFrameRateRange = CAFrameRateRange(minimum: maxFPS, maximum: maxFPS, preferred: maxFPS)
        panel.alphaValue = 0.01
        panel.orderFrontRegardless()
        display.add(to: .main, forMode: .common)
        link = display
    }
    @objc private func tick() {
        phase.toggle()
        panel.backgroundColor = phase ? .black : .white
    }
    func stop() { link?.invalidate(); link = nil; panel.orderOut(nil) }
}

@MainActor final class ScreenTools {
    let idle = IdleGuard()
    private var masks = [UInt32: TrimPanel]()
    private var drivers = [UInt32: RateDriver]()
    private var timed: Timer?
    private(set) var until: Date?
    func prevent(for minutes: Int, deck: Deck) {
        timed?.invalidate()
        until = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
        if let until {
            timed = Timer(fire: until, interval: 0, repeats: false) { [weak deck] _ in
                Task { @MainActor in
                    deck?.tools.until = nil; deck?.syncTools()
                }
            }
            if let timed { RunLoop.main.add(timed, forMode: .common) }
        }
        deck.syncTools()
    }
    func apply(_ screens: [Screen], _ settings: Preferences) throws {
        let selected = Set(screens.map(\.id))
        for id in Set(drivers.keys).subtracting(selected) { drivers.removeValue(forKey: id)?.stop() }
        for id in Set(masks.keys).subtracting(selected) { masks.removeValue(forKey: id)?.orderOut(nil) }
        var awake = settings.keepAwake == true || (until ?? .distantPast) > Date()
        for screen in screens {
            let item = settings.displayOptions?[screen.key] ?? ScreenPolicy()
            awake = awake || item.awake
            guard
                let native = NSScreen.screens.first(where: {
                    $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 == screen.id
                })
            else { continue }
            let notch = item.hideNotch ? native.safeAreaInsets.top : 0
            if item.roundness > 0 || notch > 0 {
                let panel = masks[screen.id] ?? TrimPanel(native.frame)
                if panel.frame != native.frame { panel.setFrame(native.frame, display: true) }
                let view = EdgeMask(frame: .init(origin: .zero, size: native.frame.size))
                view.curve = CGFloat(min(65, max(0, item.roundness)))
                view.top = notch
                panel.level = NSWindow.Level(
                    rawValue: notch > 0 ? NSWindow.Level.mainMenu.rawValue - 1 : NSWindow.Level.screenSaver.rawValue - 2
                )
                panel.contentView = view
                panel.orderFrontRegardless()
                masks[screen.id] = panel
            } else {
                masks.removeValue(forKey: screen.id)?.orderOut(nil)
            }
            if item.pinRefresh && native.maximumRefreshInterval > native.minimumRefreshInterval + 0.001 {
                if drivers[screen.id]?.area != native.frame {
                    drivers.removeValue(forKey: screen.id)?.stop()
                    drivers[screen.id] = RateDriver(native)
                }
            } else {
                drivers.removeValue(forKey: screen.id)?.stop()
            }
        }
        try idle.set(awake)
    }
    func stop() {
        timed?.invalidate()
        try? idle.set(false)
        for driver in drivers.values { driver.stop() }
        for mask in masks.values { mask.orderOut(nil) }
        masks.removeAll(); drivers.removeAll()
    }
}

extension Deck {
    func option<T>(_ screen: Screen, _ path: WritableKeyPath<ScreenPolicy, T>) -> Binding<T> {
        Binding(
            get: { (self.preferences.displayOptions?[screen.key] ?? ScreenPolicy())[keyPath: path] },
            set: { new in
                var settings = self.preferences.displayOptions ?? [:]
                settings[screen.key, default: ScreenPolicy()][keyPath: path] = new
                self.preferences.displayOptions = settings
                self.syncTools()
            })
    }
    func syncTools() {
        do { try tools.apply(available, preferences) } catch { message = error.localizedDescription }
        objectWillChange.send()
    }
}

struct PlaybackView: View {
    @EnvironmentObject var deck: Deck
    var body: some View {
        Surface {
            HStack {
                Label("Сон дисплеев", systemImage: "moon.zzz").font(.headline)
                Spacer()
                Text(deck.tools.idle.held ? "Автосон приостановлен" : "По настройкам Mac").foregroundStyle(.secondary)
            }
            Toggle("Не давать дисплеям засыпать, пока запущен LumaDeck", isOn: deck.flag(\.keepAwake))
                .onChange(of: deck.preferences.keepAwake) { _, _ in deck.syncTools() }
            ForEach(deck.available) { s in Toggle("При подключении · " + s.name, isOn: deck.option(s, \.awake)) }
            HStack {
                if let until = deck.tools.until {
                    Text("Таймер до " + until.formatted(date: .omitted, time: .shortened))
                    Button("Снять таймер") { deck.tools.prevent(for: 0, deck: deck) }
                } else {
                    Text("Временно отключить автосон")
                }
                Spacer()
                Menu("На время…") {
                    ForEach([15, 30, 60, 120, 240], id: \.self) { m in
                        Button("\(m) мин") { deck.tools.prevent(for: m, deck: deck) }
                    }
                }.fixedSize()
            }
            Text(
                "При бездействии экраны остаются включёнными. Закрытие крышки и команда сна в меню Apple продолжают работать."
            ).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ScreenExtras: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    var body: some View {
        if let native = NSScreen.screens.first(where: {
            $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 == screen.id
        }) {
            Surface {
                Label("Параметры дисплея", systemImage: "display").font(.headline)
                if native.maximumRefreshInterval > native.minimumRefreshInterval + 0.001 {
                    Toggle("Запрашивать максимум переменной частоты", isOn: deck.option(screen, \.pinRefresh))
                        .toggleStyle(.switch)
                    Text(
                        "На этом дисплее до \(native.maximumFramesPerSecond) Гц. LumaDeck поддерживает анимацию в одной точке экрана. Частоту выбирает macOS, расход энергии может возрасти."
                    ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Скругление углов")
                    let v = deck.option(screen, \.roundness)
                    Slider(
                        value: .init(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0) }), in: 0...64,
                        step: 1
                    ).accessibilityLabel("Радиус")
                    Text("\(v.wrappedValue) пт").monospacedDigit().frame(width: 55)
                    Button("Сбросить") { v.wrappedValue = 0 }.buttonStyle(.link)
                }
                if native.safeAreaInsets.top > 0 {
                    Toggle("Скрывать вырез чёрной полосой", isOn: deck.option(screen, \.hideNotch))
                    Text("Чёрный фон размещается под строкой меню. Вид зависит от оформления macOS.").font(.caption)
                        .foregroundStyle(.secondary)
                }
                DisplayGuards(screen: screen)
            }
        }
    }
}

struct MatchNow: View {
    @EnvironmentObject var deck: Deck
    var body: some View {
        Menu("Сопоставить дисплеи по образцу…") {
            ForEach(deck.available) { s in
                Button(s.name) { if let mode = s.current { deck.useMode(mode, screen: s, forceScale: true) } }.disabled(
                    deck.targets(s, reportConflict: false).count < 2)
            }
        }.fixedSize()
        Text(
            "Выберите образец из активной группы. Приоритет у разрешения, затем у физического масштаба. При синхронизации частот дисплеи без точного совпадения сохранят свой режим."
        ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
struct FavoriteProfiles: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    var compact = false
    var body: some View {
        let binding = deck.option(screen, \.favoriteICC)
        let stars = binding.wrappedValue
        if !compact || !stars.isEmpty {
            HStack {
                Menu {
                    ForEach(stars, id: \.self) { path in
                        if let file = deck.profiles.first(where: { $0.id == path }) {
                            Button(file.title) { deck.changeICC(screen, url: file.url) }
                        } else {
                            Button("Файл недоступен") {}.disabled(true)
                        }
                    }
                    if !compact {
                        Divider()
                        Menu("Добавить в избранное") {
                            ForEach(deck.profiles.filter { !stars.contains($0.id) }) { file in
                                Button(file.title) { binding.wrappedValue = stars + [file.id] }
                            }
                        }.disabled(stars.count >= 5)
                        if !stars.isEmpty {
                            Menu("Убрать из избранного") {
                                ForEach(stars, id: \.self) { path in
                                    Button(URL(fileURLWithPath: path).lastPathComponent) {
                                        binding.wrappedValue = stars.filter { $0 != path }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Label("Избранные ICC · \(stars.count)/5", systemImage: "star")
                }.fixedSize()
                if !compact, let file = screen.customICC, !stars.contains(file), stars.count < 5,
                    deck.profiles.contains(where: { $0.id == file })
                {
                    Button("Добавить текущий") { binding.wrappedValue = stars + [file] }.buttonStyle(.link)
                }
            }
        }
    }
}

struct DisplayGuards: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    func setting<T>(_ key: WritableKeyPath<ScreenPolicy, T?>, _ value: T) -> Binding<Bool> {
        let target = deck.option(screen, key)
        return Binding(get: { target.wrappedValue != nil }, set: { target.wrappedValue = $0 ? value : nil })
    }
    var body: some View {
        let policy = deck.preferences.displayOptions?[screen.key] ?? ScreenPolicy()
        let fixed = deck.preferences.protection != nil
        DisclosureGroup("Защита параметров" + (policy.protected ? " · включена" : "")) {
            VStack(alignment: .leading, spacing: 9) {
                Text(
                    "При внешнем изменении LumaDeck предложит вернуть запомненное значение. При отмене защита параметра снимется."
                ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let current = screen.current {
                    Toggle("Размер · " + (policy.size ?? current.size).detail, isOn: setting(\.size, current.size))
                        .disabled(fixed)
                    Toggle(
                        "Частота · "
                            + (policy.rate.map { (Double($0) / 100).formatted() + " Гц" } ?? current.frequency),
                        isOn: setting(\.rate, current.hundredths)
                    ).disabled(fixed)
                }
                if screen.canRotate {
                    Toggle(
                        "Поворот · \(policy.protectRotation ?? screen.rotation)°",
                        isOn: setting(\.protectRotation, screen.rotation))
                }
                if screen.hdr >= 0 {
                    Toggle(
                        (policy.hdr ?? screen.hdr) == 1 ? "HDR включён" : "HDR выключен",
                        isOn: setting(\.hdr, screen.hdr))
                }
                if let name = screen.activePreset {
                    Toggle("Пресет · " + (policy.preset ?? name), isOn: setting(\.preset, name))
                }
                if deck.preferences.profilePair?[screen.key]?.enabled != true {
                    let path = policy.profile ?? screen.customICC ?? ""
                    Toggle(
                        "ICC · " + (path.isEmpty ? "Заводской" : URL(fileURLWithPath: path).lastPathComponent),
                        isOn: setting(\.profile, screen.customICC ?? ""))
                }
                if fixed {
                    Text("Закреплённый профиль управляет размером, частотой и видеоповтором.").font(.caption)
                        .foregroundStyle(.secondary)
                }
                if policy.protected {
                    Button("Снять защиту этого экрана") { deck.preferences.displayOptions?[screen.key]?.clearGuards() }
                        .buttonStyle(.link)
                }
            }.padding(.top, 8)
        }
    }
}
