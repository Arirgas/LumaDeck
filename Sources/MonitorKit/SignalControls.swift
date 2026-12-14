import LumaLanguage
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
                    LabeledContent(L10n.text("Активный сигнал", "Active Signal"), value: link.current.description)
                    LabeledContent(
                        L10n.text("Частота", "Refresh Rate"),
                        value: link.vrr ? L10n.text("Переменная", "Variable") : L10n.text("Фиксированная", "Fixed"))
                    if physical, !link.choices.isEmpty {
                        HStack {
                            Menu(L10n.text("Выбрать формат…", "Choose Format…")) {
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
                                Button(
                                    L10n.text(
                                        "Защитить \(link.current.color.eotf == 0 ? "SDR" : "HDR10")…",
                                        "Protect \(link.current.color.eotf == 0 ? "SDR" : "HDR10")…")
                                ) {
                                    protect(info)
                                }
                            }
                        }
                        Text(
                            L10n.text(
                                "Совпали параметры QuartzCore и драйвера. При смене режима изображение может временно исчезнуть.",
                                "QuartzCore and the driver report matching settings. The screen may briefly go blank when you switch modes."
                            )
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(
                            L10n.text(
                                "Нет подтверждённых режимов для безопасной смены формата с откатом.",
                                "No verified formats are available for switching with automatic rollback.")
                        )
                        .foregroundStyle(.secondary).font(.callout)
                    }
                }
                if let detached = info.detached {
                    LabeledContent(
                        L10n.text("Активный сигнал", "Active Signal"),
                        value: detached.current.description + " · " + (detached.current.eotf == 2 ? "HDR10" : "SDR"))
                    Text(DetachedSignal.notice).font(.callout).foregroundStyle(.orange).fixedSize(
                        horizontal: false, vertical: true)
                } else if !device.builtin && info.link == nil {
                    Text(
                        L10n.text(
                            "Нет согласованных данных о текущем формате. Нажмите «Перечитать» после завершения смены режима.",
                            "The current format couldn’t be verified. Click Refresh after the mode change is complete.")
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
                        L10n.text(
                            "Дизеринг меняет обработку сигнала на Mac. Панель может дополнительно применять собственную коррекцию.",
                            "Dithering changes how your Mac processes the signal. The panel may apply additional corrections."
                        )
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
                            .accessibilityLabel(
                                active == nil
                                    ? L10n.text("Защита приостановлена", "Protection paused")
                                    : L10n.text("Формат защищён", "Format protected"))
                        VStack(alignment: .leading) {
                            Text("\(eotf == 0 ? "SDR" : "HDR10") · \(color.description)").lineLimit(2)
                            if stored != nil {
                                Text(
                                    active == nil
                                        ? L10n.text("Сохранено · защита приостановлена", "Saved · Protection paused")
                                        : L10n.text("Сохранено для следующих запусков", "Saved for future launches")
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if stored == nil {
                            Button(L10n.text("Запомнить…", "Remember…")) {
                                guard
                                    confirm(
                                        L10n.text("Включать защиту после запуска?", "Turn on protection at launch?"),
                                        L10n.text(
                                            "Через 8 секунд после запуска LumaDeck проверит формат и при необходимости восстановит его автоматически. Чтобы пропустить восстановление, удерживайте Shift при запуске.",
                                            "Eight seconds after launch, LumaDeck will check the format and restore it automatically if needed. To skip this step, hold Shift while opening LumaDeck."
                                        )
                                    )
                                else { return }
                                do { try session.remember(device, for: eotf) } catch {
                                    issue = error.localizedDescription
                                }
                            }
                        }
                        Spacer()
                        Button(L10n.text("Снять защиту", "Remove Protection")) {
                            session.remove(device, eotf: eotf)
                            response = nil
                        }
                    }
                }
            }
            if session.busy { ProgressView(L10n.text("Проверка изменения…", "Verifying change…")).controlSize(.small) }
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
        prompt.addButton(withTitle: L10n.text("Отмена", "Cancel"))
        prompt.addButton(withTitle: L10n.text("Продолжить", "Continue"))
        return prompt.runModal() == .alertSecondButtonReturn
    }

    private func change(_ value: SignalValue, _ info: SignalInfo) {
        let old = value.previous(in: info)?.description ?? ""
        guard
            confirm(
                L10n.text("Проверить изменение сигнала?", "Test the new signal settings?"),
                L10n.text(
                    "Сейчас — \(old).\nЗапрос — \(value.description).\n\nЭто недокументированная функция драйвера. Экран может погаснуть. Подтвердите результат за 20 секунд, иначе приложение попробует вернуть прежнее состояние. Если связь пропадёт, переподключите дисплей.",
                    "Current · \(old)\nRequested · \(value.description)\n\nThis driver feature is undocumented. The screen may go blank. Confirm within 20 seconds or LumaDeck will try to restore the previous settings. If the connection drops, reconnect the display."
                )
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
                L10n.text("Сохранять формат до выхода из LumaDeck?", "Protect this format until you quit LumaDeck?"),
                L10n.text(
                    "\(link.current.description)\n\nПриложение будет проверять формат каждые 8 секунд и автоматически восстанавливать его на том же дисплее и развёртке. Изображение может кратко исчезать. Защита SDR и HDR10 действует раздельно.",
                    "\(link.current.description)\n\nLumaDeck will check the format every 8 seconds and restore it automatically on the same display with the same timing. The screen may briefly go blank. SDR and HDR10 have separate protection settings."
                )
            )
        else { return }
        issue = nil
        response = nil
        do { try session.protect(device, baseline: info) } catch { issue = error.localizedDescription }
    }
}
