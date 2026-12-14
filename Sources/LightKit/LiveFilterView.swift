import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LiveFilterView: View {
    @ObservedObject var desktop: LiveDesktop
    @ObservedObject var controller: LightController
    let id: CGDirectDisplayID
    let targets: (() -> [CGDirectDisplayID])?
    @State private var sync = false
    @State private var hdr = false
    @State private var fps = 30
    @State private var loading = false
    @State private var importTask: Task<Void, Never>?

    private var image: LiveImage { desktop.current(id) }
    private var active: Bool { desktop.members[id] != nil }

    private func bind<T>(_ key: WritableKeyPath<LiveImage, T>) -> Binding<T> {
        Binding(
            get: { image[keyPath: key] },
            set: {
                var next = image
                next[keyPath: key] = $0
                desktop.edit(next, for: id)
            })
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    "Обработка рабочего стола через ScreenCaptureKit и Metal. Потребуется доступ к записи экрана. Звук не захватывается. Кадры остаются в памяти Mac."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                controls
                if let warning = desktop.warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                picker
                LivePresetControls(desktop: desktop, id: id)
                slider("Смешивание", \.mix, 0...1)
                slider("Резкость", \.sharpness, 0...2)
                slider("Местный контраст", \.definition, 0...2)
                DisclosureGroup("Цвет и детали") { color.padding(.vertical, 6) }
                DisclosureGroup("Отражение и геометрия") { geometry.padding(.vertical, 6) }
                DisclosureGroup("Область фильтра") { area.padding(.vertical, 6) }
                if controller.potentialHeadroom(id) > 1 {
                    DisclosureGroup("Усиление Metal и проверка белого") { calibration.padding(.vertical, 6) }
                }
                HStack {
                    Button("Загрузить .cube…") { choose() }.disabled(loading)
                    if loading { ProgressView().controlSize(.small) }
                    if let cube = image.cube {
                        Text(cube.name).lineLimit(1).truncationMode(.middle)
                        Text("\(cube.size)³").foregroundStyle(.secondary)
                        Button("Убрать") { bind(\.cube).wrappedValue = nil }.buttonStyle(.link)
                    } else {
                        Text("sRGB · 2–65 узлов").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Сбросить") { desktop.edit(LiveImage(), for: id) }
                }
                Text(
                    "Поток может запаздывать и скрывать защищённое видео. Указатель остаётся в исходных координатах. Удерживайте ⌃⌥, чтобы снять все живые фильтры."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).padding(9).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Живые фильтры рабочего стола", systemImage: "camera.filters").font(.headline)
        }
        .onDisappear {
            importTask?.cancel()
            if desktop.expiry[id] != nil { desktop.stop(id) }
            desktop.cancelStart()
        }
    }

    @ViewBuilder private var controls: some View {
        if let members = desktop.members[id] {
            HStack {
                Button("Остановить") { desktop.stop(id) }.buttonStyle(.borderedProminent)
                if let expiry = desktop.expiry[id] {
                    Button("Оставить до выхода") { desktop.keep(id) }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Осталось \(max(0,Int(ceil(expiry.timeIntervalSince(context.date))))) с").monospacedDigit()
                    }
                } else {
                    Text((desktop.capturesHDR(id) ? "HDR" : "SDR") + " · экранов \(members.count)").foregroundStyle(
                        .secondary)
                }
            }
        } else if desktop.preparing {
            HStack {
                ProgressView().controlSize(.small)
                Text("Подготовка потока…")
                Button("Отмена") { desktop.cancelStart() }
            }
        } else {
            if #available(macOS 15, *), controller.potentialHeadroom(id) > 1 {
                Toggle("Принимать HDR в 16-битном формате", isOn: $hdr).toggleStyle(.switch).controlSize(.small)
                if hdr {
                    Text(
                        "Поток HDR использует больше памяти. Таблицы SDR и некоторые стили ограничивают яркие участки."
                    ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if targets != nil {
                Toggle("Включить на экранах активной группы", isOn: $sync).toggleStyle(.switch).controlSize(.small)
            }
            HStack {
                Button("Примерить на 15 с") {
                    let ids = sync ? (targets?() ?? [id]) : [id]
                    guard
                        ids.allSatisfy({
                            controller.settings($0).boost == 1 && !controller.hasTemporaryProfile($0)
                                && controller.panelControls.levels[$0] == nil
                        })
                    else {
                        desktop.warning =
                            "Сначала отключите прямое XDR, усиление через таблицу цвета и временный профиль ICC."
                        return
                    }
                    controller.reference.stop()
                    desktop.start(id, targets: ids, fps: fps, hdr: hdr && controller.potentialHeadroom(id) > 1)
                }.buttonStyle(.borderedProminent).disabled(loading)
                Picker("Кадров/с", selection: $fps) {
                    ForEach([15, 30, 60], id: \.self) { Text("\($0)").tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 220)
            }
        }
    }

    private var picker: some View {
        VStack(spacing: 8) {
            Picker("Стиль", selection: bind(\.style)) {
                ForEach(LiveStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if ![LiveStyle.plain, .mono, .noir, .comic, .invert].contains(image.style) {
                slider("Сила эффекта", \.strength, 0...1)
            }
        }
    }

    private var color: some View {
        VStack(spacing: 9) {
            slider("Экспозиция", \.exposure, -2...2, suffix: " EV")
            slider("Гамма", \.gamma, 0.6...1.8)
            slider("Контраст", \.contrast, 0.6...1.5)
            slider("Насыщенность", \.saturation, 0...2)
            slider("Красочность", \.vibrance, -1...1)
            slider("Цветовой тон", \.hue, -180...180, suffix: "°")
            slider("Тени", \.shadow, -1...1)
            slider("Светлые тона", \.highlight, 0...1)
        }
    }

    private var geometry: some View {
        VStack(spacing: 9) {
            HStack {
                Toggle("Отразить по горизонтали", isOn: bind(\.mirrorX))
                Toggle("По вертикали", isOn: bind(\.mirrorY))
            }.toggleStyle(.checkbox)
            slider("Поворот", \.angle, -180...180, suffix: "°")
            slider("Масштаб", \.scale, 0.4...2)
            slider("Растяжение", \.aspect, 0.5...2)
            slider("Сдвиг по X", \.offsetX, -0.5...0.5)
            slider("Сдвиг по Y", \.offsetY, -0.5...0.5)
            slider("Трапеция по X", \.trapezoidX, -0.35...0.35)
            slider("Трапеция по Y", \.trapezoidY, -0.35...0.35)
        }
    }

    private var area: some View {
        VStack(spacing: 9) {
            HStack {
                Button("Слева") { region(0, 0.5) }
                Button("Справа") { region(0.5, 0.5) }
                Button("Весь экран") { region(0, 1) }
            }
            slider("Ширина", \.width, 0.05...1)
            slider("Высота", \.height, 0.05...1)
            slider("Слева", \.left, 0...max(0.01, 1 - image.width)).disabled(image.width >= 1)
            slider("Сверху", \.top, 0...max(0.01, 1 - image.height)).disabled(image.height >= 1)
        }
    }

    private func region(_ left: Double, _ width: Double) {
        var next = image
        next.left = left
        next.width = width
        next.top = 0
        next.height = 1
        desktop.edit(next, for: id)
    }

    private var calibration: some View {
        VStack(alignment: .leading, spacing: 8) {
            slider("Усиление Metal", \.edr, 1...min(2, controller.potentialHeadroom(id)))
            Toggle("Показать 8 градаций белого", isOn: bind(\.strip))
            Text(
                "При активном потоке увеличьте яркость до слияния двух светлых полей. Вернитесь на шаг ниже. Сохраните этот множитель как предел усиления XDR через таблицу цвета."
            )
            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            if active {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let gain = min(image.edr, controller.availableHeadroom(id))
                    HStack {
                        Text("Доступно \(gain, specifier: "%.2f")×")
                        Button("Задать предел XDR") {
                            controller.setGainLimit(gain, for: id)
                            bind(\.strip).wrappedValue = false
                        }.disabled(gain < 1.01 || !controller.supportsBoost(id))
                    }
                }
            }
        }
    }

    private func slider(
        _ label: String, _ key: WritableKeyPath<LiveImage, Double>, _ range: ClosedRange<Double>, suffix: String = " %"
    ) -> some View {
        let value = min(range.upperBound, max(range.lowerBound, image[keyPath: key]))
        let text =
            suffix == " EV" ? String(format: "%.2f", value) : String(Int((value * (suffix == "°" ? 1 : 100)).rounded()))
        return HStack(spacing: 9) {
            Text(label).frame(width: 132, alignment: .leading)
            Slider(
                value: Binding(get: { value }, set: { bind(key).wrappedValue = $0 }), in: range,
                step: suffix == "°" ? 1 : 0.01
            )
            .accessibilityLabel(label)
            Text(text + suffix).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
            Button {
                bind(key).wrappedValue = LiveImage()[keyPath: key]
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless).help("Сбросить «\(label)»")
        }
    }

    private func choose() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .plainText]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        loading = true
        desktop.warning = nil
        importTask = Task {
            defer { loading = false }
            do {
                let cube = try await Task.detached(priority: .userInitiated) { try LiveCube(DisplayLUT(url: url)) }
                    .value
                if !Task.isCancelled { bind(\.cube).wrappedValue = cube }
            } catch { if !Task.isCancelled { desktop.warning = error.localizedDescription } }
        }
    }
}
