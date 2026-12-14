import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct EffectsEditor: View {
    @Binding var effects: VideoEffects
    let isFloating: Bool
    var live = false

    @State private var expanded = false
    @State private var tab = 0
    @State private var trimMask = false
    @State private var reading = false
    @State private var problem: String?

    var body: some View {
        DisclosureGroup("Поворот, фильтры и 3D LUT", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Раздел", selection: $tab) {
                    Text("Геометрия").tag(0)
                    Text("Свет и цвет").tag(1)
                    Text("Края").tag(3)
                    Text("Эффекты").tag(4)
                    Text("3D LUT").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                switch tab {
                case 0: geometry
                case 1: color
                case 3: edges
                case 4: stack
                default: lookupTable
                }
                HStack {
                    Text(live ? "Изменения видны только в этом окне показа." : "Настройки для следующих показов.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Сбросить") {
                        effects = VideoEffects()
                        problem = nil
                    }.disabled(reading)
                }
            }.padding(.top, 8)
        }
    }

    private var geometry: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Поворот", selection: $effects.turn) {
                ForEach(VideoTurn.allCases, id: \.self) { turn in
                    Text("\(turn.rawValue)°").tag(turn)
                }
            }.pickerStyle(.segmented)
            Picker("Масштаб", selection: $effects.fit) {
                ForEach(VideoFit.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }.pickerStyle(.segmented)
            HStack {
                if live { Toggle("По горизонтали", isOn: $effects.mirrored) }
                Toggle("Отразить по вертикали", isOn: $effects.flipVertical)
            }
            Toggle("Ближайший пиксель без сглаживания", isOn: $effects.nearest)
            Picker("Сетка", selection: $effects.grid) {
                ForEach(FrameGrid.allCases, id: \.self) { grid in
                    Text(grid.title).tag(grid)
                }
            }.pickerStyle(.segmented)
            adjustment("Увеличение", $effects.zoom, 1...4)
            if effects.zoom > 1 || effects.fit == .fill {
                adjustment("Область по X", $effects.panX, -1...1)
                adjustment("Область по Y", $effects.panY, -1...1)
            }
            adjustment("Трапеция", $effects.keystone, -0.75...0.75)
            if isFloating { adjustment("Непрозрачность", $effects.opacity, 0.2...1) }
        }
    }

    private var edges: some View {
        let edges = trimMask ? $effects.mask : $effects.crop
        return VStack(alignment: .leading, spacing: 9) {
            Picker("Режим", selection: $trimMask) {
                Text("Кадрирование").tag(false)
                Text("Чёрная маска").tag(true)
            }.pickerStyle(.segmented)
            Text(
                trimMask
                    ? "Скрывает края в окне показа, сохраняя размер оставшейся части изображения."
                    : "Обрезает края источника перед масштабированием. Маска применяется после обрезки."
            )
            .font(.caption).foregroundStyle(.secondary)
            adjustment("Слева", edges.left, 0...max(0.01, 0.98 - edges.wrappedValue.right))
            adjustment("Справа", edges.right, 0...max(0.01, 0.98 - edges.wrappedValue.left))
            adjustment("Сверху", edges.top, 0...max(0.01, 0.98 - edges.wrappedValue.bottom))
            adjustment("Снизу", edges.bottom, 0...max(0.01, 0.98 - edges.wrappedValue.top))
            Button(trimMask ? "Убрать маску" : "Убрать кадрирование") { edges.wrappedValue = FrameMargins() }
        }
    }

    private var color: some View {
        VStack(spacing: 9) {
            adjustment("Экспозиция", $effects.exposure, -3...3, step: 0.05, suffix: " EV")
            adjustment("Гамма", $effects.gamma, 0.4...2.5, suffix: "")
            adjustment("Насыщенность", $effects.saturation, 0...2)
            adjustment("Контраст", $effects.contrast, 0.5...1.5)
            adjustment("Оттенок", $effects.hue, -180...180, step: 1, suffix: "°")
            adjustment("Температура", $effects.temperature, 2500...10000, step: 50, suffix: " К")
            adjustment("Резкость", $effects.sharpen, 0...1)
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Menu("Добавить фильтр") {
                    ForEach(VideoFilter.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { effects.chain.append(FilterStep(kind)) }
                    }
                }.fixedSize().disabled(effects.chain.count >= 32)
                Spacer()
                Button("Убрать все") { effects.chain.removeAll() }.disabled(effects.chain.isEmpty)
            }
            ForEach($effects.chain) { $step in
                let identifier = step.id
                HStack {
                    Toggle(step.filter.rawValue, isOn: $step.enabled).fixedSize()
                    if step.filter.adjustable {
                        Slider(value: $step.intensity, in: step.filter.range).disabled(!step.enabled)
                    } else {
                        Spacer()
                    }
                    Button {
                        guard let i = effects.chain.firstIndex(where: { $0.id == identifier }), i > 0 else { return }
                        effects.chain.swapAt(i, i - 1)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .disabled(step.id == effects.chain.first?.id).help("Применять раньше")
                    Button {
                        effects.chain.removeAll { $0.id == identifier }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .help("Убрать фильтр")
                }
            }
            Picker("Наложение", selection: $effects.blend) {
                ForEach(VideoBlend.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            if effects.blend != .off { adjustment("Доля эффекта", $effects.blendAmount, 0...1) }
        }
    }

    private var lookupTable: some View {
        let all = [effects.lut].compactMap { $0 } + effects.moreLUTs
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button("Открыть .cube…") { chooseLUT() }.disabled(reading || all.count >= 4)
                if reading { ProgressView().controlSize(.small) }
                Text("До четырёх таблиц в порядке добавления.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(all.indices, id: \.self) { index in
                HStack {
                    Text(all[index].name).lineLimit(1).truncationMode(.middle)
                    Text("\(all[index].dimension)³").foregroundStyle(.secondary)
                    Button {
                        var remaining = all
                        remaining.remove(at: index)
                        effects.lut = remaining.first
                        effects.moreLUTs = Array(remaining.dropFirst())
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .help("Убрать 3D LUT")
                }
            }
            Text("Таблица sRGB может ограничить яркость светлых участков HDR.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem { StudioIssue(message: problem) }
        }
    }

    private func adjustment(
        _ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
        step: Double = 0.01, suffix: String? = nil
    ) -> some View {
        HStack {
            Text(name).frame(width: 115, alignment: .leading)
            Slider(value: value, in: range, step: step).accessibilityLabel(name)
            let formatted = value.wrappedValue.formatted(.number.precision(.fractionLength(0...2)))
            let percent = value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
            Text(suffix.map { formatted + $0 } ?? percent)
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 75, alignment: .trailing)
        }
    }

    private func chooseLUT() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .plainText]
        picker.prompt = "Применить"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        reading = true
        problem = nil
        Task {
            defer { reading = false }
            do {
                let cube = try await Task.detached(priority: .userInitiated) { try CubeLUT(url: url) }.value
                if effects.lut == nil { effects.lut = cube } else { effects.moreLUTs.append(cube) }
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
