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
                if let detached = info.detached {
                    LabeledContent(
                        "Активный сигнал",
                        value: detached.current.description + " · " + (detached.current.eotf == 2 ? "HDR10" : "SDR"))
                    Text(DetachedSignal.notice).font(.callout).foregroundStyle(.orange).fixedSize(
                        horizontal: false, vertical: true)
                } else if !device.builtin && info.link == nil {
                    Text(
                        "Нет согласованных данных о текущем формате. Нажмите «Перечитать» после завершения смены режима."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(FrameSetting.allCases, id: \.self) { setting in
                    if let state = info.settings[setting], physical {
                        Toggle(setting.title, isOn: Binding(get: { state }, set: { change(.panel(setting, $0), info) }))
                            .toggleStyle(.switch).disabled(!device.builtin && info.link == nil)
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
                let active = session.active(device, for: eotf)
                let stored = session.stored(device, for: eotf)
                if let color = active?.color ?? stored?.color {
                    HStack {
                        Image(systemName: stored == nil ? "lock" : "lock.fill")
                        VStack(alignment: .leading) {
                            Text("\(eotf == 0 ? "SDR" : "HDR10") · \(color.description)").lineLimit(2)
                            if stored != nil {
                                Text(
                                    active == nil
                                        ? "Сохранено · защита приостановлена" : "Сохранено для следующих запусков"
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if stored == nil {
                            Button("Запомнить…") {
                                guard
                                    confirm(
                                        "Включать защиту после запуска?",
                                        "Через 8 секунд после запуска LumaDeck проверит формат и при необходимости восстановит его автоматически. Чтобы пропустить восстановление, удерживайте Shift при запуске."
                                    )
                                else { return }
                                do { try session.remember(device, for: eotf) } catch {
                                    issue = error.localizedDescription
                                }
                            }
                        }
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
