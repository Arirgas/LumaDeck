import SwiftUI

@MainActor struct SignalControls: View {
    let device: OverrideDevice
    @Binding var signal: SignalInfo?
    let physical: Bool
    @ObservedObject private var session = SignalSession.shared
    @State private var response: String?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let info = signal {
                if let link = info.link {
                    LabeledContent("Активный сигнал", value: link.current.description)
                    LabeledContent("Частота", value: link.vrr ? "Переменная" : "Фиксированная")
                    if physical, !link.choices.isEmpty {
                        HStack {
                            Menu("Выбрать формат…") {
                                ForEach([0, 2], id: \.self) { transfer in
                                    let matches = link.choices.filter { $0.color.eotf == transfer }
                                    if !matches.isEmpty {
                                        Section(transfer == 0 ? "SDR" : "HDR10") {
                                            ForEach(matches) { mode in
                                                Button {
                                                    change(.mode(mode), info)
                                                } label: {
                                                    if mode == link.current {
                                                        Label(mode.color.description, systemImage: "checkmark")
                                                    } else {
                                                        Text(mode.color.description)
                                                    }
                                                }
                                                .disabled(mode == link.current)
                                            }
                                        }
                                    }
                                }
                            }.fixedSize().disabled(link.choices.count < 2)
                            Spacer()
                            if session.active(device, for: link.current.color.eotf) == nil {
                                Button("Защитить \(link.current.color.eotf == 0 ? "SDR" : "HDR10")…") {
                                    protect(info)
                                }
                            }
                        }
                        Text(
                            "Совпали параметры QuartzCore и драйвера. При смене режима изображение может временно исчезнуть."
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Нет подтверждённых режимов для безопасной смены формата с откатом.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                ForEach(FrameSetting.allCases, id: \.self) { setting in
                    if let state = info.settings[setting], physical {
                        Toggle(setting.title, isOn: Binding(get: { state }, set: { change(.panel(setting, $0), info) }))
                            .toggleStyle(.switch)
                    }
                }
                if info.settings[.dither] != nil {
                    Text(
                        "Дизеринг меняет обработку сигнала на Mac. Панель может дополнительно применять собственную коррекцию."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach([0, 2], id: \.self) { eotf in
                if let rule = session.active(device, for: eotf) {
                    HStack {
                        Image(systemName: "lock")
                        Text("\(eotf == 0 ? "SDR" : "HDR10") · \(rule.color.description)").lineLimit(2)
                        Spacer()
                        Button("Снять защиту") {
                            session.remove(device, eotf: eotf)
                            response = nil
                        }
                    }
                }
            }
            if session.busy { ProgressView("Проверка изменения…").controlSize(.small) }
            if let issue { Text(issue).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let response { Text(response).font(.callout).foregroundStyle(.secondary) }
            if let status = session.status[device.uuid] { Text(status).font(.callout).foregroundStyle(.secondary) }
        }
        .disabled(session.busy)
        .onChange(of: session.revision) { _, _ in
            signal = SignalInfo.read(for: device)
        }
    }

    private func confirm(_ title: String, _ message: String) -> Bool {
        let prompt = NSAlert()
        prompt.messageText = title
        prompt.informativeText = message
        prompt.alertStyle = .warning
        prompt.addButton(withTitle: "Отмена")
        prompt.addButton(withTitle: "Продолжить")
        return prompt.runModal() == .alertSecondButtonReturn
    }

    private func change(_ value: SignalValue, _ info: SignalInfo) {
        let old = value.previous(in: info)?.description ?? ""
        guard
            confirm(
                "Проверить изменение сигнала?",
                "Сейчас — \(old).\nЗапрос — \(value.description).\n\nЭто недокументированная функция драйвера. Экран может погаснуть. Подтвердите результат за 20 секунд, иначе приложение попробует вернуть прежнее состояние. Если связь пропадёт, переподключите дисплей."
            )
        else { return }
        issue = nil
        response = nil
        Task { @MainActor in
            do { response = try await session.apply(value, device: device, baseline: info) } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func protect(_ info: SignalInfo) {
        guard let link = info.link,
            confirm(
                "Сохранять формат до выхода из LumaDeck?",
                "\(link.current.description)\n\nПриложение будет проверять формат каждые 8 секунд и автоматически восстанавливать его на том же дисплее и развёртке. Изображение может кратко исчезать. Защита SDR и HDR10 действует раздельно."
            )
        else { return }
        issue = nil
        response = nil
        do { try session.protect(device, baseline: info) } catch { issue = error.localizedDescription }
    }
}
