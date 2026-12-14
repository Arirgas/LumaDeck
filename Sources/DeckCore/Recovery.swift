import LumaLanguage
import AppKit

/// A mode preview owns one mode. Layout and mirroring previews can also move
/// displays that were not explicitly configured in the Quartz transaction.
public struct DisplayRollback {
    private let saved: [Mapping]
    private let arrange: Bool

    public init(before: [Mapping], changing: [Mapping], arrange: Bool) throws {
        self.arrange = arrange
        let keys = Set(changing.map(\.key))
        let original = before.filter { arrange || keys.contains($0.key) }
        guard !original.isEmpty, Set(original.map(\.key)).count == original.count,
            arrange || (Set(original.map(\.key)) == keys && original.allSatisfy({ $0.mode != nil }))
        else {
            throw DisplayError(
                L10n.text(
                    "Не удалось однозначно определить исходные настройки дисплеев.",
                    "Couldn’t identify the original display settings."))
        }
        saved = original
    }

    func surviving(online: [String]) throws -> [Mapping] {
        let counts = Dictionary(grouping: online, by: { $0 })
        // A newly attached display can have the same UUID as a previous
        // display. Never guess which of two identical devices to configure.
        var items = saved.filter { counts[$0.key]?.count == 1 }
        guard !items.isEmpty else {
            throw DisplayError(
                L10n.text(
                    "Исходные дисплеи недоступны для возврата настроек.",
                    "The original displays are unavailable. Their settings can’t be restored."))
        }
        let present = Set(items.map(\.key))
        // Pick an independent anchor before promoting any orphaned mirrors.
        // The latter can share the previous main display's (0, 0) origin.
        let anchor =
            items.first { $0.mirror == nil && $0.origin.point == .zero }
            ?? items.first { $0.mirror == nil } ?? items.first
        for index in items.indices {
            if !arrange {
                // A mode-only operation must never change a mirroring set.
                items[index].mirror = nil
            } else if let source = items[index].mirror, !present.contains(source) {
                items[index].mirror = nil
                // The old slave mode may be valid only in the mirror set.
                items[index].mode = nil
            }
        }
        if arrange, let base = anchor?.origin, base.point != .zero {
            for i in items.indices { items[i].origin = items[i].origin.relative(to: base) }
        }
        try Mapping.validate(items, available: present)
        return items
    }

    @MainActor public func restore() throws {
        let live = Screen.all().filter { $0.inUse && $0.isCurrent }
        let keys = live.map(\.key)
        var items = try surviving(online: keys)
        var incomplete = saved.contains { item in keys.filter { $0 == item.key }.count > 1 }
        for i in items.indices where items[i].mirror == nil {
            guard let mode = items[i].mode, let screen = live.first(where: { $0.key == items[i].key }) else { continue }
            if screen.current == mode && (!arrange || screen.mirroredBy == 0) {
                items[i].mode = nil
            } else if screen.resolving(mode) == nil {
                // Restore the remaining modes and positions even when a
                // reconnect changed one display's available timings.
                items[i].mode = nil
                incomplete = true
            }
        }
        if arrange || items.contains(where: { $0.mode != nil }) {
            try Changes.apply(items, screens: live, preview: false, arrange: arrange)
        }
        if incomplete {
            throw DisplayError(
                L10n.text(
                    "Удалось вернуть только часть настроек. Проверьте подключения и режимы дисплеев.",
                    "Only some settings could be restored. Check the display connections and modes."))
        }
    }
}

public enum DisplaySafety {
    /// A numeric display ID is ephemeral. A delayed action must still target
    /// the captured UUID, with one and only one matching live device.
    static func validate(key: String, current: String?, online: [String]) throws {
        guard !key.hasPrefix("display-"), current == key,
            online.filter({ $0 == key }).count == 1
        else {
            throw DisplayError(
                L10n.text(
                    "Дисплей отключён или изменился. Обновите список и повторите действие.",
                    "The display has changed or disconnected. Refresh the list and try again."))
        }
    }

    @MainActor public static func checked(_ screen: Screen, in live: [Screen]) throws -> Screen {
        let match = live.first { $0.id == screen.id }
        try validate(key: screen.key, current: match?.key, online: live.map(\.key))
        guard let match, screen.isCurrent else {
            throw DisplayError(L10n.text("Дисплей был отключён.", "The display was disconnected."))
        }
        return match
    }

    public static func canDisconnect(
        _ id: CGDirectDisplayID, active: [CGDirectDisplayID],
        virtual: [CGDirectDisplayID]
    ) -> Bool {
        !virtual.contains(id) && active.contains { $0 != id && !virtual.contains($0) }
    }
}

public enum TemperatureSchedule {
    public static func isDay(at hour: Int, dayStart: Int, eveningStart: Int) -> Bool? {
        guard [hour, dayStart, eveningStart].allSatisfy({ (0..<24).contains($0) }),
            dayStart != eveningStart
        else { return nil }
        return dayStart < eveningStart
            ? (dayStart..<eveningStart).contains(hour)
            : hour >= dayStart || hour < eveningStart
    }
}
