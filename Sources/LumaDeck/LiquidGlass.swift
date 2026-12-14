import SwiftUI

/// Liquid Glass is reserved for navigation, floating controls and feedback.
/// The underlying panes keep flat fills so text and slider tracks stay legible.
extension View {
    @ViewBuilder func floatingPane(radius: CGFloat, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26, *) {
            glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 1))
        }
    }

    @ViewBuilder func glassAction(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    @ViewBuilder func onScenery() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.clear, in: .capsule)
        } else {
            background(.white.opacity(0.13), in: Capsule())
        }
    }
}

struct FloatingGroup<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

struct DeckBackground: View {
    @Environment(\.colorScheme) var theme
    @Environment(\.accessibilityReduceTransparency) var reduce
    var body: some View {
        let dark = theme == .dark
        ZStack {
            Color(rgb: dark ? 0x14171E : 0xF3F6F9)
            if !reduce {
                RadialGradient(
                    colors: [Color(rgb: dark ? 0x125968 : 0x8ADFD5), .clear],
                    center: .init(x: 0.0, y: 0.12), startRadius: 2, endRadius: 410)
                RadialGradient(
                    colors: [Color(rgb: dark ? 0x343760 : 0xC6CEEE), .clear],
                    center: .init(x: 0.03, y: 0.92), startRadius: 0, endRadius: 420)
                RadialGradient(
                    colors: [Color(rgb: dark ? 0x1C3241 : 0xDDEEF7), .clear],
                    center: .topTrailing, startRadius: 2, endRadius: 460)
            }
        }.ignoresSafeArea()
    }
}
