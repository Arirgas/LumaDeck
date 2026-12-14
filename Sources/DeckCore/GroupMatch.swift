import LumaLanguage
import Foundation

public enum ValueLink: String, Codable, CaseIterable, Sendable {
    case separate = "Отдельно", level = "Значение", delta = "Изменение"
    public var title: String {
        switch self {
        case .separate: return L10n.text(rawValue, "Independent")
        case .level: return L10n.text(rawValue, "Match")
        case .delta: return L10n.text(rawValue, "Relative")
        }
    }
    public func matched(
        from old: Double, to next: Double, range: ClosedRange<Double>, current: Double, limits: ClosedRange<Double>,
        normalized: Bool = true
    ) -> Double {
        guard self != .separate, old.isFinite, next.isFinite, current.isFinite else { return current }
        let extent = range.upperBound - range.lowerBound
        guard extent.isFinite, extent > 0, limits.upperBound.isFinite, limits.lowerBound.isFinite else {
            return current
        }
        let old = min(range.upperBound, max(range.lowerBound, old))
        let next = min(range.upperBound, max(range.lowerBound, next))
        let scale = normalized ? (limits.upperBound - limits.lowerBound) / extent : 1
        let result =
            self == .delta
            ? current + (next - old) * scale : normalized ? limits.lowerBound + (next - range.lowerBound) * scale : next
        guard result.isFinite else { return current }
        return max(limits.lowerBound, min(limits.upperBound, result))
    }
}
public struct SyncPlan: Codable, Equatable, Sendable {
    public var sources: Set<String>?
    public var receivers: Set<String>?
    public var controls = [String: ValueLink]()
    public var tolerance = 10.0
    public var monitorModes = false
    public var matchOnConnect = false
    public var normalized = true
    public var overrideProtection = false
    public init() {}
    public func receives(_ key: String, from source: String) -> Bool {
        key == source || ((sources?.contains(source) ?? true) && (receivers?.contains(key) ?? true))
    }
    public var scaleTolerance: Double {
        tolerance.isFinite ? min(50, max(0, tolerance)) : 10
    }
    /// Existing senders set up a new receiver, never the reverse. Only if
    /// the first sender has just arrived does it configure existing receivers.
    public func sendsMode(from source: String, to receiver: String, existing: Set<String>, changed: Set<String>) -> Bool
    {
        guard monitorModes, source != receiver, !changed.contains(receiver), receives(receiver, from: source) else {
            return false
        }
        if changed.contains(source) { return true }
        guard matchOnConnect else { return false }
        if existing.contains(source) { return !existing.contains(receiver) }
        return existing.contains(receiver) && (sources?.isDisjoint(with: existing) ?? existing.isEmpty)
    }
    public func behavior(_ name: String, hardware: Bool = false) -> ValueLink {
        let value = controls[name] ?? (hardware ? .separate : .level)
        return name == "ddc.mute" && value == .delta ? .separate : value
    }
}
extension ModeMatching {
    public static func accepts(
        candidate: PixelSize, reference: PixelSize, referenceMM: CGSize, peerMM: CGSize, tolerance: Double
    ) -> Bool {
        guard candidate.width > 0, candidate.height > 0, tolerance.isFinite, (0...100).contains(tolerance),
            referenceMM.width > 0, referenceMM.height > 0, peerMM.width > 0, peerMM.height > 0, reference.width > 0,
            reference.height > 0
        else { return false }
        let idealWidth = Double(reference.width) * peerMM.width / referenceMM.width
        let idealHeight = Double(reference.height) * peerMM.height / referenceMM.height
        guard idealWidth.isFinite, idealHeight.isFinite, idealWidth > 0, idealHeight > 0 else { return false }
        return abs(Double(candidate.width) / idealWidth - 1) <= tolerance / 100 + 1e-10
            && abs(Double(candidate.height) / idealHeight - 1) <= tolerance / 100 + 1e-10
    }
    /// Apply mandatory constraints before ranking the closest UI scale.
    /// The nearest size may lack the selected refresh rate or be protected.
    public static func groupMode(
        to reference: Mode, referenceMM: CGSize, current: Mode, peerMM: CGSize, among modes: [Mode], resolution: Bool,
        scale: Bool, frequency: Bool, tolerance: Double?, protectedSize: PixelSize? = nil, protectedRate: Int? = nil
    ) -> Mode? {
        guard resolution || scale || frequency else { return nil }
        let eligible = modes.filter { mode in
            if frequency && mode.hundredths != reference.hundredths { return false }
            if let protectedRate, mode.hundredths != protectedRate { return false }
            if let protectedSize, mode.size != protectedSize { return false }
            if scale && !resolution, let tolerance {
                return accepts(
                    candidate: mode.size, reference: reference.size, referenceMM: referenceMM, peerMM: peerMM,
                    tolerance: tolerance)
            }
            return true
        }
        return synchronized(
            to: reference, widthMM: referenceMM.width, current: current, peerWidthMM: peerMM.width, among: eligible,
            resolution: resolution, scale: scale, frequency: frequency)
    }
    public static func unanimousMode(_ proposals: [Mode?]) -> Mode? {
        let valid = proposals.compactMap { $0 }
        return valid.count == proposals.count ? consensus(valid) : nil
    }
    public static func consensus(_ proposals: [Mode]) -> Mode? {
        guard let first = proposals.first, proposals.allSatisfy({ first.equivalent(to: $0) }) else { return nil }
        return first
    }
}
