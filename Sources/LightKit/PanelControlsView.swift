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
                    Label("Подсветка и дизеринг", systemImage: "light.max").font(.headline)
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
            Text("Общая яркость").frame(width: 113, alignment: .leading)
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
            .accessibilityLabel("Подсветка, затемнение и усиление")
            Text("\(Int((actual * 100).rounded())) %").monospacedDigit().frame(width: 60, alignment: .trailing)
        }
        if supports {
            Toggle(
                "Продлить шкалу этого экрана за счёт XDR",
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
                "Ограничить снижение подсветки для уменьшения ШИМ",
                isOn: Binding(
                    get: { floor > 0 }, set: { controller.setMinimumBrightness($0 ? minimum : 0, for: id) }))
            if floor > 0 {
                HStack {
                    Text("Мин. подсветка").frame(width: 113, alignment: .leading)
                    Slider(value: $minimum, in: 0.05...1, step: 0.01) { editing in
                        if !editing { controller.setMinimumBrightness(minimum, for: id) }
                    }.accessibilityLabel("Минимум аппаратной яркости")
                    Text("\(Int((minimum * 100).rounded())) %").monospacedDigit().frame(width: 60, alignment: .trailing)
                }
                let split = CombinedBrightness(level: level, minimum: floor, extra: s.dimming)
                Text(
                    "Подсветка \(Int((split.hardware * 100).rounded())) % · затемнение \(Int((split.opacity * 100).rounded())) %"
                )
                .monospacedDigit()
                Text(
                    "Ниже порога LumaDeck затемняет изображение программно. Регулировка в нитах приостановлена. macOS и монитор могут менять подсветку независимо. Порог зависит от панели и не гарантирует устранения мерцания."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func framebuffer(_ panel: PanelSnapshot) -> some View {
        if let value = panel.dithering {
            Divider()
            Toggle(
                "Временной дизеринг графического процессора",
                isOn: Binding(
                    get: { value },
                    set: { flag in
                        controls.setDither(flag, for: id); read()
                    }))
            Text(
                "При отключении могут появиться полосы на градиентах. Собственный дизеринг панели не меняется. При выходе возвращается исходный выбор драйвера."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LinearGradient(colors: [.black, .white], startPoint: .leading, endPoint: .trailing)
                .frame(height: 22).clipShape(RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("Градиент для проверки полос")
        }
        if let reported = panel.level, let cap = panel.cap {
            Divider()
            HStack {
                Text("По данным драйвера · \(Int(reported.rounded())) нит · лимит \(Int(cap.rounded())) нит")
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Обновить") { read() }
            }
            if let range, controller.settings(id).boost <= 1, floor == 0, controller.live.members[id] == nil {
                let initial = min(range.upperBound, max(range.lowerBound, direct ?? reported))
                HStack {
                    Text("Прямое XDR")
                    Slider(value: Binding(get: { initial }, set: { direct = $0 }), in: range, step: 1)
                    Text("\(Int(initial.rounded())) нит").monospacedDigit()
                    Button("Применить") {
                        controls.setDirect(initial, for: id); direct = nil; read()
                    }
                }
                Text(
                    "Экспериментальная прямая регулировка подсветки. Не меняет предел драйвера. При нагреве или внешнем изменении сеанс завершится."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if controller.potentialHeadroom(id) > 1 {
                Text(
                    "Прямой режим XDR требует доступного аппаратного запаса выше SDR, выключенной автояркости и отсутствия других методов усиления."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if controls.levels[id] != nil {
                Button("Вернуть исходную подсветку") {
                    controls.restoreLevel(id); read()
                }
            }
        }
    }
}
