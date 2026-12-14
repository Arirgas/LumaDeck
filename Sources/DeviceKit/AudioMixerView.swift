import LumaLanguage
import SwiftUI

@MainActor
public struct AudioMixerView: View {
    @ObservedObject private var controller: AudioMixer
    @State private var confirmStart = false

    public init(controller: AudioMixer) { self.controller = controller }

    public var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Label(L10n.text("Программная громкость", "Software Volume"), systemImage: "waveform.path")
                        .font(.headline)
                    Spacer()
                    if controller.isActive {
                        Label(L10n.text("Включено", "On"), systemImage: "circle.fill")
                            .font(.callout).foregroundStyle(.green)
                    } else if controller.starting {
                        ProgressView().controlSize(.small)
                    } else {
                        Button {
                            controller.refresh()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless).help(L10n.text("Проверить аудиовыход", "Check Audio Output"))
                    }
                }
                HStack {
                    Text(controller.outputName).fontWeight(.medium).lineLimit(1)
                    if controller.rate > 0 {
                        Text(
                            L10n.text(
                                "\((controller.rate / 1000).formatted(.number.locale(Locale(identifier: L10n.language)))) кГц · Стерео",
                                "\((controller.rate / 1000).formatted(.number.locale(Locale(identifier: L10n.language)))) kHz · Stereo"
                            )
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if controller.isActive || controller.starting {
                        Button(
                            controller.isActive ? L10n.text("Выключить", "Turn Off") : L10n.text("Отменить", "Cancel")
                        ) { controller.stop() }
                    } else {
                        Button(L10n.text("Включить…", "Turn On…")) { confirmStart = true }
                            .buttonStyle(.borderedProminent).disabled(!controller.available)
                    }
                }

                Text(
                    L10n.text(
                        "LumaDeck сводит звук других приложений в стерео и выводит его через системный выход, в том числе HDMI. При смене выхода, сне и выходе из LumaDeck исходная громкость возвращается.",
                        "LumaDeck mixes audio from other apps in stereo and plays it through the system output, including HDMI. It restores the original volume when you change outputs, put your Mac to sleep, or quit LumaDeck."
                    )
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let notice = controller.notice {
                    Label(notice, systemImage: "info.circle").font(.callout)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if controller.isActive {
                    HStack {
                        Text(L10n.text("Уровень", "Level")).font(.caption).foregroundStyle(.secondary)
                        ProgressView(value: controller.peak, total: 1)
                            .tint(controller.peak > 0.99 ? .orange : .green)
                            .accessibilityLabel(L10n.text("Пиковый уровень", "Peak level"))
                    }
                }
                if controller.isActive || (controller.available && controller.notice != nil) {
                    HStack {
                        Text(
                            L10n.text(
                                "Нет звука? Проверьте доступ к записи системного звука.",
                                "No sound? Check that LumaDeck can record system audio.")
                        )
                        .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.text("Конфиденциальность…", "Privacy & Security…")) {
                            if let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                            {
                                NSWorkspace.shared.open(url)
                            }
                        }.controlSize(.small)
                    }
                }
                Divider()
                settings.disabled(controller.starting)
                ProcessorView(controller: controller).disabled(controller.starting)
                Text(
                    L10n.text(
                        "При большом усилении эквалайзера возможны искажения. В этом случае уменьшите громкость. Звук обрабатывается в памяти Mac без записи в файл.",
                        "If boosting the equalizer causes distortion, lower the volume. LumaDeck processes audio in memory and doesn’t save it to a file."
                    )
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(9)
        }
        .onAppear { controller.refresh() }
        .alert(
            L10n.text("Включить обработку системного звука?", "Turn on system audio processing?"),
            isPresented: $confirmStart
        ) {
            Button(L10n.text("Включить", "Turn On")) { controller.start() }
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.text(
                    "Для работы нужна запись системного звука. LumaDeck будет воспроизводить звук других приложений через «\(controller.outputName)». Микрофон не используется. Перед включением уменьшите аппаратную громкость, поскольку при отключении она может оказаться выше программной.",
                    "LumaDeck needs permission to record system audio to play audio from other apps through “\(controller.outputName)”. It doesn’t use the microphone. Lower the volume on your device first. The sound may get louder when you turn off processing."
                )
            )
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Button {
                    controller.settings.muted.toggle()
                } label: {
                    Image(systemName: controller.settings.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 20)
                }.help(
                    controller.settings.muted
                        ? L10n.text("Включить звук", "Unmute") : L10n.text("Отключить звук", "Mute"))
                Slider(value: $controller.settings.volume, in: 0...1, step: 0.01)
                    .disabled(controller.settings.muted).accessibilityLabel(
                        L10n.text("Громкость микшера", "Mixer volume"))
                Text(controller.settings.muted ? L10n.text("Выкл.", "Muted") : percent(controller.settings.volume))
                    .monospacedDigit().frame(width: 65, alignment: .trailing)
            }
            HStack {
                Text(L10n.text("Баланс", "Balance")).frame(width: 112, alignment: .leading)
                Slider(value: $controller.settings.balance, in: -1...1, step: 0.01)
                    .accessibilityLabel(L10n.text("Баланс каналов", "Channel balance"))
                Text(balance).monospacedDigit().frame(width: 65, alignment: .trailing)
            }
            HStack {
                Text(L10n.text("Эквалайзер", "Equalizer")).fontWeight(.medium)
                Spacer()
                Button(L10n.text("Ровно", "Flat")) { controller.settings.tone() }
                Button(L10n.text("Речь", "Speech")) { controller.settings.tone(bass: -4, mid: 3, treble: 1) }
                Button(L10n.text("Бас", "Bass")) { controller.settings.tone(bass: 5, mid: -1) }
                Button(L10n.text("Сбросить", "Reset")) {
                    controller.settings.tone()
                    controller.settings.balance = 0
                    controller.settings.processing = StudioSound()
                }
                .help(
                    L10n.text(
                        "Сбросить баланс и эквалайзер без изменения громкости",
                        "Reset the balance and equalizer without changing the volume"))
            }
            band(L10n.text("Низкие", "Bass"), $controller.settings.bass)
            band(L10n.text("Средние", "Midrange"), $controller.settings.mid)
            band(L10n.text("Высокие", "Treble"), $controller.settings.treble)
        }
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.locale(Locale(identifier: L10n.language)).precision(.fractionLength(0)))
    }

    private var balance: String {
        let value = controller.settings.balance
        if abs(value) < 0.001 { return L10n.text("Центр", "Center") }
        return (value < 0 ? L10n.text("Л ", "L ") : L10n.text("П ", "R ")) + percent(abs(value))
    }

    private func band(_ name: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(name).frame(width: 112, alignment: .leading)
            Slider(value: value, in: -12...12, step: 0.5).accessibilityLabel(name)
            Text(
                L10n.text(
                    "\(value.wrappedValue.formatted(.number.locale(Locale(identifier: L10n.language)))) дБ",
                    "\(value.wrappedValue.formatted(.number.locale(Locale(identifier: L10n.language)))) dB")
            )
            .monospacedDigit().foregroundStyle(.secondary)
            .frame(width: 65, alignment: .trailing)
        }
    }
}
