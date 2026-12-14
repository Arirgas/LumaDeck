import LumaLanguage
import AppKit
import MonitorBridge

/// Read-only report from a fresh process. This deliberately has no native
/// handle, generation or mode ID and cannot be passed to a write transaction.
struct DetachedSignal {
    static let notice =
        L10n.text(
            "Формат проверен в отдельном процессе. Для изменения нажмите «Перечитать». Если данные не обновятся, перезапустите LumaDeck.",
            "A separate process verified this format. Click Refresh before making changes. If the readings don’t update, restart LumaDeck."
        )
    let current: SignalColor
    let detected: [SignalColor]
    let variable: Bool

    private struct Wire: Decodable {
        let width: Int
        let height: Int
        let refreshHz: Double
        let vrr: Bool
        let current: Format
        let options: [Format]
        struct Format: Decodable {
            let encoding: String
            let bits: Int
            let range: String
            let transfer: String
            var value: SignalColor? {
                guard let code = ["RGB", "YCbCr420", "YCbCr422", "YCbCr444"].firstIndex(of: encoding),
                    let limits = ["full", "limited"].firstIndex(of: range),
                    [8, 10, 12].contains(bits), transfer == "SDR" || (transfer == "HDR10" && bits >= 10)
                else { return nil }
                return SignalColor(encoding: code, bits: bits, range: limits, eotf: transfer == "SDR" ? 0 : 2)
            }
        }
    }

    init?(_ bytes: Data, driver: SignalInfo, hdr: Int32) {
        guard bytes.count <= 16384, let wire = try? JSONDecoder().decode(Wire.self, from: bytes),
            wire.width == driver.width, wire.height == driver.height, abs(wire.refreshHz - driver.hz) <= 0.001,
            let format = wire.current.value, driver.colors.contains(format),
            hdr < 0 || hdr == (format.eotf == 0 ? 0 : 1)
        else { return nil }
        current = format
        variable = wire.vrr
        detected = wire.options.compactMap(\.value).filter(driver.colors.contains)
    }

    static func request(_ id: CGDirectDisplayID) -> Data? {
        guard let executable = Bundle.main.executableURL, executable.lastPathComponent == "LumaDeck",
            ProcessInfo.processInfo.environment["LUMADECK_NATIVE_CHILD"] == nil
        else { return nil }
        let process = Process(), output = Pipe(), finished = DispatchSemaphore(value: 0)
        process.executableURL = executable
        process.arguments = ["native-link", String(id)]
        var environment = ProcessInfo.processInfo.environment
        environment["LUMADECK_NATIVE_CHILD"] = "1"
        process.environment = environment
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { _ in finished.signal() }
        defer {
            try? output.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
        }
        do {
            try process.run()
            guard finished.wait(timeout: .now() + 2) == .success else {
                if process.isRunning { process.terminate() }
                return nil
            }
            guard process.terminationStatus == 0 else { return nil }
            return try output.fileHandleForReading.read(upToCount: 16385)
        } catch { return nil }
    }
}

extension SignalInfo {
    @MainActor static func presenting(_ device: OverrideDevice) async -> SignalInfo? {
        guard let baseline = read(for: device) else { return nil }
        guard !device.builtin, baseline.link == nil else { return baseline }
        let bytes = await Task.detached { DetachedSignal.request(device.id) }.value
        guard !Task.isCancelled, (try? device.requireCurrent()) != nil, var fresh = read(for: device) else {
            return nil
        }
        if fresh.link == nil, let bytes {
            fresh.detached = DetachedSignal(bytes, driver: fresh, hdr: LDMSystemHDR(device.id))
        }
        return fresh
    }
}

extension MonitorControl {
    /// Single-hop helper for the local CLI. Never calls signalReport or spawns.
    @MainActor public static func nativeLink(_ id: CGDirectDisplayID) throws -> String {
        let device = try OverrideDevice(id)
        try device.requireCurrent()
        guard !device.builtin, let info = SignalInfo.read(for: device), info.link != nil else {
            throw OverrideError(
                L10n.text(
                    "Свежий процесс не подтвердил параметры линии.",
                    "A separate process couldn’t confirm the current signal settings."))
        }
        return try info.report()
    }
}
