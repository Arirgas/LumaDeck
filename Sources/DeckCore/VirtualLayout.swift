import LumaLanguage
import Foundation

/// A newly registered CGVirtualDisplay can take a physical screen into
/// its mirror set immediately. Reconstruct the intended set from the
/// pre-registration description, never from that transient arrangement.
public enum VirtualLayout {
    public static func adding(
        key: String, mode: Mode, to original: [Mapping], bounds: [String: CGRect], mirroring target: String? = nil
    ) throws -> [Mapping] {
        let keys = Set(original.map(\.key))
        guard !key.isEmpty, !keys.contains(key), !original.isEmpty, keys.count == original.count,
            Set(bounds.keys).isSuperset(of: keys),
            let rightmost = original.filter({ $0.mirror == nil }).compactMap({ bounds[$0.key] }).max(by: {
                $0.maxX < $1.maxX
            }), rightmost.width > 0
        else {
            throw DisplayError(
                L10n.text(
                    "Исходный набор дисплеев изменился. Обновите список.",
                    "The set of connected displays has changed. Refresh the list."))
        }
        try Mapping.validate(original, available: keys)
        var plan = original
        var position = Position(CGPoint(x: rightmost.maxX, y: rightmost.minY))
        if let target {
            guard let index = plan.firstIndex(where: { $0.key == target }), plan[index].mirror == nil else {
                throw DisplayError(
                    L10n.text(
                        "Сначала отключите прежний видеоповтор на дисплее назначения.",
                        "Turn off mirroring on the destination display first."))
            }
            position = plan[index].origin
            plan[index].mode = nil
            plan[index].mirror = key
            for i in plan.indices where plan[i].mirror == target { plan[i].mirror = key }
        }
        plan.append(Mapping(key: key, mode: mode, origin: position))
        try Mapping.validate(plan, available: keys.union([key]))
        return plan
    }
    public static func needsRepair(previous: [Mapping], now: [Mapping], virtual: String) -> Bool {
        guard let added = now.first(where: { $0.key == virtual }), added.mirror == nil else { return true }
        return !ModeMatching.sameLayout(previous, now.filter { $0.key != virtual })
    }
}
