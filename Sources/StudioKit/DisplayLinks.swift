import AppKit

struct DisplayKey: Equatable, Hashable, Codable, Sendable {
    let identity: String
    let label: String

    static func resolve(_ id: CGDirectDisplayID) -> String? {
        guard id != 0, let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct LinkTarget: Identifiable {
    let id: CGDirectDisplayID
    let key: DisplayKey
    let size: CGSize
}

enum LinkRule: String, Codable, CaseIterable {
    case manual = "Вручную"
    case present = "Когда подключён"
    case absent = "Когда отключён"

    func needed(present: Bool) -> Bool {
        switch self {
        case .manual: return false
        case .present: return present
        case .absent: return !present
        }
    }
}

enum LinkPresentation: String, Codable, CaseIterable {
    case desktop = "Расширение"
    case mirror = "Видеоповтор"
    case stream = "Трансляция"
}

struct DisplayLink: Codable, Equatable, Sendable {
    let display: DisplayKey
    let rule: LinkRule
    let presentation: LinkPresentation
    let matchAspect: Bool
    var alternatives: [DisplayKey]?
    var video: LinkedVideo?
    var protectMirror: Bool?
    var orientationOnly: Bool?

    var ordered: [DisplayKey] { [display] + (alternatives ?? []) }
    var identities: Set<String> { Set(ordered.map(\.identity)) }

    func target(in targets: [LinkTarget]) -> LinkTarget? {
        let matches = Dictionary(grouping: targets, by: { $0.key.identity })
        for item in ordered {
            guard let options = matches[item.identity], options.count == 1 else { continue }
            return options[0]
        }
        return nil
    }
}

struct LinkedVideo: Codable, Equatable, Sendable {
    var fps = 60
    var quality = CaptureDetail.automatic
    var cursor = true
    var hdr = false
    var effectPreset: UUID?

    func request(
        source: CGDirectDisplayID, destination: CGDirectDisplayID, occupied: Set<CGDirectDisplayID>,
        presets: [StreamPreset], configurationID: UUID, supportsHDR: Bool
    ) throws -> CaptureRequest {
        let preset = presets.first(where: { $0.id == effectPreset })
        guard effectPreset == nil || preset?.valid == true else {
            throw StudioError("Шаблон эффектов удалён. Выберите другой шаблон связанной трансляции.")
        }
        guard !hdr || supportsHDR else {
            throw StudioError("У связанного монитора нет запаса EDR. Выключите HDR трансляции.")
        }
        return try CaptureRequest(
            kind: .display, display: source, target: destination, occupied: occupied, fps: fps,
            cursor: cursor, hdr: hdr, effects: preset?.effects ?? VideoEffects(), detail: quality,
            linkID: configurationID)
    }
}

struct VirtualSize: Codable, Equatable, Hashable, Sendable {
    let width: Int
    let height: Int
    var description: String { "\(width)×\(height)" }

    /// Keep the requested long edge, including portrait orientation.
    func matching(_ shape: CGSize) throws -> VirtualSize {
        guard shape.width > 0, shape.height > 0, shape.width.isFinite, shape.height.isFinite else {
            throw StudioError("Невозможно определить пропорции связанного дисплея.")
        }
        let edge = Double(max(width, height))
        let maxSide = max(shape.width, shape.height)
        let w = Int((shape.width / maxSide * edge).rounded())
        let h = Int((shape.height / maxSide * edge).rounded())
        return VirtualSize(width: w, height: h)
    }

    static func parse(_ text: String) throws -> [VirtualSize] {
        try text.split(whereSeparator: { $0 == ";" || $0 == "," || $0.isNewline }).map {
            let pair = $0.lowercased().filter { !$0.isWhitespace }.split(
                omittingEmptySubsequences: false, whereSeparator: { "×xх".contains($0) })
            guard pair.count == 2, let width = Int(pair[0]), let height = Int(pair[1]) else {
                throw StudioError("Укажите размеры через точку с запятой, например 1280×720; 1600×900.")
            }
            return VirtualSize(width: width, height: height)
        }
    }
}

struct VirtualOptions: Codable, Equatable, Sendable {
    var sizes: [VirtualSize] = []
    var rates: [Double] = []
    var diagonal: Double?
    var link: DisplayLink?

    static func rates(from text: String) throws -> [Double] {
        try text.split(whereSeparator: { $0 == ";" || $0.isWhitespace }).map { token in
            guard let hz = Double(token.replacingOccurrences(of: ",", with: ".")), (24...240).contains(hz) else {
                throw StudioError("Укажите частоты от 24 до 240 Гц через пробел или точку с запятой.")
            }
            return hz
        }
    }
}

extension VirtualConfiguration {
    func modes(matching shape: CGSize? = nil) throws -> [VirtualMode] {
        let options = self.options ?? VirtualOptions()
        guard options.sizes.count <= 200, options.rates.count <= 200,
            options.diagonal.map({ (0.1...1000).contains($0) }) ?? true
        else {
            throw StudioError("Проверьте длину списка и диагональ от 0,1 до 1000 дюймов.")
        }
        if let link = options.link {
            guard !link.identities.contains(""), link.ordered.count <= 32, link.identities.count == link.ordered.count,
                (0...200).contains(link.video?.fps ?? 60)
            else {
                throw StudioError("Проверьте список дисплеев, дубликаты и частоту трансляции.")
            }
            if link.rule == .absent
                && (link.presentation != .desktop || link.matchAspect || link.orientationOnly == true)
            {
                throw StudioError("При обратной привязке отключите видеоповтор, трансляцию и подбор пропорций.")
            }
            if link.presentation == .mirror && !retina {
                throw StudioError("Для автоматического видеоповтора включите HiDPI.")
            }
        }
        let limit = retina ? 100 : 200
        var sizes = Set<VirtualSize>()
        var modes = [VirtualMode]()
        var maxWidth = 0, maxHeight = 0
        for item in [VirtualSize(width: width, height: height)] + options.sizes {
            guard (320...8192).contains(item.width), (320...8192).contains(item.height) else {
                throw StudioError("Размер виртуального режима выходит за разрешённые границы.")
            }
            let size: VirtualSize
            if let shape, options.link?.matchAspect == true {
                size = try item.matching(shape)
            } else if let shape, options.link?.orientationOnly == true, shape.width != shape.height,
                (item.width > item.height) != (shape.width > shape.height)
            {
                size = VirtualSize(width: item.height, height: item.width)
            } else {
                size = item
            }
            guard sizes.insert(size).inserted else { continue }
            maxWidth = max(maxWidth, size.width)
            maxHeight = max(maxHeight, size.height)
            var seen = Set<Double>()
            for hz in [refresh] + options.rates where seen.insert(hz).inserted {
                let mode = try VirtualMode(
                    width: String(size.width), height: String(size.height),
                    refresh: String(hz), retina: retina)
                modes.append(mode)
                guard modes.count <= limit else {
                    throw StudioError("Можно объявить максимум \(limit) комбинаций размеров и частот.")
                }
            }
        }
        guard maxWidth * maxHeight * (retina ? 4 : 1) <= 8192 * 4320 else {
            throw StudioError("Общий буфер режимов превышает 35,4 Мп. Уменьшите максимальную ширину или высоту.")
        }
        return modes
    }
}

/// Edge-triggered association rules prevent automatic recreation after
/// a cancelled preview or an intentional manual disconnect.
struct AssociationState {
    private var known: Set<String>?
    private var attempts: [UUID: [Date]] = [:]

    mutating func update(
        _ targets: Set<String>, entries: [VirtualConfiguration],
        now: Date = Date()
    ) -> (connect: [VirtualConfiguration], disconnect: Set<UUID>) {
        defer { known = targets }
        guard let known else { return ([], []) }
        var connect = [VirtualConfiguration]()
        var disconnect = Set<UUID>()
        for entry in entries {
            guard let link = entry.options?.link, link.rule != .manual else { continue }
            let present = !targets.isDisjoint(with: link.identities)
            guard present != !known.isDisjoint(with: link.identities) else { continue }
            if link.rule.needed(present: present) {
                var history = (attempts[entry.id] ?? []).filter { now.timeIntervalSince($0) < 15 }
                guard history.count < 3 else { continue }
                history.append(now)
                attempts[entry.id] = history
                connect.append(entry)
            } else {
                disconnect.insert(entry.id)
            }
        }
        return (connect, disconnect)
    }
}
