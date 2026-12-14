import LumaLanguage
import Foundation
import SignalBridge
import SwiftUI

struct StudioSound: Equatable, Codable {
    static let centers = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].map { hz in
        hz < 1000 ? "\(hz)" + L10n.text(" Гц", " Hz") : "\(hz / 1000)" + L10n.text(" кГц", " kHz")
    }
    var bands = [Double](repeating: 0, count: 10)
    var gain = 0.0, left = 0.0, right = 0.0, width = 1.0, bass = 0.0
    var mono = false, swap = false, negativeL = false, negativeR = false
    var soft = false, compensation = false, highPass = false, lowPass = false
    var highHz = 70.0, lowHz = 14000.0
    var compressor = false, gate = false, threshold = -16.0, ratio = 3.0, attack = 12.0, release = 160.0,
        gateFloor = -55.0

    func apply(_ engine: OpaquePointer, volume: Double) {
        var config = LDProcessing()
        config.gainDB = Float(gain); config.leftDB = Float(left); config.rightDB = Float(right)
        config.width = mono ? 0 : Float(width); config.swap = swap
        config.invertLeft = negativeL; config.invertRight = negativeR
        config.bass = Float(bass)
        config.loudness = compensation ? Float(1 - volume) : 0
        config.highPass = highPass ? Float(highHz) : 0
        config.lowPass = lowPass ? Float(lowHz) : 0
        config.thresholdDB = Float(threshold)
        config.ratio = compressor ? Float(ratio) : 1
        config.attackMS = Float(attack)
        config.releaseMS = Float(release)
        config.gateDB = gate ? Float(gateFloor) : 0
        config.softClip = soft
        let values = bands.map { Float($0) }
        guard values.count == 10 else { return }
        values.withUnsafeBufferPointer { LDAudioTune(engine, config, $0.baseAddress!, 10) }
    }
}

private struct AudioPreset: Codable, Identifiable {
    var id = UUID()
    let title: String
    let parameters: StudioSound
    let balance: Double
    let bass, mid, treble: Double
}
struct ProcessorView: View {
    @ObservedObject var controller: AudioMixer
    @State private var draft = ""
    @AppStorage("org.lumadeck.sound.v1") private var saved = Data()
    private var presets: [AudioPreset] {
        ((try? JSONDecoder().decode([AudioPreset].self, from: saved)) ?? []).filter { $0.parameters.bands.count == 10 }
    }
    private var sound: Binding<StudioSound> { $controller.settings.processing }
    private func slider(
        _ label: String, _ setting: WritableKeyPath<StudioSound, Double>, _ range: ClosedRange<Double>,
        _ step: Double = 0.5, _ unit: String = L10n.text("дБ", "dB"), scale: Double = 1
    ) -> some View {
        let binding = sound[dynamicMember: setting]
        let separator = L10n.isEnglish && (unit == "%" || unit == ":1") ? "" : " "
        return HStack {
            Text(label).frame(width: 161, alignment: .leading)
            Slider(value: binding, in: range, step: step).accessibilityLabel(label)
            Text(
                (binding.wrappedValue * scale).formatted(
                    .number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(0...1))) + separator
                    + unit
            )
            .monospacedDigit().frame(width: 86, alignment: .trailing)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DisclosureGroup(L10n.text("Эквалайзер · 10 полос", "10-Band Equalizer")) {
                VStack(spacing: 7) {
                    HStack {
                        Button(L10n.text("Ровно", "Flat")) { sound.bands.wrappedValue = Array(repeating: 0, count: 10) }
                        Button(L10n.text("Диалоги", "Dialogue")) {
                            sound.bands.wrappedValue = [-6, -4, -3, -1, 1, 2, 3, 2, 0, -1]
                        }
                        Button(L10n.text("Кино", "Movies")) {
                            sound.bands.wrappedValue = [3, 2, 1, -1, -1, 0, 2, 2, 1, 0]
                        }
                        Spacer()
                        Text(L10n.text("±12 дБ", "±12 dB")).foregroundStyle(.secondary)
                    }
                    Canvas { ctx, size in
                        var path = Path()
                        for (i, v) in sound.wrappedValue.bands.enumerated() {
                            let point = CGPoint(x: size.width * CGFloat(i) / 9, y: size.height * (12 - v) / 24)
                            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                        ctx.stroke(
                            Path(CGRect(x: 0, y: size.height / 2, width: size.width, height: 0.5)),
                            with: .color(.secondary.opacity(0.35)), lineWidth: 1)
                        ctx.stroke(
                            path, with: .color(.teal), style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }.frame(height: 60).padding(.horizontal, 6).background(
                        .primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    ForEach(0..<10, id: \.self) { i in
                        HStack {
                            Text(StudioSound.centers[i]).monospacedDigit().frame(width: 63, alignment: .leading)
                            Slider(value: sound.bands[i], in: -12...12, step: 0.5).accessibilityLabel(
                                StudioSound.centers[i])
                            Text(
                                sound.bands[i].wrappedValue.formatted(.number.locale(Locale(identifier: L10n.language)))
                                    + L10n.text(" дБ", " dB")
                            ).monospacedDigit().frame(
                                width: 68, alignment: .trailing)
                        }
                    }
                }.padding(.top, 10)
            }
            DisclosureGroup(L10n.text("Усиление, стерео и фильтры", "Gain, Stereo & Filters")) {
                VStack(alignment: .leading, spacing: 12) {
                    slider(L10n.text("Усиление", "Gain"), \.gain, -24...12)
                    slider(L10n.text("Левый канал", "Left channel"), \.left, -24...6)
                    slider(L10n.text("Правый канал", "Right channel"), \.right, -24...6)
                    slider(L10n.text("Ширина стерео", "Stereo width"), \.width, 0...2, 0.05, "%", scale: 100).disabled(
                        sound.wrappedValue.mono)
                    HStack {
                        Toggle(L10n.text("Моно", "Mono"), isOn: sound.mono);
                        Toggle(L10n.text("Поменять каналы", "Swap channels"), isOn: sound.swap)
                    }
                    HStack {
                        Toggle(L10n.text("Инверсия слева", "Invert left channel"), isOn: sound.negativeL);
                        Toggle(L10n.text("Инверсия справа", "Invert right channel"), isOn: sound.negativeR)
                    }
                    Divider()
                    slider(L10n.text("Подъём баса", "Bass boost"), \.bass, 0...9)
                    Toggle(
                        L10n.text("Тонкомпенсация на малой громкости", "Compensate for low listening volume"),
                        isOn: sound.compensation)
                    Toggle(L10n.text("Отсечь низкие частоты", "High-pass filter"), isOn: sound.highPass)
                    if sound.wrappedValue.highPass {
                        slider(
                            L10n.text("Частота среза", "Cutoff frequency"), \.highHz, 20...1000, 5,
                            L10n.text("Гц", "Hz"))
                    }
                    Toggle(L10n.text("Отсечь высокие частоты", "Low-pass filter"), isOn: sound.lowPass)
                    if sound.wrappedValue.lowPass {
                        slider(
                            L10n.text("Частота среза", "Cutoff frequency"), \.lowHz, 1200...20000, 100,
                            L10n.text("Гц", "Hz"))
                    }
                }.padding(.top, 10)
            }
            DisclosureGroup(L10n.text("Динамика и шумовой порог", "Dynamics & Noise Gate")) {
                VStack(alignment: .leading, spacing: 11) {
                    Toggle(L10n.text("Компрессор", "Compressor"), isOn: sound.compressor)
                    if sound.wrappedValue.compressor {
                        slider(L10n.text("Порог компрессии", "Threshold"), \.threshold, -60...0)
                        slider(L10n.text("Коэффициент", "Ratio"), \.ratio, 1...20, 0.5, L10n.text("к 1", ":1"))
                    }
                    Toggle(L10n.text("Шумовой затвор", "Noise gate"), isOn: sound.gate)
                    if sound.wrappedValue.gate {
                        slider(L10n.text("Порог открытия", "Gate threshold"), \.gateFloor, -90 ... -10)
                    }
                    if sound.wrappedValue.compressor || sound.wrappedValue.gate {
                        slider(L10n.text("Атака", "Attack"), \.attack, 1...200, 1, L10n.text("мс", "ms"))
                        slider(L10n.text("Восстановление", "Release"), \.release, 10...2000, 10, L10n.text("мс", "ms"))
                    }
                    Toggle(L10n.text("Мягкое ограничение пиков", "Soft peak limiting"), isOn: sound.soft)
                }.padding(.top, 10)
            }
            HStack {
                TextField(L10n.text("Название настройки звука", "Audio preset name"), text: $draft).textFieldStyle(
                    .roundedBorder)
                Button(L10n.text("Сохранить", "Save")) {
                    var list = presets
                    let current = controller.settings
                    list.append(
                        .init(
                            title: String(draft.prefix(60)), parameters: current.processing, balance: current.balance,
                            bass: current.bass, mid: current.mid, treble: current.treble))
                    saved = (try? JSONEncoder().encode(list)) ?? saved
                    draft = ""
                }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !presets.isEmpty {
                    Menu(L10n.text("Пресеты", "Presets")) {
                        ForEach(presets) { item in
                            Button(item.title) {
                                var next = controller.settings
                                next.processing = item.parameters; next.balance = item.balance
                                next.tone(bass: item.bass, mid: item.mid, treble: item.treble)
                                controller.settings = next
                            }
                        }
                        Menu(L10n.text("Удалить", "Delete")) {
                            ForEach(presets) { item in
                                Button(item.title, role: .destructive) {
                                    saved = (try? JSONEncoder().encode(presets.filter { $0.id != item.id })) ?? saved
                                }
                            }
                        }
                    }.fixedSize()
                }
            }
        }
    }
}
