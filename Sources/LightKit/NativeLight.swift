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
                            Text("Яркость SDR").frame(width: 113, alignment: .leading)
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
                            }.accessibilityLabel("Целевая яркость в нитах").disabled(
                                controller.minimumBrightness(id) > 0)
                            Text("≈ \(Int(displayed.rounded())) нит").monospacedDigit()
                                .frame(width: 94, alignment: .trailing)
                        }
                        HStack {
                            Text("Шкала \(Int(meter.range.lowerBound))–\(Int(meter.range.upperBound)) нит")
                            if let hdr = info["PresetMaxHDRLuminance"]?.intValue, hdr > 0 {
                                Spacer()
                                Text("Предел HDR пресета  \(hdr) нит")
                            }
                        }.font(.callout.weight(.medium))
                        if let changePreset, let xdr = choices["xdr"]?.intValue,
                            let peak = choices["xdrMax"]?.intValue,
                            let active = info["PresetMaxHDRLuminance"]?.intValue
                        {
                            HStack {
                                if active < peak {
                                    Button("Выбрать пресет XDR · до \(peak) нит HDR") { changePreset(xdr) }
                                } else if let sdr = choices["sdr"]?.intValue, let limit = choices["sdrMax"]?.intValue {
                                    Button("Выбрать пресет SDR · \(limit) нит") { changePreset(sdr) }
                                }
                            }
                            Text(
                                "Пиковая яркость пресета XDR доступна для HDR-контента. Предел рабочего стола указан на шкале SDR."
                            )
                            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(
                            "Оценка по линейному уровню подсветки и пресету Apple. Программные фильтры, затемнение и усиление XDR не учитываются."
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }.padding(9)
                } label: {
                    Label("Яркость в нитах", systemImage: "sun.max.fill").font(.headline)
                }
            }
            if !values.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 11) {
                        if values["ambient"] != nil {
                            toggle("Автояркость этого дисплея", key: "ambient") { LLSetAmbient(id, $0) }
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
                                Text("Теплота Night Shift")
                                Slider(value: Binding(get: { shown }, set: { pendingStrength = $0 }), in: 0...1) {
                                    editing in
                                    guard !editing, let value = pendingStrength else { return }
                                    pendingStrength = nil
                                    verify(LLSetNightStrength(Float(value)))
                                }.accessibilityLabel("Теплота Night Shift")
                                Text("\(Int((shown*100).rounded())) %").monospacedDigit().frame(
                                    width: 52, alignment: .trailing)
                            }
                        }
                        Text(
                            "True Tone и Night Shift меняются для всего Mac и сохраняются после выхода. Расписание Night Shift остаётся в силе."
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                } label: {
                    Label("Адаптация к освещению", systemImage: "sun.horizon").font(.headline)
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
        let failure = "macOS не применила настройку. Проверьте режим дисплея и доступность управления."
        message = success ? nil : failure
        check = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            read()
            controller.refresh()
            if let expected, values[expected.0]?.boolValue != expected.1 { message = failure }
        }
    }
}
