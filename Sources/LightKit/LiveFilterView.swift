import LumaLanguage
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
                    L10n.text(
                        "Обработка рабочего стола через ScreenCaptureKit и Metal. Потребуется доступ к записи экрана. Звук не захватывается. Кадры остаются в памяти Mac.",
                        "LumaDeck uses ScreenCaptureKit and Metal to apply filters to your desktop. Allow screen recording to continue. Frames stay in memory on your Mac. Audio isn’t captured."
                    )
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
                slider(L10n.text("Смешивание", "Blend"), \.mix, 0...1)
                slider(L10n.text("Резкость", "Sharpness"), \.sharpness, 0...2)
                slider(L10n.text("Местный контраст", "Local contrast"), \.definition, 0...2)
                DisclosureGroup(L10n.text("Цвет и детали", "Color & Detail")) { color.padding(.vertical, 6) }
                DisclosureGroup(L10n.text("Отражение и геометрия", "Flipping & Geometry")) {
                    geometry.padding(.vertical, 6)
                }
                DisclosureGroup(L10n.text("Область фильтра", "Filter Area")) { area.padding(.vertical, 6) }
                if controller.potentialHeadroom(id) > 1 {
                    DisclosureGroup(L10n.text("Усиление Metal и проверка белого", "Metal Boost & White Test")) {
                        calibration.padding(.vertical, 6)
                    }
                }
                HStack {
                    Button(L10n.text("Загрузить .cube…", "Load .cube File…")) { choose() }.disabled(loading)
                    if loading { ProgressView().controlSize(.small) }
                    if let cube = image.cube {
                        Text(cube.name).lineLimit(1).truncationMode(.middle)
                        Text("\(cube.size)³").foregroundStyle(.secondary)
                        Button(L10n.text("Убрать", "Remove")) { bind(\.cube).wrappedValue = nil }.buttonStyle(.link)
                    } else {
                        Text(L10n.text("sRGB · 2–65 узлов", "sRGB · 2–65 points per axis")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.text("Сбросить", "Reset")) { desktop.edit(LiveImage(), for: id) }
                }
                Text(
                    L10n.text(
                        "Поток может запаздывать и скрывать защищённое видео. Указатель остаётся в исходных координатах. Удерживайте ⌃⌥, чтобы снять все живые фильтры.",
                        "The filtered view may lag or hide protected video. The pointer stays at its original coordinates. Hold ⌃⌥ to stop all live filters."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).padding(9).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(L10n.text("Живые фильтры рабочего стола", "Live Desktop Filters"), systemImage: "camera.filters")
                .font(.headline)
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
                Button(L10n.text("Остановить", "Stop")) { desktop.stop(id) }.buttonStyle(.borderedProminent)
                if let expiry = desktop.expiry[id] {
                    Button(L10n.text("Оставить до выхода", "Keep Until Quit")) { desktop.keep(id) }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(
                            L10n.text(
                                "Осталось \(max(0,Int(ceil(expiry.timeIntervalSince(context.date))))) с",
                                "\(max(0,Int(ceil(expiry.timeIntervalSince(context.date))))) s remaining")
                        ).monospacedDigit()
                    }
                } else {
                    Text(
                        (desktop.capturesHDR(id) ? "HDR" : "SDR")
                            + L10n.text(
                                " · экранов \(members.count)",
                                " · \(members.count) \(members.count == 1 ? "display" : "displays")")
                    ).foregroundStyle(
                        .secondary)
                }
            }
        } else if desktop.preparing {
            HStack {
                ProgressView().controlSize(.small)
                Text(L10n.text("Подготовка потока…", "Preparing capture…"))
                Button(L10n.text("Отмена", "Cancel")) { desktop.cancelStart() }
            }
        } else {
            if #available(macOS 15, *), controller.potentialHeadroom(id) > 1 {
                Toggle(L10n.text("Принимать HDR в 16-битном формате", "Capture HDR in 16-bit color"), isOn: $hdr)
                    .toggleStyle(.switch).controlSize(.small)
                if hdr {
                    Text(
                        L10n.text(
                            "Поток HDR использует больше памяти. Таблицы SDR и некоторые стили ограничивают яркие участки.",
                            "HDR capture uses more memory. SDR lookup tables and some styles can clip highlights.")
                    ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if targets != nil {
                Toggle(
                    L10n.text("Включить на экранах активной группы", "Apply to all displays in the active group"),
                    isOn: $sync
                ).toggleStyle(.switch).controlSize(.small)
            }
            HStack {
                Button(L10n.text("Примерить на 15 с", "Preview for 15 Seconds")) {
                    let ids = sync ? (targets?() ?? [id]) : [id]
                    guard
                        ids.allSatisfy({
                            controller.settings($0).boost == 1 && !controller.hasTemporaryProfile($0)
                                && controller.panelControls.levels[$0] == nil
                        })
                    else {
                        desktop.warning =
                            L10n.text(
                                "Сначала отключите прямое XDR, усиление через таблицу цвета и временный профиль ICC.",
                                "First turn off Direct XDR and XDR Boost, then remove the temporary ICC profile.")
                        return
                    }
                    controller.reference.stop()
                    desktop.start(id, targets: ids, fps: fps, hdr: hdr && controller.potentialHeadroom(id) > 1)
                }.buttonStyle(.borderedProminent).disabled(loading)
                Picker(L10n.text("Кадров/с", "Frame rate (fps)"), selection: $fps) {
                    ForEach([15, 30, 60], id: \.self) { Text("\($0)").tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 220)
            }
        }
    }

    private var picker: some View {
        VStack(spacing: 8) {
            Picker(L10n.text("Стиль", "Style"), selection: bind(\.style)) {
                ForEach(LiveStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if ![LiveStyle.plain, .mono, .noir, .comic, .invert].contains(image.style) {
                slider(L10n.text("Сила эффекта", "Strength"), \.strength, 0...1)
            }
        }
    }

    private var color: some View {
        VStack(spacing: 9) {
            slider(L10n.text("Экспозиция", "Exposure"), \.exposure, -2...2, suffix: " EV")
            slider(L10n.text("Гамма", "Gamma"), \.gamma, 0.6...1.8)
            slider(L10n.text("Контраст", "Contrast"), \.contrast, 0.6...1.5)
            slider(L10n.text("Насыщенность", "Saturation"), \.saturation, 0...2)
            slider(L10n.text("Красочность", "Vibrance"), \.vibrance, -1...1)
            slider(L10n.text("Цветовой тон", "Hue"), \.hue, -180...180, suffix: "°")
            slider(L10n.text("Тени", "Shadows"), \.shadow, -1...1)
            slider(L10n.text("Светлые тона", "Highlights"), \.highlight, 0...1)
        }
    }

    private var geometry: some View {
        VStack(spacing: 9) {
            HStack {
                Toggle(L10n.text("Отразить по горизонтали", "Flip horizontally"), isOn: bind(\.mirrorX))
                Toggle(L10n.text("По вертикали", "Flip vertically"), isOn: bind(\.mirrorY))
            }.toggleStyle(.checkbox)
            slider(L10n.text("Поворот", "Rotation"), \.angle, -180...180, suffix: "°")
            slider(L10n.text("Масштаб", "Scale"), \.scale, 0.4...2)
            slider(L10n.text("Растяжение", "Stretch"), \.aspect, 0.5...2)
            slider(L10n.text("Сдвиг по X", "Horizontal offset"), \.offsetX, -0.5...0.5)
            slider(L10n.text("Сдвиг по Y", "Vertical offset"), \.offsetY, -0.5...0.5)
            slider(L10n.text("Трапеция по X", "Horizontal keystone"), \.trapezoidX, -0.35...0.35)
            slider(L10n.text("Трапеция по Y", "Vertical keystone"), \.trapezoidY, -0.35...0.35)
        }
    }

    private var area: some View {
        VStack(spacing: 9) {
            HStack {
                Button(L10n.text("Слева", "Left")) { region(0, 0.5) }
                Button(L10n.text("Справа", "Right")) { region(0.5, 0.5) }
                Button(L10n.text("Весь экран", "Full Screen")) { region(0, 1) }
            }
            slider(L10n.text("Ширина", "Width"), \.width, 0.05...1)
            slider(L10n.text("Высота", "Height"), \.height, 0.05...1)
            slider(L10n.text("Слева", "Left"), \.left, 0...max(0.01, 1 - image.width)).disabled(image.width >= 1)
            slider(L10n.text("Сверху", "Top"), \.top, 0...max(0.01, 1 - image.height)).disabled(image.height >= 1)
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
            slider(L10n.text("Усиление Metal", "Metal Boost"), \.edr, 1...min(2, controller.potentialHeadroom(id)))
            Toggle(L10n.text("Показать 8 градаций белого", "Show 8 shades of white"), isOn: bind(\.strip))
            Text(
                L10n.text(
                    "При активном потоке увеличьте яркость до слияния двух светлых полей. Вернитесь на шаг ниже. Сохраните этот множитель как предел усиления XDR через таблицу цвета.",
                    "While capture is active, increase the boost until the two brightest patches blend together. Go back one step and save that multiplier as the limit for XDR Boost."
                )
            )
            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            if active {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let gain = min(image.edr, controller.availableHeadroom(id))
                    HStack {
                        Text(
                            L10n.text(
                                "Доступно \(gain.formatted(.number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(2))))×",
                                "\(gain.formatted(.number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(2))))× available"
                            ))
                        Button(L10n.text("Задать предел XDR", "Set XDR Limit")) {
                            controller.setGainLimit(gain, for: id)
                            bind(\.strip).wrappedValue = false
                        }.disabled(gain < 1.01 || !controller.supportsBoost(id))
                    }
                }
            }
        }
    }

    private func slider(
        _ label: String, _ key: WritableKeyPath<LiveImage, Double>, _ range: ClosedRange<Double>,
        suffix: String = L10n.text(" %", "%")
    ) -> some View {
        let value = min(range.upperBound, max(range.lowerBound, image[keyPath: key]))
        let text =
            suffix == " EV"
            ? value.formatted(.number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(2)))
            : String(Int((value * (suffix == "°" ? 1 : 100)).rounded()))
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
            .buttonStyle(.borderless).help(L10n.text("Сбросить «\(label)»", "Reset \(label)"))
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
