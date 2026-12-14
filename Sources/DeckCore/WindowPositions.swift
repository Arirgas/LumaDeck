import CoreGraphics
import CryptoKit
import Foundation

/// Window coordinates from Accessibility, in points relative to the upper
/// left corner of the main display. Screen identities are persistent UUIDs.
public struct WindowDesktop: Equatable, Sendable {
    public let key: String
    public let usable: CGRect

    public init(key: String, usable: CGRect) {
        self.key = key
        self.usable = usable
    }

    public static func signature(_ desktops: [Self]) -> [String]? {
        let keys = desktops.map(\.key)
        guard !keys.isEmpty, Set(keys).count == keys.count,
            desktops.allSatisfy({ !$0.key.isEmpty && !$0.key.hasPrefix("display-") && $0.usable.isSaneFrame })
        else { return nil }
        return keys.sorted()
    }

    public static func accessibilityFrame(_ visible: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: visible.minX, y: mainHeight - visible.maxY, width: visible.width, height: visible.height)
    }
}

private extension CGRect {
    var isSaneFrame: Bool {
        !isNull && !isInfinite && origin.x.isFinite && origin.y.isFinite && size.width >= 1 && size.height >= 1
            && size.width < 1_000_000 && size.height < 1_000_000
    }

    func relative(to area: CGRect) -> CGRect {
        CGRect(
            x: (minX - area.minX) / area.width, y: (minY - area.minY) / area.height,
            width: width / area.width, height: height / area.height)
    }

    /// Keep a window accessible even if its old position crossed a screen edge.
    func restored(in area: CGRect) -> CGRect? {
        guard size.width > 0, size.height > 0, minX.isFinite, minY.isFinite,
            width.isFinite, height.isFinite
        else { return nil }
        let w = min(area.width, max(1, (width * area.width).rounded()))
        let h = min(area.height, max(1, (height * area.height).rounded()))
        return CGRect(
            x: min(area.maxX - w, max(area.minX, (minX * area.width + area.minX).rounded())),
            y: min(area.maxY - h, max(area.minY, (minY * area.height + area.minY).rounded())),
            width: w, height: h)
    }
}

public struct ObservedWindow: Sendable {
    let identity: WindowIdentity
    let frame: CGRect

    /// Neither the source title nor the source AXIdentifier is retained.
    public init(bundleID: String, identifier: String?, title: String?, salt: UUID, frame: CGRect) {
        func digest(_ value: String?) -> Data? {
            guard let value, !value.isEmpty else { return nil }
            let input = Data((salt.uuidString + "\u{0}" + bundleID + "\u{0}" + value).utf8)
            return Data(SHA256.hash(data: input))
        }
        identity = WindowIdentity(bundleID: bundleID, identifier: digest(identifier), title: digest(title))
        self.frame = frame
    }
}

struct WindowIdentity: Codable, Equatable, Sendable {
    let bundleID: String
    let identifier: Data?
    let title: Data?
}

private struct WindowPosition: Codable, Sendable {
    let identity: WindowIdentity
    let screen: String
    let relative: CGRect
}

public struct WindowMove: Equatable, Sendable {
    public let index: Int
    public let destination: CGRect
}

public struct WindowSnapshot: Identifiable, Codable, Sendable {
    public let id: UUID
    public let name: String
    public let signature: [String]
    public var automatic = false
    public var count: Int { positions.count }
    public var applications: Set<String> { Set(positions.map { $0.identity.bundleID }) }
    private let positions: [WindowPosition]

    public init?(id: UUID, name: String, desktops: [WindowDesktop], windows: [ObservedWindow]) {
        guard let signature = WindowDesktop.signature(desktops) else { return nil }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(title.count) else { return nil }
        self.id = id
        self.name = title
        self.signature = signature
        positions = windows.compactMap { item in
            guard item.frame.isSaneFrame, !item.identity.bundleID.isEmpty else { return nil }
            func overlap(_ desktop: WindowDesktop) -> CGFloat {
                let part = item.frame.intersection(desktop.usable)
                return part.isNull ? 0 : part.width * part.height
            }
            guard let desktop = desktops.max(by: { overlap($0) < overlap($1) }), overlap(desktop) > 0 else {
                return nil
            }
            return WindowPosition(
                identity: item.identity, screen: desktop.key,
                relative: item.frame.relative(to: desktop.usable))
        }
        guard !positions.isEmpty else { return nil }
    }

    /// Match only unique pairs. Accessibility often exposes one AXIdentifier
    /// for all windows of an app, so a duplicate identifier cannot break a tie.
    public func plan(desktops: [WindowDesktop], windows: [ObservedWindow]) -> [WindowMove] {
        guard WindowDesktop.signature(desktops) == signature else { return [] }
        let byKey = Dictionary(uniqueKeysWithValues: desktops.map { ($0.key, $0.usable) })
        let saved = Dictionary(grouping: positions, by: { $0.identity.bundleID })
        let live = Dictionary(grouping: windows.indices, by: { windows[$0].identity.bundleID })
        var moves: [WindowMove] = []
        for (app, stored) in saved {
            guard let candidates = live[app] else { continue }
            var used: Set<Int> = []
            for item in stored {
                guard let screen = byKey[item.screen], let goal = item.relative.restored(in: screen) else { continue }
                func match(_ field: KeyPath<WindowIdentity, Data?>) -> Int? {
                    guard let key = item.identity[keyPath: field],
                        stored.filter({ $0.identity[keyPath: field] == key }).count == 1
                    else { return nil }
                    let possible = candidates.filter { windows[$0].identity[keyPath: field] == key }
                    return possible.count == 1 ? possible.first : nil
                }
                let identifier = match(\.identifier)
                let title = match(\.title)
                if let identifier, let title, identifier != title { continue }
                let singleton = stored.count == 1 && candidates.count == 1 ? candidates.first : nil
                guard let index = identifier ?? title ?? singleton,
                    windows[index].frame.isSaneFrame, used.insert(index).inserted
                else { continue }
                moves.append(WindowMove(index: index, destination: goal))
            }
        }
        return moves.sorted { $0.index < $1.index }
    }

    public static func settingAutomatic(_ id: UUID, enabled: Bool, in snapshots: [Self]) -> [Self] {
        guard let target = snapshots.first(where: { $0.id == id }) else { return snapshots }
        return snapshots.map { item in
            var value = item
            if value.id == id {
                value.automatic = enabled
            } else if enabled && value.signature == target.signature {
                value.automatic = false
            }
            return value
        }
    }
}
