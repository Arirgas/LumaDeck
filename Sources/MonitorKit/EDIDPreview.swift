import LumaLanguage
import AppKit
import MonitorBridge

/// Lives independently of the settings view during the monitor's hot-plug.
/// The saved bytes are a recovery copy, never written to a display's EEPROM.
@MainActor enum EDIDPreview {
    static var supported: Bool { LDMHasVirtualEDID() }
    private(set) static var pending = false

    static func apply(_ data: Data?, to device: OverrideDevice, baseline: EDID) async throws -> String {
        guard supported, !device.builtin else { throw DDCError.unsupported }
        guard SignalSession.shared.applicationReady(), !pending, !SignalSession.shared.busy else {
            throw OverrideError(
                L10n.text(
                    "Дождитесь завершения предыдущей проверки EDID.", "Wait for the previous EDID check to finish."))
        }
        pending = true
        defer { pending = false }
        try device.requireCurrent()
        if let data {
            guard data != baseline.data else {
                throw OverrideError(
                    L10n.text("Новые данные совпадают с текущим EDID.", "The new data matches the current EDID."))
            }
            _ = try EDIDTrial(original: baseline.data, candidate: data)
        }
        let current = try await MonitorControl.identification(for: device.id)
        guard current.data == baseline.data else {
            throw OverrideError(
                L10n.text("EDID изменился. Обновите показания.", "The EDID has changed. Refresh the readings."))
        }
        let backup = try save(baseline.data)
        try await MonitorControl.virtualEDID(data, device: device, expected: [baseline.data])
        guard let data else {
            return L10n.text(
                "Драйвер принял команду возврата к заводскому EDID. Копия — ",
                "The driver accepted the request to restore the factory EDID. Backup at ") + backup.path
        }
        if !confirmImage() {
            do {
                try await MonitorControl.virtualEDID(nil, device: device, expected: [data, baseline.data])
                return L10n.text(
                    "Изменение отменено. Драйвер принял запрос заводского EDID.",
                    "Change canceled. The driver accepted the request to restore the factory EDID.")
            } catch {
                throw OverrideError(
                    L10n.text(
                        "Не удалось вернуть заводской EDID автоматически. Переподключите кабель монитора. Копия — ",
                        "Couldn’t restore the factory EDID automatically. Reconnect the monitor cable. Backup at ")
                        + backup.path)
            }
        }
        let confirmed = (try? await MonitorControl.identification(for: device.id))?.data == data
        let status =
            confirmed
            ? L10n.text("Новый EDID подтверждён чтением.", "The monitor’s reported EDID matches the new data.")
            : L10n.text(
                "Драйвер принял команду, но чтение не подтвердило новые данные.",
                "The driver accepted the request, but the reported EDID doesn’t confirm the change.")
        return status + L10n.text(" Копия — ", " Backup at ") + backup.path
    }

    private static func save(_ data: Data) throws -> URL {
        let files = FileManager.default
        let directory = try files.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        .appendingPathComponent("LumaDeck/EDID", isDirectory: true)
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = directory.appendingPathComponent(NativeOverride.digest(data) + ".edid")
        if !files.fileExists(atPath: target.path) { try data.write(to: target, options: .withoutOverwriting) }
        guard try Data(contentsOf: target) == data else {
            throw OverrideError(
                L10n.text("Не удалось проверить резервную копию EDID.", "Couldn’t verify the EDID backup."))
        }
        return target
    }

    private static func confirmImage() -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.text("Изображение видно?", "Can you see the image?")
        alert.informativeText = L10n.text(
            "Если не подтвердить за 20 секунд, LumaDeck запросит у драйвера заводской EDID.",
            "If you don’t confirm within 20 seconds, LumaDeck will ask the driver to restore the factory EDID.")
        alert.addButton(withTitle: L10n.text("Вернуть заводской", "Restore Factory EDID"))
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
}
