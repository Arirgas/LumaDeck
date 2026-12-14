import LumaLanguage
import AppKit
import IOKit
import LightBridge

struct CombinedBrightness: Equatable {
    let hardware: Double
    let opacity: Double

    init(level: Double, minimum: Double, extra: Double = 0) {
        let logical = level.isFinite ? min(1, max(0, level)) : 1
        let floor = minimum.isFinite ? min(1, max(0.01, minimum)) : 0.01
        hardware = max(logical, floor)
        let transmission = logical / hardware
        opacity = min(0.94, max(0, 1 - transmission * (1 - min(0.9, max(0, extra)))))
    }
}

struct PanelIdentity: Equatable {
    let builtin: Bool
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32

    func matches(external: Bool, integratedBacklight: Bool, product: [String: Any]) -> Bool {
        guard builtin != external, vendor != 0, (product["LegacyManufacturerID"] as? UInt32) == vendor else {
            return false
        }
        if builtin {
            // Embedded displays do not use the EDID model number in ProductID.
            return vendor == 1552 && integratedBacklight
        }
        guard model != 0, product["ProductID"] as? UInt32 == model else { return false }
        let other = product["SerialNumber"] as? UInt32 ?? 0
        return serial == other
    }
}

struct PanelSnapshot: Equatable {
    let registryID: UInt64
    let dithering: Bool?
    let level: Double?
    let cap: Double?
    let physicalLimit: Double?

    /// Never change the driver caps. This intentionally excludes PROLED and
    /// any panel with an unknown operating envelope. Require live headroom.
    func extendedRange(sdr: Double, hdr: Double) -> ClosedRange<Double>? {
        guard let level, let cap, let physicalLimit, level >= 1, level <= cap + 1,
            (400...700).contains(sdr), (1000...1600).contains(hdr), hdr > sdr,
            cap <= physicalLimit, physicalLimit <= 1600
        else { return nil }
        let maxLevel = min(1000, cap, physicalLimit, hdr)
        guard maxLevel > sdr + 1 else { return nil }
        return sdr...maxLevel
    }
}

/// A short-lived reference to exactly one active Apple framebuffer. Both
/// identity and registry entry ID are rechecked before a write or restoration.
final class PanelNode {
    private let node: io_service_t
    private let builtin: Bool
    private let registryID: UInt64

    private init(node: io_service_t, builtin: Bool, registryID: UInt64) {
        self.node = node
        self.builtin = builtin
        self.registryID = registryID
    }
    deinit { IOObjectRelease(node) }

    private static func property(_ node: io_service_t, _ key: String) -> AnyObject? {
        IORegistryEntryCreateCFProperty(node, key as CFString, nil, 0)?.takeRetainedValue()
    }

    static func locate(_ id: CGDirectDisplayID) -> PanelNode? {
        #if arch(arm64)
            guard CGDisplayIsActive(id) != 0, CGDisplayIsAsleep(id) == 0, CGDisplayIsInMirrorSet(id) == 0 else {
                return nil
            }
            let identity = PanelIdentity(
                builtin: CGDisplayIsBuiltin(id) != 0, vendor: CGDisplayVendorNumber(id),
                model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
            var iterator: io_iterator_t = 0
            guard
                IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &iterator)
                    == KERN_SUCCESS
            else { return nil }
            defer { IOObjectRelease(iterator) }
            var result: PanelNode?
            while true {
                let frame = IOIteratorNext(iterator)
                guard frame != IO_OBJECT_NULL else { break }
                defer { IOObjectRelease(frame) }
                guard let display = property(frame, "DisplayAttributes") as? [String: Any],
                    let product = display["ProductAttributes"] as? [String: Any],
                    identity.matches(
                        external: property(frame, "external") as? Bool ?? false,
                        integratedBacklight: property(frame, "BLMPowergateEnable") != nil, product: product)
                else { continue }
                var key: UInt64 = 0
                guard result == nil, IORegistryEntryGetRegistryEntryID(frame, &key) == KERN_SUCCESS, key > 0,
                    IOObjectRetain(frame) == KERN_SUCCESS
                else { return nil }
                result = PanelNode(node: frame, builtin: identity.builtin, registryID: key)
            }
            return result
        #else
            return nil
        #endif
    }

    var snapshot: PanelSnapshot {
        func nits(_ name: String) -> Double? {
            guard builtin, let value = (Self.property(node, name) as? NSNumber)?.doubleValue,
                value > 0, value <= 65536 * 10000
            else { return nil }
            return value / 65536
        }
        let flag = Self.property(node, "enableDither")
        return PanelSnapshot(
            registryID: registryID,
            dithering: flag.flatMap {
                CFGetTypeID($0) == CFBooleanGetTypeID() ? $0 as? Bool : nil
            }, level: nits("IOMFBBrightnessLevel"), cap: nits("BLNitsCap"),
            physicalLimit: nits("limit_max_physical_brightness"))
    }

    func setDithering(_ value: Bool) -> Bool {
        guard snapshot.dithering != nil,
            IORegistryEntrySetCFProperty(node, "enableDither" as CFString, value ? kCFBooleanTrue : kCFBooleanFalse)
                == KERN_SUCCESS
        else { return false }
        return snapshot.dithering == value
    }

    func setBacklight(_ nits: Double) -> Bool {
        let current = snapshot
        guard builtin, let cap = current.cap, let limit = current.physicalLimit,
            nits.isFinite, nits >= 1, nits <= min(cap, limit, 1000), current.level != nil
        else { return false }
        let level = NSNumber(value: UInt32((nits * 65536).rounded()))
        return IORegistryEntrySetCFProperty(node, "IOMFBBrightnessLevel" as CFString, level) == KERN_SUCCESS
    }
}

struct PanelLease<Value: Equatable> {
    let registryID: UInt64
    let original: Value
    var applied: Value
    func owns(_ current: Value?, node: UInt64) -> Bool { registryID == node && current == applied }
}

@MainActor
final class PanelControls: ObservableObject {
    typealias ID = CGDirectDisplayID
    @Published private(set) var changes: [ID: PanelLease<Bool>] = [:]
    @Published private(set) var levels: [ID: PanelLease<Double>] = [:]
    @Published private(set) var errors: [ID: String] = [:]
    private var watchdog: Task<Void, Never>?

    func setDither(_ value: Bool, for id: ID) {
        errors[id] = nil
        guard let node = PanelNode.locate(id), let current = node.snapshot.dithering else {
            errors[id] = L10n.text(
                "Драйвер не сообщает состояние дизеринга.", "The driver doesn’t report whether dithering is on.")
            return
        }
        let key = node.snapshot.registryID
        if let prior = changes[id], !prior.owns(current, node: key) {
            changes[id] = nil
            errors[id] = L10n.text(
                "Состояние изменилось вне LumaDeck. Повторите выбор.",
                "The setting changed outside LumaDeck. Make your selection again.")
            return
        }
        guard value != current else { return }
        guard node.setDithering(value) else {
            errors[id] = L10n.text(
                "Драйвер не подтвердил изменение дизеринга.", "The driver didn’t confirm the change to dithering.")
            return
        }
        let original = changes[id]?.original ?? current
        changes[id] = value == original ? nil : PanelLease(registryID: key, original: original, applied: value)
    }

    func range(_ panel: PanelSnapshot, id: ID) -> ClosedRange<Double>? {
        let preset = LLPanelValues(id)
        guard CGDisplayIsBuiltin(id) != 0, let meter = PanelMeter(preset),
            let hdr = preset["PresetMaxHDRLuminance"]?.doubleValue, LLSystemValues(id)["ambient"]?.boolValue == false,
            ![.critical, .serious].contains(ProcessInfo.processInfo.thermalState)
        else { return nil }
        return panel.extendedRange(sdr: meter.reference, hdr: hdr)
    }

    /// Issue only one request per user action. A competing system controller
    /// always wins. The watchdog never reapplies a rejected or superseded write.
    func setDirect(_ nits: Double, for id: ID) {
        errors[id] = nil
        guard let node = PanelNode.locate(id), let bounds = range(node.snapshot, id: id), bounds.contains(nits),
            let level = node.snapshot.level, level <= 1000
        else {
            errors[id] = L10n.text("Доступный диапазон подсветки изменился.", "The available backlight range changed.")
            return
        }
        let key = node.snapshot.registryID
        if let prior = levels[id], !prior.owns(level, node: key) {
            levels[id] = nil
            errors[id] = L10n.text("Подсветкой управляет macOS.", "macOS is controlling the backlight.")
            return
        }
        guard node.setBacklight(nits) else {
            errors[id] = L10n.text("Драйвер отклонил запрос яркости.", "The driver rejected the brightness request.")
            return
        }
        let original = levels[id]?.original ?? level
        levels[id] = PanelLease(registryID: key, original: original, applied: (nits * 65536).rounded() / 65536)
        if watchdog == nil {
            watchdog = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                    guard let self else { return }
                    for (id, lease) in levels {
                        guard let node = PanelNode.locate(id),
                            lease.owns(node.snapshot.level, node: node.snapshot.registryID)
                        else {
                            levels[id] = nil
                            errors[id] = L10n.text(
                                "Драйвер не подтвердил уровень или его изменила macOS.",
                                "The driver didn’t confirm the level, or macOS changed it.")
                            continue
                        }
                        if range(node.snapshot, id: id)?.contains(lease.applied) != true { restoreLevel(id) }
                    }
                    if levels.isEmpty { watchdog = nil; return }
                }
            }
        }
    }

    func restoreLevel(_ id: ID) {
        guard let lease = levels.removeValue(forKey: id), let node = PanelNode.locate(id),
            lease.owns(node.snapshot.level, node: node.snapshot.registryID)
        else { return }
        guard let cap = node.snapshot.cap, node.setBacklight(min(cap, lease.original)) else {
            errors[id] = L10n.text(
                "Верните яркость системным регулятором.", "Restore brightness using the macOS brightness control.")
            return
        }
    }

    func restore(_ id: ID) {
        restoreLevel(id)
        guard let lease = changes[id], let node = PanelNode.locate(id) else { return }
        if lease.owns(node.snapshot.dithering, node: node.snapshot.registryID), !node.setDithering(lease.original) {
            errors[id] = L10n.text(
                "Не удалось восстановить дизеринг. Повторите сброс.",
                "Couldn’t restore dithering. Try resetting it again.")
            return
        }
        changes[id] = nil
    }

    func restoreAll() {
        watchdog?.cancel()
        watchdog = nil
        for id in Set(changes.keys).union(levels.keys) { restore(id) }
    }
}
