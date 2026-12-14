import Foundation

public enum ModeMatching {
    /// Match points/mm. Restrict results to the current aspect and pixel
    /// density class of the second display to avoid a distorted rendering.
    public static func similarSize(
        to reference: PixelSize, widthMM: Double, current: PixelSize,
        peerWidthMM: Double, among choices: [PixelSize]
    ) -> PixelSize? {
        guard widthMM.isFinite, peerWidthMM.isFinite, widthMM > 0, peerWidthMM > 0, current.height > 0,
            reference.width > 0, current.width > 0
        else { return nil }
        let density = Double(reference.width) / widthMM
        let ratio = Double(current.width) / Double(current.height)
        let acceptable = choices.filter {
            $0.height > 0 && $0.width > 0 && $0.isHiDPI == current.isHiDPI
                && abs(Double($0.width) / Double($0.height) - ratio) < 0.02
        }
        return acceptable.min {
            abs(Double($0.width) / peerWidthMM - density) < abs(Double($1.width) / peerWidthMM - density)
        }
    }

    /// The OS can regenerate mode IDs when switching ports. A matching
    /// resolution and refresh rate does not require a second transaction.
    public static func sameLayout(_ left: [Mapping], _ right: [Mapping]) -> Bool {
        guard left.count == right.count, Set(left.map(\.key)).count == left.count else { return false }
        let lhs = left.sorted { $0.key < $1.key }
        let rhs = right.sorted { $0.key < $1.key }
        return zip(lhs, rhs).allSatisfy { a, b in
            guard a.key == b.key, a.mirror == b.mirror else { return false }
            if a.mirror != nil { return true }
            guard a.origin == b.origin else { return false }
            if let mode = a.mode, let other = b.mode { return mode.equivalent(to: other) }
            return a.mode == b.mode
        }
    }
}

extension ModeMatching {
    /// Logical resolution takes precedence over equal UI scale. A frequency
    /// request must exist in the driver's list for that exact mode size.
    public static func synchronized(
        to reference: Mode, widthMM: Double, current: Mode, peerWidthMM: Double, among modes: [Mode], resolution: Bool,
        scale: Bool, frequency: Bool
    ) -> Mode? {
        var size = current.size
        if resolution {
            guard
                let match = modes.map(\.size).first(where: {
                    $0.width == reference.size.width && $0.height == reference.size.height
                        && $0.isHiDPI == current.size.isHiDPI
                })
            else { return nil }
            size = match
        } else if scale {
            guard
                let match = similarSize(
                    to: reference.size, widthMM: widthMM, current: current.size, peerWidthMM: peerWidthMM,
                    among: modes.map(\.size))
            else { return nil }
            size = match
        }
        let candidates = modes.filter { $0.size == size && (!frequency || $0.hundredths == reference.hundredths) }
        if candidates.contains(current) { return current }
        return Mode.best(in: candidates, for: size, preferred: current)
    }
}
extension ModeMatching {
    /// Never change an unprotected size, or silently approximate a locked rate.
    public static func protectedMode(_ current: Mode, size: PixelSize?, rate: Int?, choices: [Mode]) -> Mode? {
        let target = size ?? current.size
        if let rate {
            if current.size == target && current.hundredths == rate { return current }
            return choices.first { $0.size == target && $0.hundredths == rate }
        }
        if current.size == target { return current }
        return Mode.best(in: choices, for: target, preferred: current)
    }
}
