import Foundation
import IOKit.pwr_mgt

/// Process-owned assertions expire when the app exits. They do not prevent
/// manual sleep, lid-close sleep, thermal or low-battery safety measures.
public final class IdleGuard {
    private var token = IOPMAssertionID(kIOPMNullAssertionID)
    public init() {}
    public var held: Bool { token != IOPMAssertionID(kIOPMNullAssertionID) }
    public func set(_ requested: Bool) throws {
        guard requested != held else { return }
        if requested {
            var id = IOPMAssertionID(kIOPMNullAssertionID)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "LumaDeck · Показ на дисплее" as CFString, &id)
            guard result == kIOReturnSuccess, id != kIOPMNullAssertionID else {
                throw DisplayError("macOS не приняла запрос предотвращения сна.")
            }
            token = id
        } else {
            guard IOPMAssertionRelease(token) == kIOReturnSuccess else {
                throw DisplayError("Не удалось снять запрет сна. Закройте LumaDeck.")
            }
            token = IOPMAssertionID(kIOPMNullAssertionID)
        }
    }
    deinit { try? set(false) }
}
