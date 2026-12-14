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
            throw OverrideError("Дождитесь завершения предыдущей проверки EDID.")
        }
        pending = true
        defer { pending = false }
        try device.requireCurrent()
        if let data {
            guard data != baseline.data else { throw OverrideError("Новые данные совпадают с текущим EDID.") }
            _ = try EDIDTrial(original: baseline.data, candidate: data)
        }
        let current = try await MonitorControl.identification(for: device.id)
        guard current.data == baseline.data else { throw OverrideError("EDID изменился. Обновите показания.") }
        let backup = try save(baseline.data)
        try await MonitorControl.virtualEDID(data, device: device, expected: [baseline.data])
        guard let data else { return "Драйвер принял команду возврата к заводскому EDID. Копия — " + backup.path }
        if !confirmImage() {
            do {
                try await MonitorControl.virtualEDID(nil, device: device, expected: [data, baseline.data])
                return "Изменение отменено. Драйвер принял запрос заводского EDID."
            } catch {
                throw OverrideError(
                    "Не удалось вернуть заводской EDID автоматически. Переподключите кабель монитора. Копия — "
                        + backup.path)
            }
        }
        let confirmed = (try? await MonitorControl.identification(for: device.id))?.data == data
        let status =
            confirmed
            ? "Новый EDID подтверждён чтением." : "Драйвер принял команду, но чтение не подтвердило новые данные."
        return status + " Копия — " + backup.path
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
            throw OverrideError("Не удалось проверить резервную копию EDID.")
        }
        return target
    }

    private static func confirmImage() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Изображение видно?"
        alert.informativeText = "Если не подтвердить за 20 секунд, LumaDeck запросит у драйвера заводской EDID."
        alert.addButton(withTitle: "Вернуть заводской")
        alert.addButton(withTitle: "Оставить")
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
