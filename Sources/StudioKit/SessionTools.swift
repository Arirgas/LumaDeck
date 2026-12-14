import SwiftUI

@MainActor
struct SessionTools: View {
    @ObservedObject var session: CaptureSession
    @ObservedObject var pointer: PointerRelay
    let save: (String) throws -> Void
    @State private var showControls = false
    @State private var saveName = ""
    @State private var message: String?
    @State private var confirmInput = false

    var body: some View {
        DisclosureGroup("Мышь, окно и сохранение", isExpanded: $showControls) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Мышь", selection: Binding(get: { pointer.mode }, set: { value in select(value) })) {
                        ForEach(pointer.modes, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }.disabled(session.frozen)
                    if pointer.canReturn {
                        Button("Вернуть указатель") { pointer.returnCursor() }
                    }
                }
                if let error = pointer.error {
                    StudioIssue(message: error)
                    if pointer.mode == .disabled {
                        Button("Открыть универсальный доступ…") {
                            if let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                            {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                } else if pointer.mode == .relay {
                    Text(
                        "Действия мыши передаются исходному окну. Нажмите Esc в окне показа, чтобы прекратить передачу."
                    )
                    .font(.caption).foregroundStyle(.orange)
                } else if pointer.mode == .exclude {
                    Text(
                        "При входе в область трансляции указатель вернётся на исходный экран. Для отмены выберите «Выключено»."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                } else if pointer.mode == .through {
                    Text("Щелчки получает окно под показом. Отключите режим здесь для управления окном показа.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Обвести область…") { session.beginCrop() }
                        .help(
                            "Выделите прямоугольник мышью внутри показа. Return применяет кадрирование, Esc отменяет.")
                    Picker("Рамка", selection: $session.cropColor) {
                        ForEach(PointerHighlight.allCases.filter { $0 != .off }, id: \.self) { value in
                            Text(value.rawValue).tag(value)
                        }
                    }
                    Slider(value: $session.cropWidth, in: 1...8, step: 1).frame(width: 70).accessibilityLabel(
                        "Толщина рамки")
                    Button("Весь кадр") { session.effects.crop = FrameMargins() }
                }
                if session.request.kind == .display {
                    HStack {
                        Picker("Подсветка по указателю", selection: $pointer.highlight) {
                            ForEach(PointerHighlight.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                        }
                        if pointer.highlight != .off {
                            Slider(value: $pointer.thickness, in: 1...10, step: 1)
                                .frame(width: 92).accessibilityLabel("Толщина рамки")
                        }
                    }.disabled(session.frozen)
                        .help("Подсветить рамку, когда указатель находится в видимой части исходного экрана.")
                }
                if session.request.targetID == 0 {
                    HStack {
                        Picker("Уровень", selection: $session.style.level) {
                            ForEach(PiPLevel.allCases, id: \.self) { level in Text(level.rawValue).tag(level) }
                        }
                        Button("К указателю") {
                            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                            {
                                let original = session.window.screen?.visibleFrame ?? screen.visibleFrame
                                let placement = RelativeWindowFrame(
                                    identity: "", window: session.window.frame, visible: original)
                                session.window.setFrame(placement.resolved(on: screen.visibleFrame), display: true)
                                session.window.makeKeyAndOrderFront(nil)
                            }
                        }
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                        GridRow {
                            Toggle("Тень", isOn: $session.style.shadow)
                            Toggle("Все рабочие столы", isOn: $session.style.allSpaces)
                            Toggle("Скрыть заголовок", isOn: $session.style.hideTitle)
                                .disabled((session.window.tabbedWindows?.count ?? 0) > 1)
                        }
                        GridRow {
                            Toggle("Закрепить", isOn: $session.style.lock)
                            Toggle("Фиксировать размер", isOn: $session.style.fixedSize)
                            Toggle("Шаг 25 %", isOn: $session.style.snap)
                                .help(
                                    "При завершении изменения размера округлять до ближайших 25 %, если разница не превышает 5 пунктов. Удерживайте ⌘ для отмены."
                                )
                        }
                    }.controlSize(.small)
                }
                HStack {
                    TextField("Название шаблона показа", text: $saveName).textFieldStyle(.roundedBorder)
                    Button("Сохранить") {
                        do {
                            try save(saveName)
                            saveName = ""
                            message = nil
                        } catch { message = error.localizedDescription }
                    }.disabled(saveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Скрыть") {
                        pointer.disable()
                        session.window.orderOut(nil)
                    }
                }
                if let message { StudioIssue(message: message) }
                Text("Сохраняются параметры, положение, фильтры и LUT. При запуске шаблона передача мыши выключена.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 8)
        }
        .alert("Передавать действия мыши в исходное окно?", isPresented: $confirmInput) {
            Button("Передавать") { pointer.set(.relay) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(
                "Щелчки, перетаскивание и прокрутка будут управлять приложениями из этого показа. Требуется универсальный доступ. Клавиатура не передаётся."
            )
        }
    }

    private func select(_ mode: PointerMode) {
        if mode == .relay { confirmInput = true } else { pointer.set(mode) }
    }
}

@MainActor
struct SavedCaptures: View {
    @ObservedObject var controller: StudioController
    @State private var removal: StreamPreset?
    @State private var confirmAuto: StreamPreset?
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                Label("Сохранённые показы", systemImage: "bookmark").font(.headline)
                ForEach(controller.presets) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).fontWeight(.medium).lineLimit(1)
                            Text(
                                item.kind.rawValue + " · " + (item.destinationKey == nil ? "Окно" : "Весь экран")
                                    + (item.fps == 0 ? " · Без лимита" : " · \(item.fps) кадр/с")
                                    + (item.hdr ? " · HDR" : "")
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.kind == .display {
                            Toggle(
                                "Авто",
                                isOn: Binding(
                                    get: { item.automatic == true },
                                    set: { enabled in
                                        if enabled {
                                            confirmAuto = item
                                        } else {
                                            controller.setAutomatic(item, enabled: false)
                                        }
                                    })
                            ).toggleStyle(.checkbox)
                        }
                        Button(item.kind == .display ? "Начать показ" : "Выбрать источник…") {
                            controller.restore(item)
                        }
                        .disabled(controller.busy)
                        Button {
                            removal = item
                        } label: {
                            Image(systemName: "trash")
                        }.help("Удалить шаблон")
                    }
                }
            }.padding(9)
        }
        .alert(
            "Начинать показ без повторного подтверждения?",
            isPresented: Binding(
                get: { confirmAuto != nil },
                set: { if !$0 { confirmAuto = nil } }), presenting: confirmAuto
        ) { item in
            Button("Разрешить автопоказ") { controller.setAutomatic(item, enabled: true) }
            Button("Отмена", role: .cancel) {}
        } message: { item in
            Text(
                "При запуске LumaDeck и подключении экранов шаблон «\(item.name)» начнёт захват дисплея с уже выданным разрешением. Содержимое исходного экрана станет видно на экране показа. Управление мышью останется выключенным."
            )
        }
        .alert(
            "Удалить шаблон?",
            isPresented: Binding(
                get: { removal != nil },
                set: { if !$0 { removal = nil } }), presenting: removal
        ) { item in
            Button("Удалить", role: .destructive) { controller.forgetPreset(item) }
            Button("Отмена", role: .cancel) {}
        } message: { item in
            Text(item.name)
        }
    }
}
