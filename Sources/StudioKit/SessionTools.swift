import SwiftUI
import LumaLanguage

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
        DisclosureGroup(L10n.text("Мышь, окно и сохранение", "Pointer, Window & Presets"), isExpanded: $showControls) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker(
                        L10n.text("Мышь", "Pointer"),
                        selection: Binding(get: { pointer.mode }, set: { value in select(value) })
                    ) {
                        ForEach(pointer.modes, id: \.self) { mode in Text(mode.localizedTitle).tag(mode) }
                    }.disabled(session.frozen)
                    if pointer.canReturn {
                        Button(L10n.text("Вернуть указатель", "Return Pointer")) { pointer.returnCursor() }
                    }
                }
                if let error = pointer.error {
                    StudioIssue(message: error)
                    if pointer.mode == .disabled {
                        Button(L10n.text("Открыть универсальный доступ…", "Open Accessibility Settings…")) {
                            if let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                            {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                } else if pointer.mode == .relay {
                    Text(
                        L10n.text(
                            "Действия мыши передаются исходному окну. Нажмите Esc в окне показа, чтобы прекратить передачу.",
                            "Pointer actions are sent to the source window. Press Esc in the preview to stop forwarding them."
                        )
                    )
                    .font(.caption).foregroundStyle(.orange)
                } else if pointer.mode == .exclude {
                    Text(
                        L10n.text(
                            "При входе в область трансляции указатель вернётся на исходный экран. Для отмены выберите «Выключено».",
                            "The pointer returns to the source display when it enters the stream. Select Off to disable this behavior."
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary)
                } else if pointer.mode == .through {
                    Text(
                        L10n.text(
                            "Щелчки получает окно под показом. Отключите режим здесь для управления окном показа.",
                            "Clicks pass through to the window underneath. Turn this mode off here to interact with the preview."
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(L10n.text("Обвести область…", "Select Area…")) { session.beginCrop() }
                        .help(
                            L10n.text(
                                "Выделите прямоугольник мышью внутри показа. Return применяет кадрирование, Esc отменяет.",
                                "Drag to select an area in the preview. Press Return to crop or Esc to cancel."))
                    Picker(L10n.text("Рамка", "Border"), selection: $session.cropColor) {
                        ForEach(PointerHighlight.allCases.filter { $0 != .off }, id: \.self) { value in
                            Text(value.localizedTitle).tag(value)
                        }
                    }
                    Slider(value: $session.cropWidth, in: 1...8, step: 1).frame(width: 70).accessibilityLabel(
                        L10n.text("Толщина рамки", "Border Width"))
                    Button(L10n.text("Весь кадр", "Full Frame")) { session.effects.crop = FrameMargins() }
                }
                if session.request.kind == .display {
                    HStack {
                        Picker(L10n.text("Подсветка по указателю", "Pointer Highlight"), selection: $pointer.highlight)
                        {
                            ForEach(PointerHighlight.allCases, id: \.self) { value in
                                Text(value.localizedTitle).tag(value)
                            }
                        }
                        if pointer.highlight != .off {
                            Slider(value: $pointer.thickness, in: 1...10, step: 1)
                                .frame(width: 92).accessibilityLabel(L10n.text("Толщина рамки", "Border Width"))
                        }
                    }.disabled(session.frozen)
                        .help(
                            L10n.text(
                                "Подсветить рамку, когда указатель находится в видимой части исходного экрана.",
                                "Highlight the border when the pointer is in the visible part of the source display."))
                }
                if session.request.targetID == 0 {
                    HStack {
                        Picker(L10n.text("Уровень", "Window Level"), selection: $session.style.level) {
                            ForEach(PiPLevel.allCases, id: \.self) { level in Text(level.localizedTitle).tag(level) }
                        }
                        Button(L10n.text("К указателю", "Move to Pointer’s Display")) {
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
                            Toggle(L10n.text("Тень", "Shadow"), isOn: $session.style.shadow)
                            Toggle(L10n.text("Все рабочие столы", "All Spaces"), isOn: $session.style.allSpaces)
                            Toggle(L10n.text("Скрыть заголовок", "Hide Title Bar"), isOn: $session.style.hideTitle)
                                .disabled((session.window.tabbedWindows?.count ?? 0) > 1)
                        }
                        GridRow {
                            Toggle(L10n.text("Закрепить", "Lock Position"), isOn: $session.style.lock)
                            Toggle(L10n.text("Фиксировать размер", "Lock Size"), isOn: $session.style.fixedSize)
                            Toggle(L10n.text("Шаг 25 %", "Snap to 25%"), isOn: $session.style.snap)
                                .help(
                                    L10n.text(
                                        "При завершении изменения размера округлять до ближайших 25 %, если разница не превышает 5 пунктов. Удерживайте ⌘ для отмены.",
                                        "Snap to the nearest 25% increment if the final size is within five percentage points. Hold Command to resize freely."
                                    )
                                )
                        }
                    }.controlSize(.small)
                }
                HStack {
                    TextField(L10n.text("Название шаблона показа", "Stream preset name"), text: $saveName)
                        .textFieldStyle(.roundedBorder)
                    Button(L10n.text("Сохранить", "Save")) {
                        do {
                            try save(saveName)
                            saveName = ""
                            message = nil
                        } catch { message = error.localizedDescription }
                    }.disabled(saveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(L10n.text("Скрыть", "Hide")) {
                        pointer.disable()
                        session.window.orderOut(nil)
                    }
                }
                if let message { StudioIssue(message: message) }
                Text(
                    L10n.text(
                        "Сохраняются параметры, положение, фильтры и LUT. При запуске шаблона передача мыши выключена.",
                        "Presets include settings, window position, filters, and LUTs. Pointer forwarding is always off when you start a preset."
                    )
                )
                .font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 8)
        }
        .alert(
            L10n.text("Передавать действия мыши в исходное окно?", "Send pointer actions to the source window?"),
            isPresented: $confirmInput
        ) {
            Button(L10n.text("Передавать", "Start Forwarding")) { pointer.set(.relay) }
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.text(
                    "Щелчки, перетаскивание и прокрутка будут управлять приложениями из этого показа. Требуется универсальный доступ. Клавиатура не передаётся.",
                    "Clicks, drags, and scrolling will control the apps in this stream. Accessibility access is required. Keyboard input won’t be forwarded."
                )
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
                Label(L10n.text("Сохранённые показы", "Saved Streams"), systemImage: "bookmark").font(.headline)
                ForEach(controller.presets) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).fontWeight(.medium).lineLimit(1)
                            Text(
                                item.kind.localizedTitle + " · "
                                    + (item.destinationKey == nil
                                        ? L10n.text("Окно", "Window") : L10n.text("Весь экран", "Full Screen"))
                                    + (item.fps == 0
                                        ? L10n.text(" · Без лимита", " · Unlimited")
                                        : L10n.text(" · \(item.fps) кадр/с", " · \(item.fps) fps"))
                                    + (item.hdr ? " · HDR" : "")
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.kind == .display {
                            Toggle(
                                L10n.text("Авто", "Auto"),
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
                        Button(
                            item.kind == .display
                                ? L10n.text("Начать показ", "Start Stream")
                                : L10n.text("Выбрать источник…", "Choose Source…")
                        ) {
                            controller.restore(item)
                        }
                        .disabled(controller.busy)
                        Button {
                            removal = item
                        } label: {
                            Image(systemName: "trash")
                        }.studioActionLabel(L10n.text("Удалить шаблон", "Delete Preset"))
                    }
                }
            }.padding(9)
        }
        .alert(
            L10n.text("Начинать показ без повторного подтверждения?", "Start this stream without asking again?"),
            isPresented: Binding(
                get: { confirmAuto != nil },
                set: { if !$0 { confirmAuto = nil } }), presenting: confirmAuto
        ) { item in
            Button(L10n.text("Разрешить автопоказ", "Allow Automatic Streaming")) {
                controller.setAutomatic(item, enabled: true)
            }
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(
                L10n.text(
                    "При запуске LumaDeck и подключении экранов шаблон «\(item.name)» начнёт захват дисплея с уже выданным разрешением. Содержимое исходного экрана станет видно на экране показа. Управление мышью останется выключенным.",
                    "When you open LumaDeck or reconnect the displays, “\(item.name)” will start capturing the source display using your existing permission. Its contents will be visible on the destination display. Pointer control will stay off."
                )
            )
        }
        .alert(
            L10n.text("Удалить шаблон?", "Delete this preset?"),
            isPresented: Binding(
                get: { removal != nil },
                set: { if !$0 { removal = nil } }), presenting: removal
        ) { item in
            Button(L10n.text("Удалить", "Delete"), role: .destructive) { controller.forgetPreset(item) }
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(item.name)
        }
    }
}
