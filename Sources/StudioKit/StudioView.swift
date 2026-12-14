import SwiftUI

@MainActor
public struct StudioView: View {
    @ObservedObject private var controller: StudioController
    private let displayID: CGDirectDisplayID
    private let onCreate: (Int, Int, Double, Bool) -> Void
    @State private var width = "1920"
    @State private var height = "1080"
    @State private var refresh = "60"
    @State private var retina = true
    @State private var virtualError: String?
    @State private var showFilters = false

    public init(
        controller: StudioController, displayID: CGDirectDisplayID,
        onCreate: @escaping (Int, Int, Double, Bool) -> Void
    ) {
        self.onCreate = onCreate
        self.controller = controller
        self.displayID = displayID
    }

    private var mode: VirtualMode? {
        try? VirtualMode(width: width, height: height, refresh: refresh, retina: retina)
    }

    private var sourceName: String {
        let id = controller.sourceID ?? displayID
        return controller.targets.first { $0.id == id }?.name ?? "Выбранный дисплей"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            virtualSection
            previewSection
        }
        .onAppear { controller.refreshScreens() }
    }

    private var virtualSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Виртуальные экраны", systemImage: "display.2").font(.headline)
                    Spacer()
                    Menu("Шаблоны") {
                        preset("HD", 1280, 720)
                        preset("Full HD", 1920, 1080)
                        preset("QHD", 2560, 1440)
                        preset("4K UHD", 3840, 2160)
                        Divider()
                        preset("16∶10", 1440, 900)
                        preset("21∶9", 3440, 1440)
                        preset("Квадрат", 1080, 1080)
                        preset("Вертикальный", 1080, 1920)
                    }
                    .fixedSize()
                    .disabled(!controller.supportsVirtual)
                }

                if controller.supportsVirtual {
                    HStack(alignment: .bottom, spacing: 10) {
                        field("Ширина", $width)
                        Button {
                            swapDimensions()
                        } label: {
                            Image(systemName: "arrow.left.arrow.right")
                        }
                        .buttonStyle(.borderless)
                        .padding(.bottom, 4)
                        .help("Поменять ширину и высоту местами")
                        field("Высота", $height)
                        field("Гц", $refresh)
                        Toggle("HiDPI", isOn: $retina)
                            .toggleStyle(.switch).controlSize(.small)
                            .padding(.bottom, 3)
                        Spacer(minLength: 0)
                        Button(action: create) {
                            Label("Создать", systemImage: "plus")
                        }
                        .studioPrimary()
                    }
                    HStack(spacing: 5) {
                        if let mode {
                            Text(mode.pixelSize).monospacedDigit()
                            Text("·")
                        }
                        Text("Экран отключится при выходе из LumaDeck.")
                    }.font(.caption).foregroundStyle(.secondary)
                    Text(
                        "macOS может включить видеоповтор или переместить окна. Без подтверждения экран отключится через 15 секунд."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("В этой версии macOS создание виртуальных экранов недоступно.")
                        .foregroundStyle(.secondary)
                }
                if let virtualError { issue(virtualError) }
                ForEach(controller.panels) { item in
                    Divider()
                    HStack {
                        Image(systemName: "display").foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).fontWeight(.medium)
                            Text(item.mode.description).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Отключить") { controller.removeVirtualDisplay(item.id) }
                    }
                }
            }
            .padding(8)
        }
    }

    private var previewSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Label("Картинка в картинке", systemImage: "pip").font(.headline)
                    Spacer()
                    if controller.isStreaming {
                        Label("Идёт показ", systemImage: "circle.fill")
                            .font(.caption).foregroundStyle(.green)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Источник", selection: $controller.chooseWindow) {
                        Text(sourceName).lineLimit(1).tag(false)
                        Text("Отдельное окно").tag(true)
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Picker("Вывод", selection: $controller.targetID) {
                            Text("Поверх окон").tag(CGDirectDisplayID(0))
                            ForEach(controller.targets) { target in
                                Text("На весь экран · \(target.name)").tag(target.id)
                            }
                        }
                        Picker("Кадры в секунду", selection: $controller.fps) {
                            ForEach([15, 24, 30, 60], id: \.self) { fps in
                                Text("\(fps) кадр/с").tag(fps)
                            }
                        }
                        .labelsHidden().frame(width: 108)
                    }
                }
                .disabled(controller.busy)

                HStack(spacing: 16) {
                    Toggle("Курсор", isOn: $controller.showCursor).disabled(controller.busy)
                    Toggle("Отразить по горизонтали", isOn: $controller.effects.mirrored)
                }

                DisclosureGroup("Поворот, фильтры и 3D LUT", isExpanded: $showFilters) {
                    VStack(spacing: 10) {
                        Picker("Поворот", selection: $controller.effects.turn) {
                            ForEach(VideoTurn.allCases, id: \.self) { turn in
                                Text("\(turn.rawValue)°").tag(turn)
                            }
                        }.pickerStyle(.segmented)
                        adjustment("Насыщенность", $controller.effects.saturation, 0...2)
                        adjustment("Контраст", $controller.effects.contrast, 0.5...1.5)
                        adjustment("Резкость", $controller.effects.sharpen, 0...1)
                        HStack {
                            Button("Открыть .cube…") { controller.importLUT() }
                                .disabled(controller.readingLUT)
                            if controller.readingLUT {
                                ProgressView().controlSize(.small)
                            } else if let lut = controller.effects.lut {
                                Text(lut.name).lineLimit(1).truncationMode(.middle)
                                Button {
                                    controller.effects.lut = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                                .help("Убрать 3D LUT")
                            }
                            Spacer(minLength: 0)
                            Button("Сбросить") { controller.effects = VideoEffects() }
                                .disabled(controller.readingLUT)
                        }
                    }
                    .padding(.top, 8)
                }
                Divider()
                if let error = controller.previewError { issue(error) }
                if controller.permissionDenied {
                    Button("Настройки записи экрана…") {
                        if let url = URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if controller.busy {
                        if !controller.isStreaming { ProgressView().controlSize(.small) }
                        Button(controller.isStreaming ? "Остановить" : "Отменить") { controller.stopPreview() }
                    } else {
                        Button {
                            controller.start(displayID: displayID)
                        } label: {
                            Label(controller.chooseWindow ? "Выбрать окно…" : "Начать показ", systemImage: "play.fill")
                        }
                        .studioPrimary()
                        .disabled(!controller.chooseWindow && controller.targetID == displayID)
                    }
                }
            }
            .padding(8)
        }
    }

    private var hint: String {
        if controller.targetID != 0 {
            if !controller.chooseWindow && controller.targetID == (controller.sourceID ?? displayID) {
                return "Для показа на весь экран выберите другой дисплей."
            }
            return "Для выхода нажмите Esc или дважды щёлкните по изображению."
        }
        return controller.chooseWindow
            ? "Выберите окно в системном меню. Звук не передаётся."
            : "Показ только на этом Mac. При первом запуске потребуется доступ к записи экрана."
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: text).textFieldStyle(.roundedBorder)
                .monospacedDigit().frame(minWidth: 56, idealWidth: 70, maxWidth: 80)
        }
    }

    private func preset(_ title: String, _ w: Int, _ h: Int) -> some View {
        Button("\(title) · \(String(w)) × \(String(h))") {
            width = String(w)
            height = String(h)
            virtualError = nil
        }
    }

    private func swapDimensions() {
        let previous = width
        width = height
        height = previous
    }

    private func create() {
        do {
            let mode = try VirtualMode(width: width, height: height, refresh: refresh, retina: retina)
            onCreate(mode.width, mode.height, mode.refresh, mode.retina)
            virtualError = nil
        } catch { virtualError = error.localizedDescription }
    }

    private func issue(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func adjustment(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(name).frame(width: 107, alignment: .leading)
            Slider(value: value, in: range, step: 0.01).accessibilityLabel(name)
            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
        }
    }
}

private extension View {
    @ViewBuilder func studioPrimary() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}
