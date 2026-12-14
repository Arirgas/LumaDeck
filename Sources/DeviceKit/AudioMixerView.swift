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
                    Label("Программная громкость", systemImage: "waveform.path")
                        .font(.headline)
                    Spacer()
                    if controller.isActive {
                        Label("Включено", systemImage: "circle.fill")
                            .font(.callout).foregroundStyle(.green)
                    } else if controller.starting {
                        ProgressView().controlSize(.small)
                    } else {
                        Button {
                            controller.refresh()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless).help("Проверить аудиовыход")
                    }
                }
                HStack {
                    Text(controller.outputName).fontWeight(.medium).lineLimit(1)
                    if controller.rate > 0 {
                        Text("\((controller.rate / 1000).formatted()) кГц · Стерео")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if controller.isActive || controller.starting {
                        Button(controller.isActive ? "Выключить" : "Отменить") { controller.stop() }
                    } else {
                        Button("Включить…") { confirmStart = true }
                            .buttonStyle(.borderedProminent).disabled(!controller.available)
                    }
                }

                Text(
                    "LumaDeck сводит звук других приложений в стерео и выводит его через системный выход, в том числе HDMI. При смене выхода, сне и выходе из LumaDeck исходная громкость возвращается."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let notice = controller.notice {
                    Label(notice, systemImage: "info.circle").font(.callout)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if controller.isActive {
                    HStack {
                        Text("Уровень").font(.caption).foregroundStyle(.secondary)
                        ProgressView(value: controller.peak, total: 1)
                            .tint(controller.peak > 0.99 ? .orange : .green)
                            .accessibilityLabel("Пиковый уровень")
                    }
                }
                if controller.isActive || (controller.available && controller.notice != nil) {
                    HStack {
                        Text("Нет звука? Проверьте доступ к записи системного звука.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Конфиденциальность…") {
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
                    "При большом усилении эквалайзера возможны искажения. В этом случае уменьшите громкость. Звук обрабатывается в памяти Mac без записи в файл."
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(9)
        }
        .onAppear { controller.refresh() }
        .alert("Включить обработку системного звука?", isPresented: $confirmStart) {
            Button("Включить") { controller.start() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(
                "Для работы нужна запись системного звука. LumaDeck будет воспроизводить звук других приложений через «\(controller.outputName)». Микрофон не используется. Перед включением уменьшите аппаратную громкость, поскольку при отключении она может оказаться выше программной."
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
                }.help(controller.settings.muted ? "Включить звук" : "Отключить звук")
                Slider(value: $controller.settings.volume, in: 0...1, step: 0.01)
                    .disabled(controller.settings.muted).accessibilityLabel("Громкость микшера")
                Text(controller.settings.muted ? "Выкл." : percent(controller.settings.volume))
                    .monospacedDigit().frame(width: 65, alignment: .trailing)
            }
            HStack {
                Text("Баланс").frame(width: 112, alignment: .leading)
                Slider(value: $controller.settings.balance, in: -1...1, step: 0.01)
                    .accessibilityLabel("Баланс каналов")
                Text(balance).monospacedDigit().frame(width: 65, alignment: .trailing)
            }
            HStack {
                Text("Эквалайзер").fontWeight(.medium)
                Spacer()
                Button("Ровно") { controller.settings.tone() }
                Button("Речь") { controller.settings.tone(bass: -4, mid: 3, treble: 1) }
                Button("Бас") { controller.settings.tone(bass: 5, mid: -1) }
                Button("Сбросить") {
                    controller.settings.tone()
                    controller.settings.balance = 0
                    controller.settings.processing = StudioSound()
                }
                .help("Сбросить баланс и эквалайзер без изменения громкости")
            }
            band("Низкие", $controller.settings.bass)
            band("Средние", $controller.settings.mid)
            band("Высокие", $controller.settings.treble)
        }
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private var balance: String {
        let value = controller.settings.balance
        if abs(value) < 0.001 { return "Центр" }
        return (value < 0 ? "Л " : "П ") + percent(abs(value))
    }

    private func band(_ name: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(name).frame(width: 112, alignment: .leading)
            Slider(value: value, in: -12...12, step: 0.5).accessibilityLabel(name)
            Text("\(value.wrappedValue.formatted()) дБ")
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 65, alignment: .trailing)
        }
    }
}
