import Foundation
import SignalBridge
import SwiftUI

struct StudioSound: Equatable, Codable {
    static let centers = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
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
        _ step: Double = 0.5, _ unit: String = "дБ", scale: Double = 1
    ) -> some View {
        let binding = sound[dynamicMember: setting]
        return HStack {
            Text(label).frame(width: 161, alignment: .leading)
            Slider(value: binding, in: range, step: step).accessibilityLabel(label)
            Text((binding.wrappedValue * scale).formatted(.number.precision(.fractionLength(0...1))) + " " + unit)
                .monospacedDigit().frame(width: 86, alignment: .trailing)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DisclosureGroup("Эквалайзер · 10 полос") {
                VStack(spacing: 7) {
                    HStack {
                        Button("Ровно") { sound.bands.wrappedValue = Array(repeating: 0, count: 10) }
                        Button("Диалоги") { sound.bands.wrappedValue = [-6, -4, -3, -1, 1, 2, 3, 2, 0, -1] }
                        Button("Кино") { sound.bands.wrappedValue = [3, 2, 1, -1, -1, 0, 2, 2, 1, 0] }
                        Spacer()
                        Text("±12 дБ").foregroundStyle(.secondary)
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
                            Text(StudioSound.centers[i] + " Гц").monospacedDigit().frame(width: 63, alignment: .leading)
                            Slider(value: sound.bands[i], in: -12...12, step: 0.5).accessibilityLabel(
                                StudioSound.centers[i] + " Гц")
                            Text(sound.bands[i].wrappedValue.formatted() + " дБ").monospacedDigit().frame(
                                width: 68, alignment: .trailing)
                        }
                    }
                }.padding(.top, 10)
            }
            DisclosureGroup("Усиление, стерео и фильтры") {
                VStack(alignment: .leading, spacing: 12) {
                    slider("Усиление", \.gain, -24...12)
                    slider("Левый канал", \.left, -24...6)
                    slider("Правый канал", \.right, -24...6)
                    slider("Ширина стерео", \.width, 0...2, 0.05, "%", scale: 100).disabled(sound.wrappedValue.mono)
                    HStack {
                        Toggle("Моно", isOn: sound.mono); Toggle("Поменять каналы", isOn: sound.swap)
                    }
                    HStack {
                        Toggle("Инверсия слева", isOn: sound.negativeL);
                        Toggle("Инверсия справа", isOn: sound.negativeR)
                    }
                    Divider()
                    slider("Подъём баса", \.bass, 0...9)
                    Toggle("Тонкомпенсация на малой громкости", isOn: sound.compensation)
                    Toggle("Отсечь низкие частоты", isOn: sound.highPass)
                    if sound.wrappedValue.highPass { slider("Частота среза", \.highHz, 20...1000, 5, "Гц") }
                    Toggle("Отсечь высокие частоты", isOn: sound.lowPass)
                    if sound.wrappedValue.lowPass { slider("Частота среза", \.lowHz, 1200...20000, 100, "Гц") }
                }.padding(.top, 10)
            }
            DisclosureGroup("Динамика и шумовой порог") {
                VStack(alignment: .leading, spacing: 11) {
                    Toggle("Компрессор", isOn: sound.compressor)
                    if sound.wrappedValue.compressor {
                        slider("Порог компрессии", \.threshold, -60...0)
                        slider("Коэффициент", \.ratio, 1...20, 0.5, "к 1")
                    }
                    Toggle("Шумовой затвор", isOn: sound.gate)
                    if sound.wrappedValue.gate { slider("Порог открытия", \.gateFloor, -90 ... -10) }
                    if sound.wrappedValue.compressor || sound.wrappedValue.gate {
                        slider("Атака", \.attack, 1...200, 1, "мс")
                        slider("Восстановление", \.release, 10...2000, 10, "мс")
                    }
                    Toggle("Мягкое ограничение пиков", isOn: sound.soft)
                }.padding(.top, 10)
            }
            HStack {
                TextField("Название настройки звука", text: $draft).textFieldStyle(.roundedBorder)
                Button("Сохранить") {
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
                    Menu("Пресеты") {
                        ForEach(presets) { item in
                            Button(item.title) {
                                var next = controller.settings
                                next.processing = item.parameters; next.balance = item.balance
                                next.tone(bass: item.bass, mid: item.mid, treble: item.treble)
                                controller.settings = next
                            }
                        }
                        Menu("Удалить") {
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
