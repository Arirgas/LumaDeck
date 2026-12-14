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

            section("Свет", symbol: "sun.max") {
                slider(
                    controller.hasHardware(id) ? "Яркость" : "Яркость ПО", \.brightness, 0...1,
                    step: 0.01, value: percent(settings.brightness), showsReset: false)
                slider("Затемнение", \.dimming, 0...0.9, step: 0.01, value: percent(settings.dimming))

                ScreenshotOptions()
                if controller.supportsBoost(id) {
                    Divider()
                    slider(
                        "Усиление XDR", \.boost, 1...controller.gainLimit(id), step: 0.01, value: factor(settings.boost)
                    )
                    Toggle(
                        "Поддерживать готовность EDR",
                        isOn: Binding(
                            get: { controller.standby(id) }, set: { controller.prepareEDR($0, for: id) })
                    )
                    .toggleStyle(.switch).controlSize(.small)
                    if controller.standby(id) {
                        Text(
                            "Светлая точка в углу запрашивает запас EDR даже при 1,00×. Это ускоряет переход к усилению и расходует энергию."
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    ReferenceView(model: controller.reference, controller: controller, id: id).id(id)
                    if controller.gainLimit(id) < 2 {
                        HStack {
                            Text("Предел после проверки белого · " + factor(controller.gainLimit(id)))
                            Button("Снять предел") { controller.setGainLimit(2, for: id) }
                        }.font(.callout)
                    }
                    HStack(spacing: 8) {
                        Label("Эксперимент", systemImage: "flask")
                        if settings.boost > 1 || controller.standby(id) {
                            Spacer()
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text("Запас EDR сейчас  " + factor(controller.availableHeadroom(id)))
                                    .monospacedDigit()
                            }
                        }
                    }
                    .font(.callout.weight(.medium))
                    Text(
                        "macOS ограничивает усиление. Оно повышает расход энергии и может исказить цвета HDR. Для точной работы с цветом верните 1,00×."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(
                        "Для усиления нужен экран с запасом EDR, Metal и доступной таблицей цвета. Видеоповтор должен быть выключен."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            NativeLightView(controller: controller, id: id, adjustNits: adjustNits, changePreset: changePreset)
            LightingEnvironmentView(model: controller.environment, id: id).id(id)
            PanelControlsView(controller: controller, controls: controller.panelControls, id: id).id(id)

            section("Баланс белого", symbol: "thermometer.medium") {
                HStack(spacing: 8) {
                    preset("Вечер", kelvin: 3400, color: .orange)
                    preset("Бумага", kelvin: 5000, color: .yellow)
                    preset("Дневной", kelvin: 6500, color: Color(nsColor: .lightGray))
                    preset("Холодный", kelvin: 8200, color: .cyan)
                }
                slider("Температура", \.temperature, 2500...9000, step: 50, value: "\(Int(settings.temperature)) К")
                slider("Оттенок", \.tint, -1...1, step: 0.02, value: percent(settings.tint))
                    .help("Влево — зеленее, вправо — больше пурпурного")
            }

            section("Тон и каналы", symbol: "slider.horizontal.3") {
                slider("Гамма", \.gamma, 0.6...1.8, step: 0.01, value: factor(settings.gamma))
                slider("Контраст", \.contrast, 0.6...1.5, step: 0.01, value: percent(settings.contrast))
                Divider()
                slider("Красный", \.red, 0.5...1.25, step: 0.01, value: percent(settings.red), tint: .red)
                slider("Зелёный", \.green, 0.5...1.25, step: 0.01, value: percent(settings.green), tint: .green)
                slider("Синий", \.blue, 0.5...1.25, step: 0.01, value: percent(settings.blue), tint: .blue)
                DisclosureGroup("Гамма по каналам") {
                    VStack(spacing: 10) {
                        slider(
                            "Красный", \.redGamma, 0.6...1.8, step: 0.01, value: factor(settings.redGamma), tint: .red)
                        slider(
                            "Зелёный", \.greenGamma, 0.6...1.8, step: 0.01, value: factor(settings.greenGamma),
                            tint: .green)
                        slider(
                            "Синий", \.blueGamma, 0.6...1.8, step: 0.01, value: factor(settings.blueGamma), tint: .blue)
                    }.padding(.vertical, 8)
                }
                Divider()
                Text(
                    "Коррекция использует таблицу цвета macOS. На некоторых Mac драйвер может принять изменения без видимого эффекта."
                )
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            LiveFilterView(desktop: controller.live, controller: controller, id: id, targets: filterTargets).id(id)
            DesktopGradeView(profiles: controller.desktopProfiles, controller: controller, id: id).id(id)

            HStack {
                Button("Сбросить цвет") { controller.apply(settings.clearingColor(), for: id) }
                    .disabled(!settings.hasColor)
                Spacer()
                Button("Сбросить все эффекты") { controller.reset(id) }
                    .help("Аппаратная яркость останется без изменений")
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
            Text(label).frame(width: 113, alignment: .leading)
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
            .help("Сбросить «\(label)»")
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
        .help("\(Int(kelvin)) К")
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded())) %" }

    private func factor(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "ru_RU")).precision(.fractionLength(2))) + "×"
    }
}
