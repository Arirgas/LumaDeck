import LumaLanguage
import Foundation

/// Only generate a base EDID detailed timing from a progressive CTA mode
/// present both in the panel's EDID and in its driver. No synthetic clocks.
struct PreferredTiming: Hashable, Identifiable {
    let vic: Int
    let width: Int
    let height: Int
    let rate: Int
    let clock: Int
    private let descriptor: [UInt8]

    var id: [UInt8] { descriptor }
    var title: String {
        L10n.text(
            "\(width) × \(height) · \(Double(rate)/65536) Гц · VIC \(vic)",
            "\(width) × \(height) · \(Double(rate)/65536) Hz · VIC \(vic)")
    }

    private struct Axis {
        let active: Int, blank: Int, front: Int, pulse: Int, total: Int, polarity: Int
        init?(_ data: [String: Any], limit: Int) {
            guard let active = data["Active"] as? Int, (1...4095).contains(active),
                let total = data["Total"] as? Int, (1...8190).contains(total),
                let offset = data["FrontPorch"] as? Int, (1...limit).contains(offset),
                let width = data["SyncWidth"] as? Int, (1...limit).contains(width),
                let back = data["BackPorch"] as? Int, (1...4095).contains(back),
                let polarity = data["SyncPolarity"] as? Int, (0...1).contains(polarity),
                data["PixelRepetition"] as? Int == 0, total == active + offset + width + back,
                total - active <= 4095
            else { return nil }
            self.active = active
            self.total = total
            blank = total - active
            front = offset
            pulse = width
            self.polarity = polarity
        }
    }

    init?(_ timing: [String: Any]) {
        guard let vic = timing["CEAShortID"] as? Int, (1...127).contains(vic),
            timing["IsVirtual"] as? Bool == false, timing["IsInterlaced"] as? Bool == false,
            timing["IsSplit"] as? Bool == false,
            let vertical = timing["VerticalAttributes"] as? [String: Any],
            let horizontal = timing["HorizontalAttributes"] as? [String: Any],
            let h = Axis(horizontal, limit: 1023), let v = Axis(vertical, limit: 63),
            let rate = vertical["SyncRate"] as? Int, (65536 * 20...65536 * 480).contains(rate),
            let info = SignalInfo(timing: timing), info.physicalTiming,
            info.colors.contains(where: { $0.eotf == 0 && $0.encoding == 0 })
        else { return nil }
        let clock = Double(h.total * v.total) * Double(rate) / (65536 * 10000)
        // Do not approximate rates that cannot be represented in 10 kHz steps.
        guard (1...65535).contains(clock), abs(clock.rounded() - clock) < 0.001 else { return nil }
        self.clock = Int(clock.rounded())
        self.rate = rate
        self.vic = vic
        width = h.active
        height = v.active
        func byte(_ value: Int) -> UInt8 { UInt8(truncatingIfNeeded: value) }
        let high = (h.front >> 8) << 6 | (h.pulse >> 8) << 4 | (v.front >> 4) << 2 | v.pulse >> 4
        descriptor = [
            byte(self.clock), byte(self.clock >> 8),
            byte(h.active), byte(h.blank), byte((h.active >> 8) << 4 | (h.blank >> 8)),
            byte(v.active), byte(v.blank), byte((v.active >> 8) << 4 | (v.blank >> 8)),
            byte(h.front), byte(h.pulse), byte((v.front & 15) << 4 | (v.pulse & 15)), byte(high),
            0, 0, 0, 0, 0, byte(0x18 | (v.polarity << 2) | (h.polarity << 1)),
        ]
    }

    func apply(to source: Data, original: Data) throws -> Data {
        try EDIDEditor.validate(source, original: original)
        guard try EDIDEditor.vics(in: original).contains(vic), try EDIDEditor.vics(in: source).contains(vic) else {
            throw OverrideError(
                L10n.text(
                    "Этот режим отсутствует в списке поддерживаемых режимов EDID.",
                    "This mode isn’t listed in the EDID."))
        }
        var bytes = Array(source)
        guard bytes[54] != 0 || bytes[55] != 0 else {
            throw OverrideError(
                L10n.text(
                    "В первом блоке EDID нет заменяемого описания развёртки.",
                    "The first EDID block has no timing descriptor that can be replaced."))
        }
        var updated = descriptor
        updated[12...14] = bytes[66...68]  // keep panel size in millimeters
        bytes.replaceSubrange(54..<72, with: updated)
        // EDID 1.4 bit 1 asserts the preferred timing is the native timing.
        if bytes[19] == 4 { bytes[24] &= ~0x02 } else { bytes[24] |= 0x02 }
        let result = try EDIDEditor.checksums(Data(bytes))
        try EDIDEditor.validate(result, original: original)
        return result
    }
}
