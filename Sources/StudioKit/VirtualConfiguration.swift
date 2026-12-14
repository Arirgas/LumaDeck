import Foundation
import CoreGraphics
import LumaLanguage

public struct VirtualConfiguration: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let width: Int
    public let height: Int
    public let refresh: Double
    public let retina: Bool
    public let hdr: Bool
    public let name: String
    public internal(set) var autoConnect: Bool
    var options: VirtualOptions?

    public init(width: Int, height: Int, refresh: Double, retina: Bool, hdr: Bool, name: String) {
        self.init(
            id: UUID(), width: width, height: height, refresh: refresh, retina: retina,
            hdr: hdr, name: name, autoConnect: false)
    }

    init(id: UUID, width: Int, height: Int, refresh: Double, retina: Bool, hdr: Bool, name: String, autoConnect: Bool) {
        self.id = id
        self.width = width
        self.height = height
        self.refresh = refresh
        self.retina = retina
        self.hdr = hdr
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.autoConnect = autoConnect
    }

    // WindowServer identifies a monitor by its vendor, product and serial.
    // Recreating a saved setup should preserve that identity between launches.
    var serial: UInt32 {
        var bytes = id.uuid
        return withUnsafeBytes(of: &bytes) { buffer in
            let hash = buffer.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
            return 0x40000000 | (hash & 0x3fffffff)
        }
    }

    func validatedMode() throws -> VirtualMode {
        guard name.count <= 60, name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw StudioError(
                L10n.text(
                    "Укажите название экрана длиной до 60 символов без переноса строк.",
                    "Enter a display name of up to 60 characters without line breaks."))
        }
        return try VirtualMode(width: String(width), height: String(height), refresh: String(refresh), retina: retina)
    }

    var description: String {
        guard let mode = try? validatedMode() else { return L10n.text("Режим недоступен", "Mode unavailable") }
        let n = (try? modes().count) ?? 1
        return mode.description + (hdr ? " · HDR" : "") + (n > 1 ? " · +\(n - 1)" : "")
    }
}

enum VirtualCatalog {
    static let key = "LumaDeck.Studio.VirtualDisplays.v1"

    static func decode(_ data: Data?) -> [VirtualConfiguration] {
        guard let data, let entries = try? JSONDecoder().decode([VirtualConfiguration].self, from: data) else {
            return []
        }
        var seen = Set<UInt32>()
        return entries.filter {
            !$0.name.isEmpty && (try? $0.validatedMode()) != nil && (try? $0.modes()) != nil
                && seen.insert($0.serial).inserted
        }
    }

    static func replacing(_ entry: VirtualConfiguration, in catalog: [VirtualConfiguration]) throws
        -> [VirtualConfiguration]
    {
        _ = try entry.validatedMode()
        _ = try entry.modes()
        guard !entry.name.isEmpty else {
            throw StudioError(
                L10n.text("Для сохранения укажите название экрана.", "Enter a display name before saving."))
        }
        guard
            !catalog.contains(where: {
                $0.id != entry.id
                    && ($0.serial == entry.serial
                        || $0.name.localizedCaseInsensitiveCompare(entry.name) == .orderedSame)
            })
        else {
            throw StudioError(
                L10n.text(
                    "Уже есть экран с таким названием. Задайте другое имя.",
                    "A display with this name already exists. Choose another name."))
        }
        var updated = catalog
        if let index = updated.firstIndex(where: { $0.id == entry.id }) {
            updated[index] = entry
        } else {
            updated.append(entry)
        }
        return updated
    }
}
