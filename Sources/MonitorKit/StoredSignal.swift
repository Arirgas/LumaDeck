import Foundation

/// Persist only identity and colour/geometry values. Driver IDs, mode handles
/// and connection generations are transient and must be obtained again.
struct StoredSignal: Codable, Equatable {
    let identity: String
    let width: Int
    let height: Int
    let sync: Int
    let variable: Bool
    let encoding: Int
    let bits: Int
    let range: Int
    let eotf: Int

    static func identity(uuid: String, hardware: MonitorID) -> String {
        NativeOverride.digest(Data("\(uuid)|\(hardware.vendor)|\(hardware.model)|\(hardware.serial)".utf8))
    }
    static func identity(_ device: OverrideDevice) -> String {
        identity(uuid: device.uuid, hardware: device.hardware)
    }
    var key: String { identity + "-" + String(eotf) }
    var color: SignalColor? {
        guard [0, 2].contains(eotf), [8, 10, 12].contains(bits), eotf == 0 || bits >= 10 else { return nil }
        return SignalColor(encoding: encoding, bits: bits, range: range, eotf: eotf)
    }

    init?(identity: String, info: SignalInfo, color: SignalColor) {
        guard let link = info.link, link.choices.contains(where: { $0.color == color }),
            color == link.current.color, info.physicalTiming
        else { return nil }
        self.identity = identity
        width = info.width
        height = info.height
        sync = Int((info.hz * 65536).rounded())
        variable = link.vrr
        encoding = color.encoding
        bits = color.bits
        range = color.range
        eotf = color.eotf
    }

    func resolve(identity: String, live: SignalInfo) -> LinkMode? {
        guard identity == self.identity, width == live.width, height == live.height, live.physicalTiming,
            sync == Int((live.hz * 65536).rounded()), let link = live.link, variable == link.vrr,
            let color, link.current.color.eotf == eotf
        else { return nil }
        return link.choices.first { $0.color == color }
    }

    static func decode(_ data: Data?) -> [String: Self] {
        guard let data, data.count <= 65536, let items = try? JSONDecoder().decode([String: Self].self, from: data),
            items.count <= 64
        else { return [:] }
        return items.filter { key, item in
            item.identity.count == 64
                && item.identity.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                && item.color != nil && key == item.key
        }
    }
}
