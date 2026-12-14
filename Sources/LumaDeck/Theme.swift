import LumaLanguage
import SwiftUI
import DeckCore

extension Color {
    static let lagoon = Color(red: 0.015, green: 0.54, blue: 0.57)
    static let mintInk = Color(red: 0.36, green: 0.95, blue: 0.83)
    static var panel: Self { Color(nsColor: .controlBackgroundColor) }
    init(rgb: Int) {
        self.init(
            red: Double(rgb >> 16 & 255) / 255,
            green: Double(rgb >> 8 & 255) / 255,
            blue: Double(rgb & 255) / 255)
    }
}

struct Landscape: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let frame = CGRect(origin: .zero, size: size)
            let sun = CGPoint(x: 0.765 * w, y: 0.45 * h)
            context.fill(
                Path(frame),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(rgb: 0x0C2037), Color(rgb: 0x145568), Color(rgb: 0x5DCEC8),
                    ]), startPoint: .zero, endPoint: CGPoint(x: w * 0.84, y: h * 0.8)))
            context.fill(
                Path(frame),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(rgb: 0xFFB36A), Color(rgb: 0xF9B47E).opacity(0.45), .clear,
                    ]), center: sun, startRadius: 2, endRadius: 0.91 * h))
            for i in 1...58 {
                let x = w * CGFloat((i * 41) % 103) / 103
                let y = h * CGFloat((i * i * 31 + 1) % 97) / 165
                let dot: CGFloat = i % 9 == 0 ? 1.8 : 0.95
                context.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: dot, height: dot)),
                    with: .color(.white.opacity(x < 0.5 * w ? 0.18 : 0.62)))
            }
            let r = h * 0.185
            context.fill(
                Path(ellipseIn: .init(x: sun.x - r, y: sun.y - r, width: r * 2, height: r * 2)),
                with: .linearGradient(
                    Gradient(colors: [Color(rgb: 0xFFF9DF), Color(rgb: 0xFFCC88)]),
                    startPoint: CGPoint(x: sun.x, y: sun.y - r), endPoint: CGPoint(x: sun.x, y: sun.y + r)))
            func ridge(_ points: [(Double, Double)], _ top: Int, _ bottom: Int) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                for (x, y) in points { path.addLine(to: CGPoint(x: w * x, y: h * y)) }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                context.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [Color(rgb: top), Color(rgb: bottom)]),
                        startPoint: CGPoint(x: w, y: h * 0.4), endPoint: CGPoint(x: w * 0.76, y: h)))
            }
            ridge(
                [
                    (0, 0.6), (0.37, 0.45), (0.54, 0.58), (0.62, 0.4), (0.675, 0.52), (0.71, 0.49), (0.768, 0.56),
                    (0.8, 0.52), (0.831, 0.54), (0.928, 0.33), (1, 0.44),
                ], 0x5A9B9F, 0xF2CCA0)
            ridge(
                [
                    (0, 0.8), (0.3, 0.88), (0.48, 0.42), (0.54, 0.48), (0.574, 0.44), (0.66, 0.63), (0.71, 0.67),
                    (0.804, 0.58), (0.831, 0.59), (0.878, 0.49), (0.93, 0.46), (1, 0.3),
                ], 0x23797F, 0x94C8BA)
            ridge(
                [
                    (0, 0.68), (0.3, 0.62), (0.43, 0.7), (0.57, 0.62), (0.64, 0.67), (0.679, 0.64), (0.722, 0.72),
                    (0.774, 0.75), (0.861, 0.63), (0.892, 0.66), (1, 0.46),
                ], 0x124A5B, 0x458F92)
            ridge(
                [
                    (0, 0.55), (0.28, 0.48), (0.38, 0.53), (0.54, 0.76), (0.636, 0.8), (0.68, 0.76), (0.77, 0.87),
                    (0.9, 0.76), (1, 0.55),
                ], 0x123A4A, 0x185565)
            ridge([(0, 0.95), (0.48, 0.86), (0.71, 0.95), (0.8, 0.9), (0.9, 0.83), (1, 0.66)], 0x0B2639, 0x103044)
            context.fill(
                Path(frame),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(rgb: 0x102940),
                        Color(rgb: 0x102940).opacity(0.84), .clear,
                    ]), startPoint: .zero, endPoint: CGPoint(x: w * 0.74, y: 0)))
        }
    }
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage).resizable().frame(
                width: 38, height: 38)
            Text("LumaDeck").font(.system(size: 19, weight: .semibold)).tracking(-0.45)
        }
    }
}

struct Surface<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(17)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.primary.opacity(0.075), lineWidth: 1))
            .shadow(color: .black.opacity(0.025), radius: 3, y: 2)
    }
}

struct CapsuleText: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 4)
            .onScenery()
    }
}

struct ScreenHero: View {
    let screen: Screen
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(Color.mintInk).frame(width: 7, height: 7)
                Text(screen.symbol.uppercased()).font(.system(size: 10, weight: .bold)).tracking(1.4)
                    .foregroundStyle(Color.mintInk)
            }
            Text(screen.name).font(.system(size: 25, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            FloatingGroup(spacing: 3) {
                HStack(spacing: 7) {
                    if let mode = screen.current {
                        CapsuleText(title: mode.size.label)
                        if mode.size.isHiDPI {
                            CapsuleText(title: "HiDPI")
                            CapsuleText(title: mode.size.pixels + L10n.text(" пикс.", " px"))
                        }
                        CapsuleText(title: mode.frequency)
                    }
                    if screen.edr > 1 { CapsuleText(title: screen.builtin ? "XDR" : "EDR") }
                }
            }
        }.foregroundStyle(.white).padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: 138, alignment: .leading)
            .background(Landscape()).clipShape(RoundedRectangle(cornerRadius: 17))
    }
}

struct Notice: View {
    @EnvironmentObject var deck: Deck
    var body: some View {
        if let message = deck.message {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    deck.message = nil
                } label: {
                    Image(systemName: "xmark")
                }.buttonStyle(.plain)
            }.padding(12).background(.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct Star: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    let size: PixelSize
    var body: some View {
        let saved = deck.hasStar(size, for: screen)
        Button {
            deck.star(size, for: screen)
        } label: {
            Image(systemName: saved ? "star.fill" : "star")
                .foregroundStyle(saved ? Color.orange : .secondary).frame(width: 20, height: 22)
        }.buttonStyle(.plain).help(
            saved
                ? L10n.text("Убрать из избранного", "Remove from Favorites")
                : L10n.text("В избранное", "Add to Favorites"))
    }
}
