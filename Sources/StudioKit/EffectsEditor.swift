import SwiftUI
import UniformTypeIdentifiers
import LumaLanguage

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
        DisclosureGroup(L10n.text("Поворот, фильтры и 3D LUT", "Rotation, Filters & 3D LUTs"), isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(L10n.text("Раздел", "Section"), selection: $tab) {
                    Text(L10n.text("Геометрия", "Geometry")).tag(0)
                    Text(L10n.text("Свет и цвет", "Brightness & Color")).tag(1)
                    Text(L10n.text("Края", "Edges")).tag(3)
                    Text(L10n.text("Эффекты", "Effects")).tag(4)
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
                    Text(
                        live
                            ? L10n.text(
                                "Изменения видны только в этом окне показа.", "Changes apply only to this stream.")
                            : L10n.text("Настройки для следующих показов.", "These settings apply to new streams.")
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text("Сбросить", "Reset")) {
                        effects = VideoEffects()
                        problem = nil
                    }.disabled(reading)
                }
            }.padding(.top, 8)
        }
    }

    private var geometry: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker(L10n.text("Поворот", "Rotation"), selection: $effects.turn) {
                ForEach(VideoTurn.allCases, id: \.self) { turn in
                    Text("\(turn.rawValue)°").tag(turn)
                }
            }.pickerStyle(.segmented)
            Picker(L10n.text("Масштаб", "Scaling"), selection: $effects.fit) {
                ForEach(VideoFit.allCases, id: \.self) { mode in
                    Text(mode.localizedTitle).tag(mode)
                }
            }.pickerStyle(.segmented)
            HStack {
                if live { Toggle(L10n.text("По горизонтали", "Flip Horizontally"), isOn: $effects.mirrored) }
                Toggle(L10n.text("Отразить по вертикали", "Flip Vertically"), isOn: $effects.flipVertical)
            }
            Toggle(
                L10n.text("Ближайший пиксель без сглаживания", "Use nearest-neighbor scaling"), isOn: $effects.nearest)
            Picker(L10n.text("Сетка", "Grid"), selection: $effects.grid) {
                ForEach(FrameGrid.allCases, id: \.self) { grid in
                    Text(grid.title).tag(grid)
                }
            }.pickerStyle(.segmented)
            adjustment(L10n.text("Увеличение", "Zoom"), $effects.zoom, 1...4)
            if effects.zoom > 1 || effects.fit == .fill {
                adjustment(L10n.text("Область по X", "Horizontal Pan"), $effects.panX, -1...1)
                adjustment(L10n.text("Область по Y", "Vertical Pan"), $effects.panY, -1...1)
            }
            adjustment(L10n.text("Трапеция", "Keystone"), $effects.keystone, -0.75...0.75)
            if isFloating { adjustment(L10n.text("Непрозрачность", "Opacity"), $effects.opacity, 0.2...1) }
        }
    }

    private var edges: some View {
        let edges = trimMask ? $effects.mask : $effects.crop
        return VStack(alignment: .leading, spacing: 9) {
            Picker(L10n.text("Режим", "Mode"), selection: $trimMask) {
                Text(L10n.text("Кадрирование", "Crop")).tag(false)
                Text(L10n.text("Чёрная маска", "Black Mask")).tag(true)
            }.pickerStyle(.segmented)
            Text(
                trimMask
                    ? L10n.text(
                        "Скрывает края в окне показа, сохраняя размер оставшейся части изображения.",
                        "Cover the edges with black bars without resizing the rest of the image.")
                    : L10n.text(
                        "Обрезает края источника перед масштабированием. Маска применяется после обрезки.",
                        "Crop the source before scaling. The mask is applied after cropping.")
            )
            .font(.caption).foregroundStyle(.secondary)
            adjustment(L10n.text("Слева", "Left"), edges.left, 0...max(0.01, 0.98 - edges.wrappedValue.right))
            adjustment(L10n.text("Справа", "Right"), edges.right, 0...max(0.01, 0.98 - edges.wrappedValue.left))
            adjustment(L10n.text("Сверху", "Top"), edges.top, 0...max(0.01, 0.98 - edges.wrappedValue.bottom))
            adjustment(L10n.text("Снизу", "Bottom"), edges.bottom, 0...max(0.01, 0.98 - edges.wrappedValue.top))
            Button(trimMask ? L10n.text("Убрать маску", "Remove Mask") : L10n.text("Убрать кадрирование", "Reset Crop"))
            { edges.wrappedValue = FrameMargins() }
        }
    }

    private var color: some View {
        VStack(spacing: 9) {
            adjustment(L10n.text("Экспозиция", "Exposure"), $effects.exposure, -3...3, step: 0.05, suffix: " EV")
            adjustment(L10n.text("Гамма", "Gamma"), $effects.gamma, 0.4...2.5, suffix: "")
            adjustment(L10n.text("Насыщенность", "Saturation"), $effects.saturation, 0...2)
            adjustment(L10n.text("Контраст", "Contrast"), $effects.contrast, 0.5...1.5)
            adjustment(L10n.text("Оттенок", "Hue"), $effects.hue, -180...180, step: 1, suffix: "°")
            adjustment(
                L10n.text("Температура", "Temperature"), $effects.temperature, 2500...10000, step: 50,
                suffix: L10n.text(" К", " K"))
            adjustment(L10n.text("Резкость", "Sharpness"), $effects.sharpen, 0...1)
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Menu(L10n.text("Добавить фильтр", "Add Filter")) {
                    ForEach(VideoFilter.allCases, id: \.self) { kind in
                        Button(kind.localizedTitle) { effects.chain.append(FilterStep(kind)) }
                    }
                }.fixedSize().disabled(effects.chain.count >= 32)
                Spacer()
                Button(L10n.text("Убрать все", "Remove All")) { effects.chain.removeAll() }.disabled(
                    effects.chain.isEmpty)
            }
            ForEach($effects.chain) { $step in
                let identifier = step.id
                HStack {
                    Toggle(step.filter.localizedTitle, isOn: $step.enabled).fixedSize()
                    if step.filter.adjustable {
                        Slider(value: $step.intensity, in: step.filter.range).disabled(!step.enabled)
                            .accessibilityLabel(
                                L10n.text(
                                    "Интенсивность · \(step.filter.localizedTitle)",
                                    "\(step.filter.localizedTitle) Strength"))
                    } else {
                        Spacer()
                    }
                    Button {
                        guard let i = effects.chain.firstIndex(where: { $0.id == identifier }), i > 0 else { return }
                        effects.chain.swapAt(i, i - 1)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .disabled(step.id == effects.chain.first?.id).studioActionLabel(
                        L10n.text("Применять раньше", "Move Filter Up"))
                    Button {
                        effects.chain.removeAll { $0.id == identifier }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .studioActionLabel(L10n.text("Убрать фильтр", "Remove Filter"))
                }
            }
            Picker(L10n.text("Наложение", "Blend Mode"), selection: $effects.blend) {
                ForEach(VideoBlend.allCases, id: \.self) { item in Text(item.localizedTitle).tag(item) }
            }
            if effects.blend != .off { adjustment(L10n.text("Доля эффекта", "Strength"), $effects.blendAmount, 0...1) }
        }
    }

    private var lookupTable: some View {
        let all = [effects.lut].compactMap { $0 } + effects.moreLUTs
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button(L10n.text("Открыть .cube…", "Open .cube…")) { chooseLUT() }.disabled(reading || all.count >= 4)
                if reading {
                    ProgressView().controlSize(.small).accessibilityLabel(
                        L10n.text("Загрузка 3D LUT", "Loading 3D LUT"))
                }
                Text(
                    L10n.text(
                        "До четырёх таблиц в порядке добавления.", "Apply up to four LUTs in the order you add them.")
                ).font(.caption).foregroundStyle(.secondary)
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
                    .studioActionLabel(L10n.text("Убрать 3D LUT", "Remove 3D LUT"))
                }
            }
            Text(
                L10n.text(
                    "Таблица sRGB может ограничить яркость светлых участков HDR.",
                    "An sRGB LUT may reduce the brightness of HDR highlights.")
            )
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
            let formatted = value.wrappedValue.formatted(
                .number.precision(.fractionLength(0...2)).locale(StudioFormat.locale))
            let percent = value.wrappedValue.formatted(
                .percent.precision(.fractionLength(0)).locale(StudioFormat.locale))
            Text(suffix.map { formatted + $0 } ?? percent)
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 75, alignment: .trailing)
        }
    }

    private func chooseLUT() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .plainText]
        picker.prompt = L10n.text("Применить", "Apply")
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
