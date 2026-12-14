import LumaLanguage
import SwiftUI

@MainActor
struct PanelControlsView: View {
    @ObservedObject var controller: LightController
    @ObservedObject var controls: PanelControls
    let id: CGDirectDisplayID
    @State private var minimum = 0.5
    @State private var current: PanelSnapshot?
    @State private var direct: Double?
    @State private var range: ClosedRange<Double>?
    @State private var useXDR = false

    private var floor: Double { controller.minimumBrightness(id) }
    private var level: Double { controller.brightness(id) }

    var body: some View {
        VStack(spacing: 0) {
            if current?.dithering != nil || controller.hasHardware(id) || controller.supportsBoost(id) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        if controller.hasHardware(id) || controller.supportsBoost(id) { combined }
                        if let current { framebuffer(current) }
                        if let error = controls.errors[id] {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.callout).toggleStyle(.switch).controlSize(.small)
                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label(L10n.text("Подсветка и дизеринг", "Backlight & Dithering"), systemImage: "light.max").font(
                        .headline)
                }
            }
        }
        .onAppear { read() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in read() }
        .onChange(of: controller.brightness(id)) { _, _ in read() }
        .onChange(of: controls.levels[id]?.applied) { _, _ in read() }
        .onChange(of: controls.changes[id]?.applied) { _, _ in read() }
    }

    private func read() {
        current = PanelNode.locate(id)?.snapshot
        range = current.flatMap { controls.range($0, id: id) }
        if floor > 0 { minimum = floor }
    }

    @ViewBuilder private var combined: some View {
        let s = controller.settings(id)
        let supports = controller.supportsBoost(id)
        let maximum = supports && (useXDR || s.boost > 1) ? controller.gainLimit(id) : 1
        let actual = min(maximum, s.boost > 1 ? s.boost : level)
        HStack {
            Text(L10n.text("Общая яркость", "Overall brightness")).frame(width: 113, alignment: .leading)
            Slider(
                value: Binding(
                    get: { actual },
                    set: { value in
                        var next = controller.settings(id)
                        next.brightness = min(1, value)
                        next.boost = max(1, value)
                        controller.apply(next, for: id)
                    }), in: 0.01...maximum, step: 0.01
            )
            .accessibilityLabel(L10n.text("Подсветка, затемнение и усиление", "Backlight, dimming, and boost"))
            Text(L10n.text("\(Int((actual * 100).rounded())) %", "\(Int((actual * 100).rounded()))%")).monospacedDigit()
                .frame(width: 60, alignment: .trailing)
        }
        if supports {
            Toggle(
                L10n.text("Продлить шкалу этого экрана за счёт XDR", "Extend the brightness range with XDR"),
                isOn: Binding(
                    get: { useXDR || s.boost > 1 },
                    set: { enabled in
                        useXDR = enabled
                        if !enabled && s.boost > 1 {
                            var next = s
                            next.boost = 1
                            controller.apply(next, for: id)
                        }
                    }))
        }
        if controller.hasHardware(id) {
            Toggle(
                L10n.text(
                    "Ограничить снижение подсветки для уменьшения ШИМ",
                    "Set a minimum backlight level to reduce PWM flicker"),
                isOn: Binding(
                    get: { floor > 0 }, set: { controller.setMinimumBrightness($0 ? minimum : 0, for: id) }))
            if floor > 0 {
                HStack {
                    Text(L10n.text("Мин. подсветка", "Min. backlight")).frame(width: 113, alignment: .leading)
                    Slider(value: $minimum, in: 0.05...1, step: 0.01) { editing in
                        if !editing { controller.setMinimumBrightness(minimum, for: id) }
                    }.accessibilityLabel(L10n.text("Минимум аппаратной яркости", "Minimum hardware brightness"))
                    Text(L10n.text("\(Int((minimum * 100).rounded())) %", "\(Int((minimum * 100).rounded()))%"))
                        .monospacedDigit().frame(width: 60, alignment: .trailing)
                }
                let split = CombinedBrightness(level: level, minimum: floor, extra: s.dimming)
                Text(
                    L10n.text(
                        "Подсветка \(Int((split.hardware * 100).rounded())) % · затемнение \(Int((split.opacity * 100).rounded())) %",
                        "Backlight \(Int((split.hardware * 100).rounded()))% · Dimming \(Int((split.opacity * 100).rounded()))%"
                    )
                )
                .monospacedDigit()
                Text(
                    L10n.text(
                        "Ниже порога LumaDeck затемняет изображение программно. Регулировка в нитах приостановлена. macOS и монитор могут менять подсветку независимо. Порог зависит от панели и не гарантирует устранения мерцания.",
                        "Below this level, LumaDeck dims the image using software and pauses adjustments in nits. macOS and the display can still change the backlight. The best setting varies by panel and may not eliminate flicker."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func framebuffer(_ panel: PanelSnapshot) -> some View {
        if let value = panel.dithering {
            Divider()
            Toggle(
                L10n.text("Временной дизеринг графического процессора", "GPU temporal dithering"),
                isOn: Binding(
                    get: { value },
                    set: { flag in
                        controls.setDither(flag, for: id); read()
                    }))
            Text(
                L10n.text(
                    "При отключении могут появиться полосы на градиентах. Собственный дизеринг панели не меняется. При выходе возвращается исходный выбор драйвера.",
                    "Turning this off may cause banding in gradients. The panel’s own dithering stays the same. LumaDeck restores the original driver setting when you quit."
                )
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LinearGradient(colors: [.black, .white], startPoint: .leading, endPoint: .trailing)
                .frame(height: 22).clipShape(RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel(L10n.text("Градиент для проверки полос", "Gradient for checking color banding"))
        }
        if let reported = panel.level, let cap = panel.cap {
            Divider()
            HStack {
                Text(
                    L10n.text(
                        "По данным драйвера · \(PanelMeter.brightnessLabel(reported)) · лимит \(PanelMeter.brightnessLabel(cap))",
                        "Driver reading · \(PanelMeter.brightnessLabel(reported)) · Limit \(PanelMeter.brightnessLabel(cap))"
                    )
                )
                .monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button(L10n.text("Обновить", "Refresh")) { read() }
            }
            if let range, controller.settings(id).boost <= 1, floor == 0, controller.live.members[id] == nil {
                let initial = min(range.upperBound, max(range.lowerBound, direct ?? reported))
                HStack {
                    Text(L10n.text("Прямое XDR", "Direct XDR"))
                    Slider(value: Binding(get: { initial }, set: { direct = $0 }), in: range, step: 1)
                        .accessibilityLabel(L10n.text("Яркость прямого XDR", "Direct XDR brightness"))
                        .accessibilityValue(PanelMeter.brightnessLabel(initial))
                    Text(PanelMeter.brightnessLabel(initial)).monospacedDigit()
                    Button(L10n.text("Применить", "Apply")) {
                        controls.setDirect(initial, for: id); direct = nil; read()
                    }
                }
                Text(
                    L10n.text(
                        "Экспериментальная прямая регулировка подсветки. Не меняет предел драйвера. При нагреве или внешнем изменении сеанс завершится.",
                        "This experimental control adjusts the backlight directly within the driver’s limits. The session ends if your Mac gets too warm or the brightness changes outside LumaDeck."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if controller.potentialHeadroom(id) > 1 {
                Text(
                    L10n.text(
                        "Прямой режим XDR требует доступного аппаратного запаса выше SDR, выключенной автояркости и отсутствия других методов усиления.",
                        "Direct XDR requires hardware headroom above SDR. Turn off automatic brightness and other brightness boosts first."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if controls.levels[id] != nil {
                Button(L10n.text("Вернуть исходную подсветку", "Restore Original Backlight")) {
                    controls.restoreLevel(id); read()
                }
            }
        }
    }
}
