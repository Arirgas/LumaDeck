import LumaLanguage
import AppKit
import LightBridge
import SwiftUI

/// The macOS slider is perceptual. Map the independent, linear backlight value
/// through the active preset's SDR white instead of multiplying the slider percent.
struct PanelMeter: Equatable {
    let range: ClosedRange<Double>
    let reference: Double
    let level: Double

    init?(_ info: [String: NSNumber]) {
        guard info["PresetHostDisableUserAdjustments"]?.boolValue != true,
            let reference = info["PresetMaxSDRLuminance"]?.doubleValue,
            let maximum = info["PresetHostMaxSliderBrightness"]?.doubleValue,
            let minimum = info["PresetHostMinSliderBrightness"]?.doubleValue,
            let linear = info["linear"]?.doubleValue,
            (5...10000).contains(reference), (0...10000).contains(minimum),
            (0...10000).contains(maximum), (0...2).contains(linear)
        else { return nil }
        // Never request linear > 1. HDR highlights and ambient-only boost are separate.
        let upper = min(reference, maximum), lower = max(1, minimum)
        guard upper > lower else { return nil }
        self.reference = reference
        range = lower...upper
        level = linear * reference
    }

    static func brightnessLabel(_ value: Double) -> String {
        let n = Int(value.rounded())
        return L10n.text("\(n) нит", n == 1 ? "1 nit" : "\(n) nits")
    }

    func linear(for value: Double) -> Float? {
        guard value.isFinite else { return nil }
        return Float(min(range.upperBound, max(range.lowerBound, value)) / reference)
    }
}

extension LightController {
    public func nits(_ id: CGDirectDisplayID) -> Double? {
        guard hasHardware(id) else { return nil }
        return PanelMeter(LLPanelValues(id))?.level
    }

    public func nitsRange(_ id: CGDirectDisplayID) -> ClosedRange<Double>? {
        guard hasHardware(id) else { return nil }
        return PanelMeter(LLPanelValues(id))?.range
    }

    @discardableResult
    public func setNits(_ value: Double, for id: CGDirectDisplayID) -> Bool {
        guard hasHardware(id), minimumBrightness(id) == 0, let level = PanelMeter(LLPanelValues(id))?.linear(for: value)
        else { return false }
        panelControls.restoreLevel(id)
        guard LLSetLinear(id, level) else { return false }
        refresh()
        return true
    }

    public func autoBrightness(_ id: CGDirectDisplayID) -> Bool? { LLSystemValues(id)["ambient"]?.boolValue }
    public func trueTone() -> Bool? { LLSystemValues(CGMainDisplayID())["tone"]?.boolValue }
    public func nightShift() -> Bool? { LLSystemValues(CGMainDisplayID())["night"]?.boolValue }
    public func nightStrength() -> Double? { LLSystemValues(CGMainDisplayID())["strength"]?.doubleValue }

    @discardableResult public func setAutoBrightness(_ value: Bool, for id: CGDirectDisplayID) -> Bool {
        guard autoBrightness(id) != nil else { return false }
        return LLSetAmbient(id, value)
    }
    @discardableResult public func setTrueTone(_ value: Bool) -> Bool {
        guard trueTone() != nil else { return false }
        let changed = LLSetTrueTone(value)
        if changed { environment.release("tone") }
        return changed
    }
    @discardableResult public func setNightShift(_ value: Bool) -> Bool {
        guard nightShift() != nil else { return false }
        let changed = LLSetNightShift(value)
        if changed { environment.release("night") }
        return changed
    }
    @discardableResult public func setNightStrength(_ value: Double) -> Bool {
        guard (0...1).contains(value), nightStrength() != nil else { return false }
        return LLSetNightStrength(Float(value))
    }
}

@MainActor
struct NativeLightView: View {
    @ObservedObject var controller: LightController
    let id: CGDirectDisplayID
    let adjustNits: ((Double) -> Void)?
    let changePreset: ((Int) -> Void)?
    @State private var choices: [String: NSNumber] = [:]
    @State private var values: [String: NSNumber] = [:]
    @State private var info: [String: NSNumber] = [:]
    @State private var pendingNits: Double?
    @State private var pendingStrength: Double?
    @State private var message: String?
    @State private var check: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let meter = PanelMeter(info) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        let displayed = pendingNits ?? meter.level
                        HStack(spacing: 10) {
                            Text(L10n.text("Яркость SDR", "SDR brightness")).frame(width: 113, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: {
                                        min(meter.range.upperBound, max(meter.range.lowerBound, displayed))
                                    }, set: { pendingNits = $0 }), in: meter.range, step: 1
                            ) { editing in
                                guard !editing, let value = pendingNits else { return }
                                pendingNits = nil
                                if let adjustNits {
                                    adjustNits(value)
                                    verify(true)
                                } else {
                                    verify(controller.setNits(value, for: id))
                                }
                            }.accessibilityLabel(L10n.text("Целевая яркость в нитах", "Target brightness in nits"))
                                .disabled(
                                    controller.minimumBrightness(id) > 0
                                )
                                .accessibilityValue(PanelMeter.brightnessLabel(displayed))
                            Text("≈ " + PanelMeter.brightnessLabel(displayed)).monospacedDigit()
                                .frame(width: 94, alignment: .trailing)
                        }
                        HStack {
                            Text(
                                L10n.text(
                                    "Шкала \(Int(meter.range.lowerBound))–\(Int(meter.range.upperBound)) нит",
                                    "Range \(Int(meter.range.lowerBound))–\(Int(meter.range.upperBound)) nits"))
                            if let hdr = info["PresetMaxHDRLuminance"]?.intValue, hdr > 0 {
                                Spacer()
                                Text(L10n.text("Предел HDR пресета  \(hdr) нит", "Preset HDR limit  \(hdr) nits"))
                            }
                        }.font(.callout.weight(.medium))
                        if let changePreset, let xdr = choices["xdr"]?.intValue,
                            let peak = choices["xdrMax"]?.intValue,
                            let active = info["PresetMaxHDRLuminance"]?.intValue
                        {
                            HStack {
                                if active < peak {
                                    Button(
                                        L10n.text(
                                            "Выбрать пресет XDR · до \(peak) нит HDR",
                                            "Use XDR Preset · Up to \(peak) nits in HDR")
                                    ) { changePreset(xdr) }
                                } else if let sdr = choices["sdr"]?.intValue, let limit = choices["sdrMax"]?.intValue {
                                    Button(
                                        L10n.text("Выбрать пресет SDR · \(limit) нит", "Use SDR Preset · \(limit) nits")
                                    ) { changePreset(sdr) }
                                }
                            }
                            Text(
                                L10n.text(
                                    "Пиковая яркость пресета XDR доступна для HDR-контента. Предел рабочего стола указан на шкале SDR.",
                                    "The XDR preset’s peak brightness is available for HDR content. The SDR range shows the maximum desktop brightness."
                                )
                            )
                            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(
                            L10n.text(
                                "Оценка по линейному уровню подсветки и пресету Apple. Программные фильтры, затемнение и усиление XDR не учитываются.",
                                "Estimated from the linear backlight level and Apple display preset. The estimate excludes software filters, dimming, and XDR Boost."
                            )
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }.padding(9)
                } label: {
                    Label(L10n.text("Яркость в нитах", "Brightness in Nits"), systemImage: "sun.max.fill").font(
                        .headline)
                }
            }
            if !values.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 11) {
                        if values["ambient"] != nil {
                            toggle(
                                L10n.text(
                                    "Автояркость этого дисплея", "Automatically adjust brightness on this display"),
                                key: "ambient"
                            ) { LLSetAmbient(id, $0) }
                        }
                        if values["tone"] != nil {
                            toggle("True Tone", key: "tone", setter: controller.setTrueTone)
                        }
                        if values["night"] != nil {
                            toggle("Night Shift", key: "night", setter: controller.setNightShift)
                        }
                        if let strength = values["strength"]?.doubleValue {
                            let shown = pendingStrength ?? strength
                            HStack {
                                Text(L10n.text("Теплота Night Shift", "Night Shift warmth"))
                                Slider(value: Binding(get: { shown }, set: { pendingStrength = $0 }), in: 0...1) {
                                    editing in
                                    guard !editing, let value = pendingStrength else { return }
                                    pendingStrength = nil
                                    verify(LLSetNightStrength(Float(value)))
                                }.accessibilityLabel(L10n.text("Теплота Night Shift", "Night Shift warmth"))
                                Text(L10n.text("\(Int((shown*100).rounded())) %", "\(Int((shown*100).rounded()))%"))
                                    .monospacedDigit().frame(
                                        width: 52, alignment: .trailing)
                            }
                        }
                        Text(
                            L10n.text(
                                "True Tone и Night Shift меняются для всего Mac и сохраняются после выхода. Расписание Night Shift остаётся в силе.",
                                "True Tone and Night Shift apply to your entire Mac and stay set when you quit. Your Night Shift schedule still applies."
                            )
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                } label: {
                    Label(L10n.text("Адаптация к освещению", "Ambient Light Adjustments"), systemImage: "sun.horizon")
                        .font(.headline)
                }
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
        }
        .onAppear { read() }
        .onChange(of: controller.environment.holding) { _, _ in verify(true) }
        .onChange(of: id) { _, _ in
            check?.cancel()
            pendingNits = nil
            pendingStrength = nil
            message = nil
            read()
        }
        .onDisappear { check?.cancel() }
        .onChange(of: controller.brightness(id)) { _, _ in info = LLPanelValues(id) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in read() }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        ) { _ in read() }
    }

    private func toggle(_ title: String, key: String, setter: @escaping (Bool) -> Bool) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { values[key]?.boolValue == true },
                set: { enabled in
                    let success = setter(enabled)
                    if success { values[key] = NSNumber(value: enabled) }
                    verify(success, expected: (key, enabled))
                }))
    }

    private func read() {
        values = LLSystemValues(id)
        info = LLPanelValues(id)
        choices = LLPresetChoices(id)
    }

    private func verify(_ success: Bool, expected: (String, Bool)? = nil) {
        check?.cancel()
        let failure = L10n.text(
            "macOS не применила настройку. Проверьте режим дисплея и доступность управления.",
            "macOS couldn’t apply the setting. Check whether the current display mode supports this control.")
        message = success ? nil : failure
        check = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            read()
            controller.refresh()
            if let expected, values[expected.0]?.boolValue != expected.1 { message = failure }
        }
    }
}
