import LumaLanguage
import DeckCore
import SwiftUI
import LightKit
import MonitorKit

extension DisplayGroup {
    var plan: SyncPlan {
        get { settings ?? SyncPlan() }
        set { settings = newValue }
    }
}
struct GroupTuning: View {
    @EnvironmentObject var deck: Deck
    @Binding var group: DisplayGroup
    var body: some View {
        DisclosureGroup(L10n.text("Источники и получатели", "Sources and Receivers")) {
            VStack(alignment: .leading, spacing: 9) {
                Text(
                    L10n.text(
                        "Только изменения на источниках передаются получателям. Один экран может выполнять обе роли.",
                        "Changes made on a source are sent to its receivers. A display can do both.")
                )
                .foregroundStyle(.secondary)
                ForEach(deck.available.filter { group.members.contains($0.key) }) { s in
                    HStack {
                        Text(s.name).lineLimit(1)
                        Spacer()
                        Toggle(L10n.text("Источник", "Source"), isOn: member(s.key, \.sources))
                        Toggle(L10n.text("Получатель", "Receiver"), isOn: member(s.key, \.receivers))
                    }
                }
                Button(L10n.text("Все участники в обеих ролях", "Make Every Display a Source and Receiver")) {
                    group.plan.sources = nil; group.plan.receivers = nil
                }.buttonStyle(.link)
            }.padding(.top, 6)
        }
        DisclosureGroup(L10n.text("Правила синхронизации", "Sync Rules")) {
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    L10n.text(
                        "«Значение» выравнивает регуляторы. «Изменение» сохраняет разницу, пока шкала позволяет.",
                        "Match sets the same level on each display. Relative keeps the difference between them until a control reaches its limit."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(
                    [
                        "Яркость", "Затемнение", "Контраст", "Гамма", "Температура", "Оттенок", "Цветовые каналы",
                        "Усиление HDR",
                    ], id: \.self
                ) { name in
                    field(name, localizedControl(name))
                }
                Toggle(
                    L10n.text("Передавать живые фильтры", "Sync live filters"),
                    isOn: Binding(
                        get: { group.plan.behavior("filters") != .separate },
                        set: { group.plan.controls["filters"] = $0 ? .level : .separate }))
                Toggle(
                    L10n.text("Учитывать диапазоны регуляторов", "Adjust for different control ranges"),
                    isOn: $group.plan.normalized)
                Divider()
                Text(L10n.text("Аппаратные регуляторы DDC", "DDC Hardware Controls")).font(.headline)
                Text(
                    L10n.text(
                        "Только ручные изменения на вкладке «Монитор». Питание и видеовход не передаются. Перед синхронизацией звука уменьшите громкость на самом устройстве.",
                        "Only manual changes in Monitor are shared. Power and input stay independent. Turn down the volume on each device before syncing audio."
                    )
                ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(MonitorControl.linkedControls.prefix(4)), id: \.name) { control in
                    field("ddc." + control.name, control.title, hardware: true)
                }
                DisclosureGroup(L10n.text("Дополнительные регуляторы DDC", "More DDC Controls")) {
                    ForEach(Array(MonitorControl.linkedControls.dropFirst(4)), id: \.name) { control in
                        field("ddc." + control.name, control.title, hardware: true)
                    }
                }
            }.padding(.top, 6)
        }
        if group.matchScale || group.matchResolution == true || group.matchRate == true {
            DisclosureGroup(L10n.text("Автоматическое сопоставление", "Automatic Matching")) {
                VStack(alignment: .leading, spacing: 9) {
                    if group.matchScale && group.matchResolution != true {
                        HStack {
                            Text(L10n.text("Допуск размера", "Size Tolerance"))
                            Slider(
                                value: Binding(get: { group.plan.scaleTolerance }, set: { group.plan.tolerance = $0 }),
                                in: 0...50, step: 1)
                            Text(L10n.text("\(Int(group.plan.scaleTolerance)) %", "\(Int(group.plan.scaleTolerance))%"))
                                .monospacedDigit()
                        }
                    }
                    Toggle(
                        L10n.text("Отслеживать внешние изменения режима", "Follow mode changes made outside LumaDeck"),
                        isOn: $group.plan.monitorModes)
                    if group.plan.monitorModes {
                        Toggle(
                            L10n.text("Подбирать при подключении", "Match displays when connected"),
                            isOn: $group.plan.matchOnConnect)
                    }
                    Toggle(
                        L10n.text("Разрешать замену защищённых режимов", "Allow changes to protected display modes"),
                        isOn: $group.plan.overrideProtection)
                    Text(
                        L10n.text(
                            "При конфликте нескольких источников режим получателя не меняется. Результат нужно подтвердить на Mac.",
                            "If sources disagree, the receiving display keeps its current mode. Confirm any changes on your Mac."
                        )
                    ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 6)
            }
        }
    }
    func field(_ key: String, _ title: String, hardware: Bool = false) -> some View {
        HStack {
            Text(title); Spacer()
            Picker(
                title,
                selection: Binding(
                    get: { group.plan.behavior(key, hardware: hardware) }, set: { group.plan.controls[key] = $0 })
            ) {
                ForEach(ValueLink.allCases.filter { key != "ddc.mute" || $0 != .delta }, id: \.self) {
                    Text($0.title).tag($0)
                }
            }.labelsHidden().frame(width: 151)
        }
    }
    func member(_ key: String, _ path: WritableKeyPath<SyncPlan, Set<String>?>) -> Binding<Bool> {
        Binding(
            get: { group.plan[keyPath: path]?.contains(key) ?? true },
            set: { value in
                var set = group.plan[keyPath: path] ?? group.members
                if value { set.insert(key) } else { set.remove(key) }
                group.plan[keyPath: path] = set
            })
    }
}
extension Deck {
    func linkName(_ path: WritableKeyPath<LightSettings, Double>) -> String {
        switch path {
        case \.brightness: return "Яркость"
        case \.dimming: return "Затемнение"
        case \.contrast: return "Контраст"
        case \.gamma: return "Гамма"
        case \.temperature: return "Температура"
        case \.tint: return "Оттенок"
        case \.boost: return "Усиление HDR"
        default: return "Цветовые каналы"
        }
    }
    func limits(_ path: WritableKeyPath<LightSettings, Double>, _ screen: Screen) -> ClosedRange<Double> {
        switch path {
        case \.brightness: return min(1, max(0, light.minimumBrightness(screen.id)))...1
        case \.dimming: return 0...0.9
        case \.contrast: return 0.6...1.5
        case \.gamma, \.redGamma, \.greenGamma, \.blueGamma: return 0.6...1.8
        case \.temperature: return 2500...9000
        case \.tint: return -1...1
        case \.boost: return 1...max(1, light.gainLimit(screen.id))
        default: return 0.5...1.25
        }
    }
    func filters(for s: Screen) -> [UInt32] {
        if activeGroup(s)?.plan.behavior("filters") == .separate { return [s.id] }
        return targets(s, reportConflict: false).filter(\.isCurrent).map(\.id)
    }
    func eligibleMode(
        from source: Screen, mode: Mode, peer: Screen, group: DisplayGroup?, resolution: Bool, scale: Bool,
        frequency: Bool
    ) -> Mode? {
        guard let current = peer.current else { return nil }
        let fromMM = CGDisplayScreenSize(source.id), toMM = CGDisplayScreenSize(peer.id)
        let protection = group?.plan.overrideProtection == true ? nil : preferences.displayOptions?[peer.key]
        return ModeMatching.groupMode(
            to: mode, referenceMM: fromMM, current: current, peerMM: toMM, among: peer.modes, resolution: resolution,
            scale: scale, frequency: frequency, tolerance: group?.plan.scaleTolerance, protectedSize: protection?.size,
            protectedRate: protection?.rate)
    }
    func observedPeers(_ before: [Screen], _ after: [Screen]) -> [Mapping] {
        guard Set(after.map(\.key)).count == after.count, Set(before.map(\.key)).count == before.count,
            preferences.protection == nil
        else { return [] }
        let active = after.filter { $0.active && $0.mirroredBy == 0 }
        let prior = Dictionary(
            uniqueKeysWithValues: before.filter { $0.active && $0.mirroredBy == 0 }.map { ($0.key, $0) })
        let changed = Set(
            active.compactMap { screen -> String? in
                guard let old = prior[screen.key]?.current, let current = screen.current, !old.equivalent(to: current)
                else { return nil }
                return screen.key
            })
        var candidates = [String: [Mode?]]()
        for source in active {
            guard let group = activeGroup(source), group.plan.monitorModes,
                group.matchResolution == true || group.matchScale || group.matchRate == true
            else { continue }
            let existing = Set(active.filter { prior[$0.key] != nil && activeGroup($0)?.id == group.id }.map(\.key))
            for target in active
            where activeGroup(target)?.id == group.id
                && group.plan.sendsMode(from: source.key, to: target.key, existing: existing, changed: changed)
            {
                let proposal = source.current.flatMap {
                    eligibleMode(
                        from: source, mode: $0, peer: target, group: group, resolution: group.matchResolution == true,
                        scale: group.matchScale, frequency: group.matchRate == true)
                }
                candidates[target.key, default: []].append(proposal)
            }
        }
        return active.compactMap { target in
            guard let choices = candidates[target.key], let mode = ModeMatching.unanimousMode(choices),
                let current = target.current, !current.equivalent(to: mode)
            else { return nil }
            return Mapping(key: target.key, mode: mode, origin: Position(target.bounds.origin))
        }
    }
    func propagateHardware(from s: Screen, name: String, previous: UInt16, level: UInt16, limit: UInt16) {
        guard let group = activeGroup(s), MonitorControl.linkedControls.contains(where: { $0.name == name }),
            previous != level, s.isCurrent, !stopped, !locked
        else { return }
        let behavior = group.plan.behavior("ddc." + name, hardware: true)
        guard behavior != .separate else { return }
        let peers = targets(s).filter { !$0.builtin && $0.id != s.id && !studio.virtualDisplayIDs.contains($0.id) }
        GroupDDCQueue.enqueue { [weak self] in
            for peer in peers {
                guard let self else { return }
                guard self.canPropagate(from: s, to: peer, in: group) else { continue }
                do {
                    let reading = try await MonitorControl.linkedReading(name, for: peer.id)
                    guard self.canPropagate(from: s, to: peer, in: group) else { continue }
                    var value = level
                    if name != "mute" {
                        guard reading.maximum > 0, limit > 0 else { continue }
                        let result = behavior.matched(
                            from: Double(previous), to: Double(level), range: 0...Double(limit),
                            current: Double(reading.current), limits: 0...Double(reading.maximum),
                            normalized: group.plan.normalized)
                        value = UInt16(clamping: Int(result.rounded()))
                    }
                    if reading.current != value {
                        try await MonitorControl.applyLinked(reading, value: value)
                    }
                } catch { self.logEvent("DDC · " + peer.name + " · " + error.localizedDescription) }
            }
        }
    }

    private func canPropagate(from source: Screen, to peer: Screen, in group: DisplayGroup) -> Bool {
        guard !Task.isCancelled, !stopped, !locked, source.isCurrent, peer.isCurrent,
            !studio.virtualDisplayIDs.contains(peer.id),
            let active = activeGroup(source), active.id == group.id, active.plan == group.plan,
            activeGroup(peer)?.id == group.id
        else { return false }
        let members = targets(source, reportConflict: false)
        return members.contains { $0.key == source.key && $0.id == source.id }
            && members.contains { $0.key == peer.key && $0.id == peer.id }
    }
}

/// Keep read/modify/write pairs for rapid slider gestures in event order.
@MainActor private enum GroupDDCQueue {
    private static var tail: Task<Void, Never>?
    static func enqueue(_ action: @escaping @MainActor () async -> Void) {
        let prior = tail
        tail = Task {
            await prior?.value
            await action()
        }
    }
}

// UserDefaults uses the original control names as stable identifiers.
func localizedControl(_ key: String) -> String {
    guard L10n.isEnglish else { return key }
    switch key {
    case "Яркость": return "Brightness"
    case "Затемнение": return "Dimming"
    case "Контраст": return "Contrast"
    case "Гамма": return "Gamma"
    case "Температура": return "Color Temperature"
    case "Оттенок": return "Tint"
    case "Цветовые каналы": return "Color Channels"
    case "Усиление HDR": return "XDR Boost"
    default: return key
    }
}
