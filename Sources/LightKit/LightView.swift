import LumaLanguage
import SwiftUI

@MainActor
public struct LightView: View {
    @ObservedObject private var controller: LightController
    private let id: CGDirectDisplayID
    private let adjust: ((Double, WritableKeyPath<LightSettings, Double>) -> Void)?

    private let adjustNits: ((Double) -> Void)?
    private let changePreset: ((Int) -> Void)?
    private let filterTargets: (() -> [CGDirectDisplayID])?

    public init(
        controller: LightController, displayID: CGDirectDisplayID,
        adjust: ((Double, WritableKeyPath<LightSettings, Double>) -> Void)? = nil,
        adjustNits: ((Double) -> Void)? = nil,
        changePreset: ((Int) -> Void)? = nil,
        filterTargets: (() -> [CGDirectDisplayID])? = nil
    ) {
        self.controller = controller
        self.id = displayID
        self.adjust = adjust
        self.adjustNits = adjustNits
        self.changePreset = changePreset
        self.filterTargets = filterTargets
    }

    private var settings: LightSettings { controller.settings(id) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let message = controller.notice(id) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            section(L10n.text("Свет", "Brightness"), symbol: "sun.max") {
                slider(
                    controller.hasHardware(id)
                        ? L10n.text("Яркость", "Brightness") : L10n.text("Яркость ПО", "Software brightness"),
                    \.brightness, 0...1,
                    step: 0.01, value: percent(settings.brightness), showsReset: false)
                slider(
                    L10n.text("Затемнение", "Dimming"), \.dimming, 0...0.9, step: 0.01, value: percent(settings.dimming)
                )

                ScreenshotOptions()
                if controller.supportsBoost(id) {
                    Divider()
                    slider(
                        L10n.text("Усиление XDR", "XDR Boost"), \.boost, 1...controller.gainLimit(id), step: 0.01,
                        value: factor(settings.boost)
                    )
                    Toggle(
                        L10n.text("Поддерживать готовность EDR", "Keep EDR ready"),
                        isOn: Binding(
                            get: { controller.standby(id) }, set: { controller.prepareEDR($0, for: id) })
                    )
                    .toggleStyle(.switch).controlSize(.small)
                    if controller.standby(id) {
                        Text(
                            L10n.text(
                                "Светлая точка в углу запрашивает запас EDR даже при 1,00×. Это ускоряет переход к усилению и расходует энергию.",
                                "A bright dot in the corner requests EDR headroom even at 1.00×. This makes brightness boost respond faster and uses more power."
                            )
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    ReferenceView(model: controller.reference, controller: controller, id: id).id(id)
                    if controller.gainLimit(id) < 2 {
                        HStack {
                            Text(
                                L10n.text("Предел после проверки белого · ", "White test limit · ")
                                    + factor(controller.gainLimit(id)))
                            Button(L10n.text("Снять предел", "Remove Limit")) { controller.setGainLimit(2, for: id) }
                        }.font(.callout)
                    }
                    HStack(spacing: 8) {
                        Label(L10n.text("Эксперимент", "Experimental"), systemImage: "flask")
                        if settings.boost > 1 || controller.standby(id) {
                            Spacer()
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(
                                    L10n.text("Запас EDR сейчас  ", "Current EDR headroom  ")
                                        + factor(controller.availableHeadroom(id))
                                )
                                .monospacedDigit()
                            }
                        }
                    }
                    .font(.callout.weight(.medium))
                    Text(
                        L10n.text(
                            "macOS ограничивает усиление. Оно повышает расход энергии и может исказить цвета HDR. Для точной работы с цветом верните 1,00×.",
                            "macOS limits the boost. Boosting brightness uses more power and may distort HDR colors. For accurate colors, set the boost to 1.00×."
                        )
                    )
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(
                        L10n.text(
                            "Для усиления нужен экран с запасом EDR, Metal и доступной таблицей цвета. Видеоповтор должен быть выключен.",
                            "Brightness boost requires Metal, EDR headroom, and access to the display’s color lookup table. Turn off screen mirroring."
                        )
                    )
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            NativeLightView(controller: controller, id: id, adjustNits: adjustNits, changePreset: changePreset)
            LightingEnvironmentView(model: controller.environment, id: id).id(id)
            PanelControlsView(controller: controller, controls: controller.panelControls, id: id).id(id)

            section(L10n.text("Баланс белого", "White Balance"), symbol: "thermometer.medium") {
                HStack(spacing: 8) {
                    preset(L10n.text("Вечер", "Evening"), kelvin: 3400, color: .orange)
                    preset(L10n.text("Бумага", "Paper"), kelvin: 5000, color: .yellow)
                    preset(L10n.text("Дневной", "Daylight"), kelvin: 6500, color: Color(nsColor: .lightGray))
                    preset(L10n.text("Холодный", "Cool"), kelvin: 8200, color: .cyan)
                }
                slider(
                    L10n.text("Температура", "Temperature"), \.temperature, 2500...9000, step: 50,
                    value: L10n.text("\(Int(settings.temperature)) К", "\(Int(settings.temperature)) K"))
                slider(L10n.text("Оттенок", "Tint"), \.tint, -1...1, step: 0.02, value: percent(settings.tint))
                    .help(
                        L10n.text(
                            "Влево — зеленее, вправо — больше пурпурного",
                            "Move left for more green or right for more magenta"))
            }

            section(L10n.text("Тон и каналы", "Tone & Color Channels"), symbol: "slider.horizontal.3") {
                slider(L10n.text("Гамма", "Gamma"), \.gamma, 0.6...1.8, step: 0.01, value: factor(settings.gamma))
                slider(
                    L10n.text("Контраст", "Contrast"), \.contrast, 0.6...1.5, step: 0.01,
                    value: percent(settings.contrast))
                Divider()
                slider(
                    L10n.text("Красный", "Red"), \.red, 0.5...1.25, step: 0.01, value: percent(settings.red), tint: .red
                )
                slider(
                    L10n.text("Зелёный", "Green"), \.green, 0.5...1.25, step: 0.01, value: percent(settings.green),
                    tint: .green)
                slider(
                    L10n.text("Синий", "Blue"), \.blue, 0.5...1.25, step: 0.01, value: percent(settings.blue),
                    tint: .blue)
                DisclosureGroup(L10n.text("Гамма по каналам", "Gamma by Channel")) {
                    VStack(spacing: 10) {
                        slider(
                            L10n.text("Красный", "Red"), \.redGamma, 0.6...1.8, step: 0.01,
                            value: factor(settings.redGamma), tint: .red)
                        slider(
                            L10n.text("Зелёный", "Green"), \.greenGamma, 0.6...1.8, step: 0.01,
                            value: factor(settings.greenGamma),
                            tint: .green)
                        slider(
                            L10n.text("Синий", "Blue"), \.blueGamma, 0.6...1.8, step: 0.01,
                            value: factor(settings.blueGamma), tint: .blue)
                    }.padding(.vertical, 8)
                }
                Divider()
                Text(
                    L10n.text(
                        "Коррекция использует таблицу цвета macOS. На некоторых Mac драйвер может принять изменения без видимого эффекта.",
                        "Color adjustments use the macOS color lookup table. On some Macs, the driver may accept changes with no visible effect."
                    )
                )
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            LiveFilterView(desktop: controller.live, controller: controller, id: id, targets: filterTargets).id(id)
            DesktopGradeView(profiles: controller.desktopProfiles, controller: controller, id: id).id(id)

            HStack {
                Button(L10n.text("Сбросить цвет", "Reset Color")) {
                    controller.apply(settings.clearingColor(), for: id)
                }
                .disabled(!settings.hasColor)
                Spacer()
                Button(L10n.text("Сбросить все эффекты", "Reset All Effects")) { controller.reset(id) }
                    .help(L10n.text("Аппаратная яркость останется без изменений", "Hardware brightness stays the same"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content)
        -> some View
    {
        GroupBox {
            VStack(alignment: .leading, spacing: 11, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
        } label: {
            Label(title, systemImage: symbol).font(.headline)
        }
    }

    private func binding(_ key: WritableKeyPath<LightSettings, Double>) -> Binding<Double> {
        Binding(
            get: { settings[keyPath: key] },
            set: { value in
                if let adjust {
                    adjust(value, key)
                    return
                }
                var next = settings
                next[keyPath: key] = value
                controller.apply(next, for: id)
            })
    }

    private func slider(
        _ label: String, _ key: WritableKeyPath<LightSettings, Double>,
        _ range: ClosedRange<Double>, step: Double, value: String,
        tint: Color = .accentColor, showsReset: Bool = true
    ) -> some View {
        HStack(spacing: 10) {
            Text(label).frame(width: L10n.isEnglish ? 136 : 113, alignment: .leading)
            Slider(value: binding(key), in: range, step: step)
                .tint(tint)
                .accessibilityLabel(label)
                .accessibilityValue(value)
            Text(value).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 66, alignment: .trailing)
            Button {
                binding(key).wrappedValue = LightSettings()[keyPath: key]
            } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: 16)
            }
            .help(L10n.text("Сбросить «\(label)»", "Reset \(label)"))
            .buttonStyle(.borderless)
            .disabled(!showsReset || abs(settings[keyPath: key] - LightSettings()[keyPath: key]) < 0.0001)
            .opacity(showsReset ? 1 : 0)
            .accessibilityHidden(!showsReset)
        }
    }

    private func preset(_ title: String, kelvin: Double, color: Color) -> some View {
        let active = settings.temperature == kelvin
        return Button {
            binding(\.temperature).wrappedValue = kelvin
        } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .fontWeight(active ? .semibold : .regular)
        }
        .help(L10n.text("\(Int(kelvin)) К", "\(Int(kelvin)) K"))
    }

    private func percent(_ value: Double) -> String {
        L10n.text("\(Int((value * 100).rounded())) %", "\(Int((value * 100).rounded()))%")
    }

    private func factor(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(2))) + "×"
    }
}
