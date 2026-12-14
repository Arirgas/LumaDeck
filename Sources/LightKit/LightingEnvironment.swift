import LumaLanguage
import AppKit
import LightBridge
import SwiftUI

struct RoomCurve: Equatable {
    var maximumDimming = 0.4
    var daytimeLux = 250.0

    /// A logarithmic response covers both a dark room and a bright office.
    /// No reading is a fail-open condition, distinct from zero lux.
    func dimming(lux: Double?) -> Double {
        guard let lux, lux.isFinite, lux >= 0, daytimeLux.isFinite, daytimeLux >= 1,
            maximumDimming.isFinite
        else { return 0 }
        let fraction = 1 - log1p(min(lux, daytimeLux)) / log1p(daytimeLux)
        return min(0.8, max(0, maximumDimming)) * fraction
    }

    static func combined(_ base: Double, _ ambient: Double) -> Double {
        min(0.94, max(0, 1 - (1 - base) * (1 - ambient)))
    }
}

/// One transition for all HDR outputs. A user override while HDR is active
/// explicitly releases ownership until the last HDR screen leaves.
struct HDRColorHold {
    private(set) var active = false
    private(set) var owned: Set<String> = []
    private var nightMode: Int?

    mutating func change(_ on: Bool, values: [String: NSNumber], apply: (String, Bool) -> Bool) -> Bool {
        guard active != on else { return true }
        active = on
        var success = true
        for key in ["tone", "night"] {
            if on, values[key]?.boolValue == true {
                if apply(key, false) {
                    owned.insert(key)
                    if key == "night" { nightMode = values["nightMode"]?.intValue }
                } else {
                    success = false
                }
            } else if !on, owned.remove(key) != nil {
                guard let now = values[key]?.boolValue else { success = false; continue }
                guard !now else { continue }
                if key == "night", nightMode != values["nightMode"]?.intValue { continue }
                if !apply(key, true) { success = false }
            }
        }
        return success
    }

    mutating func release(_ key: String) { owned.remove(key) }
}

@MainActor
final class LightingEnvironment: ObservableObject {
    typealias ID = CGDirectDisplayID
    @Published private(set) var lux: Double?
    @Published private(set) var curves: [ID: RoomCurve] = [:]
    @Published private(set) var hdrEnabled = false
    @Published private(set) var holding = false
    @Published var warning: String?
    var applyDimming: ((ID, Double) -> Void)?
    var controlsChanged: (() -> Void)?
    private var viewers = Set<UUID>()
    private var task: Task<Void, Never>?
    private var hold = HDRColorHold()
    private var filtered: Double?

    func visible(_ token: UUID, _ yes: Bool) {
        if yes { viewers.insert(token) } else { viewers.remove(token) }
        reconcile()
    }

    func setCurve(_ curve: RoomCurve?, id: ID) {
        curves[id] = curve
        applyDimming?(id, curve?.dimming(lux: filtered) ?? 0)
        reconcile()
    }

    func setHDR(_ enabled: Bool) {
        hdrEnabled = enabled
        warning = nil
        updateHDR()
        reconcile()
    }

    func release(_ key: String) { hold.release(key) }

    func clear(_ id: ID) {
        if curves[id] != nil { setCurve(nil, id: id) }
    }

    func reset() {
        for id in Array(curves.keys) { clear(id) }
        if hdrEnabled || hold.active { setHDR(false) }
    }

    private func reconcile() {
        if curves.isEmpty && viewers.isEmpty && !hdrEnabled {
            task?.cancel()
            task = nil
            filtered = nil
            lux = nil
            return
        }
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                if self?.curves.isEmpty == false || self?.viewers.isEmpty == false {
                    let sample = await Task.detached(priority: .utility) { LLAmbientLux()?.doubleValue }.value
                    guard !Task.isCancelled else { return }
                    self?.receive(sample)
                }
                self?.updateHDR()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func receive(_ sample: Double?) {
        lux = sample
        if let sample { filtered = filtered.map { $0 * 0.65 + sample * 0.35 } ?? sample } else { filtered = nil }
        for (id, curve) in curves { applyDimming?(id, curve.dimming(lux: filtered)) }
    }

    private func updateHDR() {
        guard hdrEnabled || hold.active else { return }
        let active =
            hdrEnabled
            && NSScreen.screens.contains { screen in
                guard let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value else {
                    return false
                }
                return LLExternalHDR(id)?.boolValue == true
            }
        guard active != hold.active else { return }
        let values = LLSystemValues(CGMainDisplayID())
        let ok = hold.change(active, values: values) { key, requested in
            key == "tone" ? LLSetTrueTone(requested) : LLSetNightShift(requested)
        }
        holding = active
        warning =
            ok
            ? nil
            : L10n.text(
                "Проверьте True Tone и Night Shift в настройках дисплея. Не все параметры доступны.",
                "Check True Tone and Night Shift in Displays settings. Some options are unavailable.")
        controlsChanged?()
    }
}

@MainActor
struct LightingEnvironmentView: View {
    @ObservedObject var model: LightingEnvironment
    let id: CGDirectDisplayID
    @State private var token = UUID()

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if let lux = model.lux {
                    HStack {
                        Text(L10n.text("Освещённость у датчика Mac", "Ambient light at the Mac’s sensor"))
                        Spacer()
                        Text(
                            lux.formatted(
                                .number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(1)))
                                + L10n.text(" лк", " lx")
                        ).monospacedDigit()
                    }
                }
                if model.lux != nil || model.curves[id] != nil {
                    Toggle(
                        L10n.text("Затемнять этот экран при слабом свете", "Dim this display in low light"),
                        isOn: Binding(
                            get: { model.curves[id] != nil },
                            set: { model.setCurve($0 ? RoomCurve() : nil, id: id) }))
                    if let curve = model.curves[id] {
                        HStack {
                            Text(L10n.text("В темноте", "In darkness")).frame(width: 110, alignment: .leading)
                            Slider(value: parameter(\.maximumDimming), in: 0...0.8, step: 0.01).accessibilityLabel(
                                L10n.text("Максимум затемнения", "Maximum dimming"))
                            Text(
                                L10n.text(
                                    "\(Int((100*curve.maximumDimming).rounded())) %",
                                    "\(Int((100*curve.maximumDimming).rounded()))%")
                            ).monospacedDigit().frame(
                                width: 74, alignment: .trailing)
                        }
                        HStack {
                            Text(L10n.text("Без затемнения", "No dimming")).frame(width: 110, alignment: .leading)
                            Slider(value: parameter(\.daytimeLux), in: 10...2000, step: 10).accessibilityLabel(
                                L10n.text("Яркая комната", "Bright room"))
                            Text(L10n.text("\(Int(curve.daytimeLux)) лк", "\(Int(curve.daytimeLux)) lx"))
                                .monospacedDigit().frame(width: 74, alignment: .trailing)
                        }
                        Text(
                            model.lux == nil
                                ? L10n.text(
                                    "Датчик недоступен. Затемнение по освещённости приостановлено.",
                                    "Ambient dimming is paused because the light sensor is unavailable.")
                                : L10n.text(
                                    "Дополнительное программное затемнение без регулировки подсветки.",
                                    "Adds software dimming without changing the backlight.")
                        )
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                }
                Toggle(
                    L10n.text(
                        "При внешнем HDR временно отключать True Tone и Night Shift",
                        "Pause True Tone and Night Shift when external displays use HDR"),
                    isOn: Binding(get: { model.hdrEnabled }, set: { model.setHDR($0) }))
                if model.hdrEnabled {
                    Text(
                        model.holding
                            ? L10n.text(
                                "Активен HDR. Прежние настройки вернутся после выключения HDR на всех внешних дисплеях.",
                                "HDR is on. LumaDeck will restore the previous settings when HDR is off on all external displays."
                            )
                            : L10n.text(
                                "Правило действует для всего Mac до сна или выхода из приложения.",
                                "This rule applies to your entire Mac until it goes to sleep or you quit LumaDeck.")
                    )
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let warning = model.warning {
                    Text(warning).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout).toggleStyle(.switch).controlSize(.small)
            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(
                L10n.text("Освещение и внешний HDR", "Ambient Light & External HDR"),
                systemImage: "sun.max.trianglebadge.exclamationmark"
            ).font(.headline)
        }
        .onAppear { model.visible(token, true) }
        .onDisappear { model.visible(token, false) }
    }

    private func parameter(_ path: WritableKeyPath<RoomCurve, Double>) -> Binding<Double> {
        Binding(
            get: { (model.curves[id] ?? RoomCurve())[keyPath: path] },
            set: { value in
                guard var item = model.curves[id] else { return }
                item[keyPath: path] = value
                model.setCurve(item, id: id)
            })
    }
}
