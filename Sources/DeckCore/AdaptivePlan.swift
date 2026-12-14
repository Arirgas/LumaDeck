import LumaLanguage
import Foundation

public struct Placement: Codable, Identifiable, Equatable, Sendable {
    public enum Side: String, Codable, CaseIterable, Sendable {
        case leading = "Слева", trailing = "Справа", top = "Сверху", bottom = "Снизу"
        public var title: String {
            switch self {
            case .leading: return L10n.text(rawValue, "Left")
            case .trailing: return L10n.text(rawValue, "Right")
            case .top: return L10n.text(rawValue, "Above")
            case .bottom: return L10n.text(rawValue, "Below")
            }
        }
        public var relativeTitle: String {
            switch self {
            case .leading: return L10n.text("слева от", "left of")
            case .trailing: return L10n.text("справа от", "right of")
            case .top: return L10n.text("сверху от", "above")
            case .bottom: return L10n.text("снизу от", "below")
            }
        }
    }
    public enum Orientation: String, Codable, CaseIterable, Sendable {
        case any = "Любая", landscape = "Альбомная", portrait = "Портретная"
        public var title: String {
            switch self {
            case .any: return L10n.text(rawValue, "Any")
            case .landscape: return L10n.text(rawValue, "Landscape")
            case .portrait: return L10n.text(rawValue, "Portrait")
            }
        }
    }
    public var id = UUID()
    public var target: String
    public var base: String
    public var side: Side
    public var edge = 0.5
    public var anchor = 0.5
    public var orientation = Orientation.any
    public var enabled = true
    public init(target: String, base: String, side: Side) { self.target = target; self.base = base; self.side = side }

    public func origin(reference: CGRect, size: CGSize) throws -> CGPoint {
        guard (0...1).contains(edge), (0...1).contains(anchor), min(size.width, size.height) > 0,
            min(reference.width, reference.height) > 0
        else { throw DisplayError(L10n.text("Некорректные точки привязки.", "The anchor points are invalid.")) }
        let y = reference.minY + (reference.height * anchor - size.height * edge).rounded()
        let x = reference.minX + (reference.width * anchor - size.width * edge).rounded()
        switch side {
        case .leading: return CGPoint(x: reference.minX - size.width, y: y)
        case .trailing: return CGPoint(x: reference.maxX, y: y)
        case .top: return CGPoint(x: x, y: reference.minY - size.height)
        case .bottom: return CGPoint(x: x, y: reference.maxY)
        }
    }
}

public enum AdaptivePlan {
    public static func positions(_ frames: [String: CGRect], rules: [Placement], primary: String) throws -> [String:
        Position]
    {
        var completed = [String: CGRect]()
        var visiting = Set<String>()
        func frame(_ key: String) throws -> CGRect {
            if let result = completed[key] { return result }
            guard visiting.insert(key).inserted else {
                throw DisplayError(
                    L10n.text(
                        "Правила положения образуют цикл. Измените опорный экран.",
                        "The placement rules form a loop. Choose a different reference display."))
            }
            defer { visiting.remove(key) }
            guard var original = frames[key] else {
                throw DisplayError(L10n.text("Опорный экран отключён.", "The reference display is disconnected."))
            }
            let orientation: Placement.Orientation = original.width >= original.height ? .landscape : .portrait
            let candidates = rules.filter { $0.target == key && frames[$0.base] != nil }
            if let rule = candidates.first(where: { $0.orientation == orientation })
                ?? candidates.first(where: { $0.orientation == .any }), rule.enabled
            {
                let base = try frame(rule.base)
                original.origin = try rule.origin(reference: base, size: original.size)
                let sharedX = min(original.maxX, base.maxX) - max(original.minX, base.minX)
                let sharedY = min(original.maxY, base.maxY) - max(original.minY, base.minY)
                guard max(sharedX, sharedY) > 0 else {
                    throw DisplayError(
                        L10n.text(
                            "Края дисплеев должны иметь общий участок для указателя.",
                            "The displays must share part of an edge so the pointer can move between them."))
                }
            }
            completed[key] = original
            return original
        }
        let base = Position(try frame(primary).origin)
        for key in frames.keys { _ = try frame(key) }
        for (key, value) in completed {
            for (other, rect) in completed where other != key {
                let intersection = value.intersection(rect)
                guard intersection.isNull || intersection.isEmpty else {
                    throw DisplayError(
                        L10n.text(
                            "Дисплеи перекрываются. Измените точки привязки.",
                            "The displays overlap. Adjust the anchor points."))
                }
            }
        }
        return completed.mapValues { Position($0.origin).relative(to: base) }
    }
}
