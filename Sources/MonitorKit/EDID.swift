import LumaLanguage
import Foundation
import CoreGraphics

struct MonitorID: Hashable {
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32

    init(vendor: UInt32, model: UInt32, serial: UInt32) {
        self.vendor = vendor
        self.model = model
        self.serial = serial
    }

    init(_ display: CGDirectDisplayID) {
        self.init(
            vendor: CGDisplayVendorNumber(display), model: CGDisplayModelNumber(display),
            serial: CGDisplaySerialNumber(display))
    }

    // Some firmware reports zero for its serial. Permit a model-only match
    // only when the mapping is unique in both directions.
    func matches(_ other: Self) -> Bool {
        vendor != 0 && vendor == other.vendor && model == other.model
            && (serial == 0 || other.serial == 0 || serial == other.serial)
    }

    func route(channels: [MonitorID], online: [MonitorID]) throws -> Int {
        let matches = channels.indices.filter { self.matches(channels[$0]) }
        guard let index = matches.first else { throw DDCError.noChannel }
        guard matches.count == 1, online.filter({ channels[index].matches($0) }).count == 1 else {
            throw DDCError.ambiguous
        }
        return index
    }
}

struct EDID {
    let data: Data
    let id: MonitorID
    let manufacturer: String
    let name: String?
    let serialLabel: String?
    let version: String
    let dimensions: String?
    let firstTiming: String?
    let extensionCount: Int
    let validBase: Bool
    let validExtensions: Bool
    let features: [String]

    init?(data: Data) {
        guard (128...(128 * 256)).contains(data.count),
            data.starts(with: [0, 255, 255, 255, 255, 255, 255, 0])
        else { return nil }
        self.data = data
        let b = Array(data)
        let vendor = UInt32(b[8]) << 8 | UInt32(b[9])
        let model = UInt32(b[11]) << 8 | UInt32(b[10])
        let serial = b[12...15].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        id = MonitorID(vendor: vendor, model: model, serial: serial)
        manufacturer = [10, 5, 0].map { shift in
            let code = (vendor >> shift) & 31
            return (1...26).contains(code) ? String(UnicodeScalar(code + 64)!) : "?"
        }.joined()
        version = "\(b[18]).\(b[19])"
        dimensions = b[21] > 0 && b[22] > 0 ? L10n.text("\(b[21]) × \(b[22]) см", "\(b[21]) × \(b[22]) cm") : nil
        var modelName: String?
        var serialName: String?
        var first: String?
        for i in stride(from: 54, to: 126, by: 18) {
            if b[i] == 0 && b[i + 1] == 0 {
                let characters = b[(i + 5)..<(i + 18)].prefix { (32...126).contains($0) }
                let text = String(decoding: characters, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    if b[i + 3] == 0xfc { modelName = text }
                    if b[i + 3] == 0xff { serialName = text }
                }
            } else if first == nil {
                let w = Int(b[i + 2]) + (Int(b[i + 4] & 0xf0) << 4)
                let h = Int(b[i + 5]) + (Int(b[i + 7] & 0xf0) << 4)
                if w > 0 && h > 0 { first = "\(w) × \(h)" }
            }
        }
        name = modelName
        serialLabel = serialName
        firstTiming = first
        extensionCount = Int(b[126])
        validBase = b.prefix(128).reduce(UInt8(0), &+) == 0
        var complete = b.count == (extensionCount + 1) * 128
        var flags: [String] = []
        for n in 0..<min(extensionCount, b.count / 128 - 1) {
            let start = (n + 1) * 128
            let block = Array(b[start..<(start + 128)])
            guard block.reduce(UInt8(0), &+) == 0 else { complete = false; continue }
            guard block[0] == 2, block[1] >= 3 else { continue }
            if block[3] & 0x40 != 0 { flags.append(L10n.text("Аудио", "Audio")) }
            if block[3] & 0x20 != 0 { flags.append("YCbCr 4:4:4") }
            if block[3] & 0x10 != 0 { flags.append("YCbCr 4:2:2") }
            let end = Int(block[2])
            guard (4...127).contains(end) else { continue }
            var i = 4
            while i < end {
                let length = Int(block[i] & 31)
                guard i + length < end else { break }
                if block[i] >> 5 == 7, length >= 2, block[i + 1] == 6 {
                    if block[i + 2] & 4 != 0 { flags.append("HDR (PQ)") }
                    if block[i + 2] & 8 != 0 { flags.append("HLG") }
                }
                i += 1 + length
            }
        }
        validExtensions = complete
        features = Set(flags).sorted()
    }
}
