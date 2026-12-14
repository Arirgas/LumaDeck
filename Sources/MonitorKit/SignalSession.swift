import LumaLanguage
import AppKit
import Combine
import MonitorBridge

enum SignalValue: Equatable {
    case mode(LinkMode)
    case panel(FrameSetting, Bool)

    var description: String {
        switch self {
        case .mode(let mode): return mode.description
        case let .panel(setting, value):
            return setting.title + (value ? L10n.text(" · вкл.", " · on") : L10n.text(" · выкл.", " · off"))
        }
    }

    func previous(in info: SignalInfo) -> Self? {
        switch self {
        case .mode: return info.link.map { .mode($0.current) }
        case .panel(let setting, _): return info.settings[setting].map { .panel(setting, $0) }
        }
    }

    func send(_ info: SignalInfo, device: OverrideDevice) throws {
        try device.requireCurrent()
        switch self {
        case .mode(let mode):
            guard !device.builtin, let link = info.link, link.choices.contains(mode),
                link.choices.contains(link.current), mode != link.current,
                CGDisplayIsInMirrorSet(device.id) == 0
            else { throw DDCError.unsupported }
            guard LDMRequestLinkMode(device.id, link.uuid as CFString, link.seed, link.current.id, mode.id) else {
                throw OverrideError(
                    L10n.text(
                        "QuartzCore отклонил запрос формата. Перечитайте параметры дисплея.",
                        "QuartzCore rejected the requested format. Refresh the display settings."))
            }
        case let .panel(setting, value): try info.write(setting, value: value, device: device)
        }
    }
}

/// The two writes are compare-and-swap operations. An intervening mode
/// selected by the system or another program must never be overwritten.
@MainActor enum SignalTransaction {
    static func change(
        from original: SignalValue, to requested: SignalValue,
        read: () -> SignalValue?, send: (SignalValue, SignalValue) throws -> Void,
        confirm: () -> Bool, pause: () async -> Void
    ) async throws -> Bool {
        guard original != requested, read() == original else { throw DDCError.offline }
        try send(original, requested)
        func observe(_ desired: SignalValue) async -> Bool {
            var consecutive = 0
            for _ in 0..<12 {
                await pause()
                if read() == desired {
                    consecutive += 1
                    if consecutive == 2 { return true }
                } else {
                    consecutive = 0
                }
            }
            return false
        }
        let accepted = await observe(requested)
        let keep = accepted && !Task.isCancelled && confirm()
        guard let current = read() else {
            throw OverrideError(
                L10n.text(
                    "Потеряна связь с исходным дисплеем. Откат не подтверждён. Если экран погас, переподключите кабель.",
                    "Lost contact with the original display. Couldn’t confirm the previous settings were restored. If the screen is blank, reconnect the cable."
                ))
        }
        if keep && current == requested { return true }
        if current == original {
            if !accepted || keep {
                throw OverrideError(
                    L10n.text(
                        "Драйвер сохранил прежнее состояние. Изменение не подтверждено.",
                        "The driver kept the previous settings. The change couldn’t be confirmed."))
            }
            return false
        }
        guard current == requested else {
            throw OverrideError(
                L10n.text(
                    "Параметры изменены другой программой или системой. Чужие изменения сохранены.",
                    "Another app or macOS changed the settings. Those changes have been preserved."))
        }
        do {
            try send(requested, original)
            guard await observe(original) else { throw DDCError.unconfirmed }
        } catch {
            throw OverrideError(
                L10n.text(
                    "Не удалось подтвердить возврат. Проверьте изображение и при необходимости переподключите дисплей.",
                    "Couldn’t confirm the previous settings were restored. Check the picture and reconnect the display if needed."
                ))
        }
        if !accepted {
            throw OverrideError(
                L10n.text(
                    "Новый режим не подтвердился. Восстановлено прежнее состояние.",
                    "The new mode couldn’t be confirmed. The previous settings were restored."))
        }
        return false
    }

    static func run(
        device: OverrideDevice, reference: SignalInfo, requested: SignalValue,
        confirm: () -> Bool
    ) async throws -> Bool {
        guard let original = requested.previous(in: reference) else { throw DDCError.unsupported }
        @MainActor func snapshot() -> SignalInfo? {
            guard (try? device.requireCurrent()) != nil, let live = SignalInfo.read(for: device),
                reference.matches(live)
            else { return nil }
            return live
        }
        // The confirmation timer survives view changes. Also try to restore
        // synchronously on an orderly quit while confirmation is outstanding.
        let quitting = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let live = snapshot(), requested.previous(in: live) == requested {
                    try? original.send(live, device: device)
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(quitting) }
        return try await change(
            from: original, to: requested,
            read: {
                snapshot().flatMap(requested.previous)
            },
            send: { expected, value in
                guard let fresh = snapshot(), requested.previous(in: fresh) == expected,
                    expected != original || fresh.link?.seed == reference.link?.seed
                else { throw DDCError.offline }
                try value.send(fresh, device: device)
            }, confirm: confirm,
            pause: {
                // Keep verification and rollback alive if the view goes away.
                await withCheckedContinuation { resume in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { resume.resume() }
                }
            })
    }
}

/// A lock only applies to the selected display, timing, refresh strategy
/// and transfer function. Mode handles are re-resolved for every restoration.
struct ProtectedSignal {
    let device: OverrideDevice
    let baseline: SignalInfo
    let color: SignalColor
    var lastAttempt: Date?

    static func candidate(_ color: SignalColor, baseline: SignalInfo, live: SignalInfo) -> LinkMode? {
        guard baseline.matches(live), let link = live.link, link.current.color.eotf == color.eotf,
            link.current.color != color
        else { return nil }
        return link.choices.first { $0.color == color }
    }
}

@MainActor final class SignalSession: ObservableObject {
    static let shared = SignalSession()
    var applicationReady: () -> Bool = { true }
    @Published private(set) var busy = false
    @Published private(set) var revision = 0
    @Published private(set) var saved: [String: ProtectedSignal] = [:]
    @Published private(set) var status: [String: String] = [:]
    private var worker: Task<Void, Never>?
    private static let storeKey = "LumaDeck.signalRules.v1"
    @Published private(set) var persistent = [String: StoredSignal]()
    private var pausedAtLaunch = false

    func launch() {
        persistent = StoredSignal.decode(UserDefaults.standard.data(forKey: Self.storeKey))
        pausedAtLaunch = NSEvent.modifierFlags.contains(.shift)
        if !persistent.isEmpty && !pausedAtLaunch { startWorker() }
    }

    func stored(_ device: OverrideDevice, for transfer: Int) -> StoredSignal? {
        persistent[StoredSignal.identity(device) + "-" + String(transfer)]
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(persistent) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        }
    }

    func remember(_ device: OverrideDevice, for transfer: Int) throws {
        guard let rule = active(device, for: transfer), rule.device == device,
            let live = SignalInfo.read(for: device), live.matches(rule.baseline),
            let stored = StoredSignal(identity: StoredSignal.identity(device), info: live, color: rule.color)
        else {
            throw OverrideError(
                L10n.text("Проверьте, что сохранённый формат сейчас активен.", "Make sure the saved format is active."))
        }
        try device.requireCurrent()
        guard persistent.count < 64 || persistent[stored.key] != nil else {
            throw OverrideError(
                L10n.text("Сохранено 64 правила защиты.", "You’ve reached the limit of 64 protection rules."))
        }
        persistent[stored.key] = stored
        persist()
    }

    private func bindSavedRules() {
        guard !pausedAtLaunch, !persistent.isEmpty else { return }
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? UInt32,
                CGDisplayIsAsleep(id) == 0, let device = try? OverrideDevice(id), !device.builtin
            else { continue }
            let identity = StoredSignal.identity(device)
            for record in persistent.values where record.identity == identity {
                let key = key(device, record.eotf)
                if let current = saved[key], current.device == device,
                    let active = LinkInventory.read(device, driver: current.baseline, list: false),
                    active.uuid == current.baseline.link?.uuid, active.seed == current.baseline.link?.seed
                {
                    continue
                }
                guard (try? device.requireCurrent()) != nil, let live = SignalInfo.read(for: device),
                    let option = record.resolve(identity: identity, live: live)
                else { continue }
                saved[key] = ProtectedSignal(
                    device: device, baseline: live, color: option.color, lastAttempt: saved[key]?.lastAttempt)
            }
        }
    }

    func active(_ device: OverrideDevice, for eotf: Int) -> ProtectedSignal? {
        saved[key(device, eotf)]
    }

    private func key(_ device: OverrideDevice, _ eotf: Int) -> String { device.uuid + "-" + String(eotf) }

    func apply(_ value: SignalValue, device: OverrideDevice, baseline: SignalInfo) async throws -> String {
        guard applicationReady(), !busy, !EDIDPreview.pending else {
            throw OverrideError(
                L10n.text("Сначала завершите другую проверку дисплея.", "Finish the other display check first."))
        }
        busy = true
        defer { busy = false; revision += 1 }
        let kept = try await SignalTransaction.run(device: device, reference: baseline, requested: value) {
            Self.confirmImage(value)
        }
        if kept, case .mode(let mode) = value, active(device, for: mode.color.eotf) != nil {
            if let fresh = SignalInfo.read(for: device), fresh.link?.current == mode {
                try protect(device, baseline: fresh)
            } else {
                remove(device, eotf: mode.color.eotf)
                return L10n.text(
                    "Изменение принято. Защита снята, так как повторное чтение не удалось.",
                    "Change accepted. Protection was removed because the settings couldn’t be read again.")
            }
        }
        return kept
            ? L10n.text("Драйвер подтвердил изменение.", "The driver confirmed the change.")
            : L10n.text("Восстановлено прежнее состояние.", "The previous settings were restored.")
    }

    private static func confirmImage(_ value: SignalValue) -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.text("Изображение видно?", "Can you see the image?")
        alert.informativeText =
            value.description
            + L10n.text(
                "\nЕсли не подтвердить за 20 секунд, приложение попытается восстановить прежнее состояние.",
                "\nIf you don’t confirm within 20 seconds, LumaDeck will try to restore the previous settings.")
        alert.addButton(withTitle: L10n.text("Вернуть", "Revert"))
        alert.addButton(withTitle: L10n.text("Оставить", "Keep"))
        let timer = Timer(timeInterval: 20, repeats: false) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow === alert.window { NSApp.abortModal() } else { alert.window.close() }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        return alert.runModal() == .alertSecondButtonReturn
    }

    func protect(_ device: OverrideDevice, baseline: SignalInfo) throws {
        try device.requireCurrent()
        guard let live = SignalInfo.read(for: device), baseline.matches(live), let link = live.link,
            baseline.link?.current == link.current, link.choices.contains(link.current)
        else { throw DDCError.offline }
        let color = link.current.color
        saved[key(device, color.eotf)] = ProtectedSignal(device: device, baseline: live, color: color)
        status.removeValue(forKey: device.uuid)
        if stored(device, for: color.eotf) != nil { try remember(device, for: color.eotf) }
        startWorker()
    }

    private func startWorker() {
        if worker == nil {
            worker = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
                    await self.check()
                }
            }
        }
    }

    func remove(_ device: OverrideDevice, eotf: Int) {
        saved.removeValue(forKey: key(device, eotf))
        status.removeValue(forKey: device.uuid)
        if let entry = stored(device, for: eotf) {
            persistent.removeValue(forKey: entry.key)
            persist()
        }
        if saved.isEmpty && (persistent.isEmpty || pausedAtLaunch) { worker?.cancel(); worker = nil }
    }

    private func check() async {
        guard applicationReady(), !busy, !EDIDPreview.pending, NSApp.modalWindow == nil else { return }
        bindSavedRules()
        for (key, rule) in saved {
            let device = rule.device
            guard CGDisplayIsAsleep(device.id) == 0, (try? device.requireCurrent()) != nil,
                let latest = LinkInventory.read(device, driver: rule.baseline, list: false),
                latest.uuid == rule.baseline.link?.uuid, latest.current.color.eotf == rule.color.eotf,
                latest.current.color != rule.color
            else { continue }
            guard let info = SignalInfo.read(for: device),
                let target = ProtectedSignal.candidate(rule.color, baseline: rule.baseline, live: info)
            else {
                status[device.uuid] =
                    L10n.text(
                        "Защита приостановлена. Текущая развёртка изменилась или сохранённый формат недоступен.",
                        "Protection paused. The timing has changed or the saved format is unavailable.")
                continue
            }
            if let last = rule.lastAttempt, Date().timeIntervalSince(last) < 90 {
                remove(device, eotf: rule.color.eotf)
                status[device.uuid] = L10n.text(
                    "Защита выключена. Система повторно сменила формат менее чем за 90 секунд.",
                    "Protection turned off. macOS changed the format again within 90 seconds.")
                return
            }
            saved[key]?.lastAttempt = Date()
            busy = true
            defer { busy = false; revision += 1 }
            do {
                let restored = try await SignalTransaction.run(
                    device: device, reference: info, requested: .mode(target), confirm: { true })
                if restored {
                    status[device.uuid] = L10n.text(
                        "Сохранённый формат восстановлен.", "The saved format was restored.")
                }
            } catch {
                remove(device, eotf: rule.color.eotf)
                status[device.uuid] =
                    L10n.text("Защита выключена. ", "Protection turned off. ") + error.localizedDescription
            }
            return
        }
    }
}

extension MonitorControl {
    @MainActor public static var configurationBusy: Bool { SignalSession.shared.busy || EDIDPreview.pending }
    @MainActor public static func coordinateChanges(_ ready: @escaping () -> Bool) {
        SignalSession.shared.applicationReady = ready; SignalSession.shared.launch()
    }
}
