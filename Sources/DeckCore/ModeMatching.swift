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
