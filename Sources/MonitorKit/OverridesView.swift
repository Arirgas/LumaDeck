import LumaLanguage
import SwiftUI

public struct OverridesView: View {
    private let displayID: CGDirectDisplayID
    public init(displayID: CGDirectDisplayID) { self.displayID = displayID }

    public var body: some View {
        OverridePanel(id: displayID).id(displayID)
    }
}

private struct OverridePanel: View {
    let id: CGDirectDisplayID
    @State private var device: OverrideDevice?
    @State private var signal: SignalInfo?
    @State private var baseline: EDID?
    @State private var problem: String?
    @State private var message: String?
    @State private var busy = true
    @State private var installed = false
    @State private var label = ""
    @State private var width = "1600"
    @State private var height = "900"
    @State private var low = "1280"
    @State private var high = "1920"
    @State private var increment = "80"
    @State private var scales: [NativeScale] = []
    @State private var draft = ""
    @State private var referenceCopy: Data?
    @State private var trial: EDIDTrial?
    @State private var limits = EDIDEditor.Constraints()
    @State private var hexExpanded = false

    private var ratio: (Int, Int)? {
        if let signal { return (signal.width, signal.height) }
        if let mode = CGDisplayCopyDisplayMode(id) { return (mode.width, mode.height) }
        return nil
    }
    private var physical: Bool { device?.builtin == true || baseline?.validBase == true }
    private var parsed: EDID? { (try? EDIDEditor.parse(draft)).flatMap(EDID.init(data:)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if let device {
                signalCard(device)
                nativeCard(device)
                editor(device)
            }
            if busy { ProgressView(L10n.text("Проверка дисплея…", "Checking display…")).controlSize(.small) }
            if let problem { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let message {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(
                    .enabled)
            }
        }
        .disabled(busy)
        .task { await load() }
        .onChange(of: draft) { _, _ in trial = nil }
        .alert(
            L10n.text("Настройка дисплея", "Display Setup"),
            isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
        ) {
            Button(L10n.text("Закрыть", "Close")) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func signalCard(_ device: OverrideDevice) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(L10n.text("Форматы сигнала", "Signal Formats"), systemImage: "waveform.path.ecg").font(
                        .headline)
                    Spacer()
                    Button(L10n.text("Перечитать", "Refresh")) { Task { await load() } }
                }
                if let signal {
                    LabeledContent(
                        L10n.text("Текущая развёртка", "Current Timing"),
                        value:
                            L10n.text(
                                "\(signal.width) × \(signal.height) · \(signal.hz.formatted(.number.precision(.fractionLength(0...2)))) Гц",
                                "\(signal.width) × \(signal.height) · \(signal.hz.formatted(.number.precision(.fractionLength(0...2)))) Hz"
                            )
                    )
                    if !signal.formats.isEmpty {
                        DisclosureGroup(
                            L10n.text(
                                "Возможности драйвера (\(signal.formats.count))",
                                "Driver Formats (\(signal.formats.count))")
                        ) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(signal.formats, id: \.self) { Text($0) }
                                Text(
                                    L10n.text(
                                        "Часть форматов может быть недоступна на текущем подключении. Для выбора нужны совпадающие режимы QuartzCore и драйвера.",
                                        "Some formats may be unavailable on this connection. You can select a mode only when QuartzCore and the driver agree."
                                    )
                                )
                                .font(.callout).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                        }
                    }
                } else {
                    Text(
                        L10n.text(
                            "Драйвер не передал данные о форматах сигнала.",
                            "The driver didn’t report any signal formats.")
                    ).foregroundStyle(.secondary)
                }
                SignalControls(device: device, signal: $signal, physical: physical)
                if !physical {
                    Text(
                        L10n.text(
                            "Для записи настроек требуется встроенная панель или внешний монитор с доступным EDID.",
                            "To change these settings, use a built-in display or an external monitor with a readable EDID."
                        )
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(9)
        }
    }

    private func nativeCard(_ device: OverrideDevice) -> some View {
        let model = NativeOverride(model: device.hardware)
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Label(
                    L10n.text("Системные режимы HiDPI", "System HiDPI Modes"), systemImage: "rectangle.expand.vertical"
                ).font(.headline)
                Text(
                    L10n.text(
                        "Настройки действуют на все дисплеи этой модели. После перезагрузки macOS сама определит, какие режимы использовать.",
                        "These settings apply to all displays of this model. After you restart, macOS decides which modes to make available."
                    )
                )
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                TextField(L10n.text("Новое имя модели (необязательно)", "New model name (optional)"), text: $label)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Text(L10n.text("Размер в точках", "Size in Points"))
                    Spacer()
                    TextField(L10n.text("Ширина", "Width"), text: $width).frame(width: 74)
                    Text("×")
                    TextField(L10n.text("Высота", "Height"), text: $height).frame(width: 74)
                    Button(L10n.text("Добавить", "Add")) {
                        perform { try add([NativeScale(Int(width) ?? 0, Int(height) ?? 0)]) }
                    }
                }
                if let ratio {
                    DisclosureGroup(
                        L10n.text(
                            "Серия размеров с пропорциями \(ratio.0) × \(ratio.1)",
                            "Add a range of sizes with a \(ratio.0)∶\(ratio.1) aspect ratio")
                    ) {
                        HStack {
                            Text(L10n.text("От", "From"))
                            TextField(L10n.text("От", "From"), text: $low).frame(width: 62)
                            Text(L10n.text("до", "to"))
                            TextField(L10n.text("До", "To"), text: $high).frame(width: 62)
                            Text(L10n.text("Шаг", "Step"))
                            TextField(L10n.text("Шаг", "Step"), text: $increment).frame(width: 52)
                            Spacer()
                            Button(L10n.text("Добавить серию", "Add Range")) {
                                perform {
                                    try add(
                                        NativeScale.ladder(
                                            from: Int(low) ?? 0, through: Int(high) ?? 0,
                                            step: Int(increment) ?? 0, panel: ratio))
                                }
                            }
                        }.padding(.top, 6)
                    }
                }
                if !scales.isEmpty {
                    HStack {
                        Text(L10n.text("Добавлено режимов — \(scales.count)", "Modes added · \(scales.count)"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.text("Очистить", "Clear")) { scales = [] }.buttonStyle(.link)
                    }
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 146))], spacing: 7) {
                            ForEach(scales) { size in
                                HStack {
                                    Text(size.id).monospacedDigit()
                                    Spacer()
                                    Button {
                                        scales.removeAll { $0 == size }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                    }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(
                                        L10n.text("Удалить \(size.id)", "Remove \(size.id)"))
                                }.padding(7).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }.frame(height: min(138, CGFloat((scales.count + 2) / 3) * 40 + 4))
                }
                Divider()
                if installed {
                    Text(
                        L10n.text(
                            "Установлен профиль LumaDeck. Перед новой установкой восстановите исходный файл.",
                            "A LumaDeck profile is installed. Restore the original file before installing another profile."
                        )
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button(L10n.text("Экспорт plist…", "Export Property List…")) {
                        perform { try save(model.document(scales: scales, name: label), name: model.filename) }
                    }.disabled(scales.isEmpty && label.isEmpty)
                    Spacer()
                    if installed {
                        Button(L10n.text("Вернуть исходный файл…", "Restore Original File…")) {
                            install(device, undo: true)
                        }
                    } else {
                        Button(L10n.text("Установить…", "Install…")) { install(device, undo: false) }.buttonStyle(
                            .borderedProminent
                        )
                        .disabled(!physical || (scales.isEmpty && label.isEmpty))
                    }
                }
                Text(model.target).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }.padding(9)
        }
    }

    private func editor(_ device: OverrideDevice) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label(L10n.text("Редактор EDID", "EDID Editor"), systemImage: "doc.badge.gearshape").font(.headline)
                    Spacer()
                    if let baseline {
                        Button(L10n.text("С монитора", "Read from Monitor")) {
                            draft = EDIDEditor.hex(baseline.data); referenceCopy = baseline.data; limits = .init()
                        }
                    }
                    Button(L10n.text("Открыть файл…", "Open File…"), action: openEDID)
                }
                if !draft.isEmpty {
                    if let parsed {
                        LabeledContent(
                            parsed.name ?? parsed.manufacturer,
                            value: L10n.text(
                                "EDID \(parsed.version) · \(parsed.data.count) байт",
                                "EDID \(parsed.version) · \(parsed.data.count) bytes"))
                        if !parsed.features.isEmpty { Text(parsed.features.joined(separator: " · ")).font(.callout) }
                        if !(parsed.validBase && parsed.validExtensions) {
                            Label(
                                L10n.text("Проверьте длину и контрольные суммы.", "Check the length and checksums."),
                                systemImage: "exclamationmark.triangle"
                            )
                            .foregroundStyle(.orange)
                        }
                    } else {
                        Text(
                            L10n.text(
                                "Не удалось прочитать EDID. Проверьте байты.",
                                "Couldn’t read the EDID. Check the byte values.")
                        ).foregroundStyle(.orange)
                    }
                    DisclosureGroup(L10n.text("Ограничить заявленные возможности", "Limit Reported Capabilities")) {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(
                                L10n.text(
                                    "Скрыть YCbCr в EDID и CTA (оставить RGB)", "Hide YCbCr in EDID and CTA (keep RGB)"),
                                isOn: $limits.rgbOnly)
                            Toggle(
                                L10n.text("Ограничить глубину цвета до 8 бит", "Limit color depth to 8 bits"),
                                isOn: $limits.eightBit)
                            Toggle(
                                L10n.text("Скрыть метаданные HDR в CTA", "Hide HDR metadata in CTA"),
                                isOn: $limits.hideHDR)
                            Toggle(
                                L10n.text(
                                    "Убрать выбор диапазона из CTA (QS и QY)",
                                    "Remove range selection from CTA (QS and QY)"), isOn: $limits.fixedRange)
                            TextField(
                                L10n.text(
                                    "Имя монитора в EDID (до 13 символов ASCII)",
                                    "Monitor name in EDID (up to 13 ASCII characters)"), text: $limits.name
                            ).textFieldStyle(
                                .roundedBorder)
                            Text(
                                L10n.text(
                                    "Изменения затрагивают только копию. Реальный формат и диапазон выбирает драйвер. Для возврата перечитайте исходные данные.",
                                    "Only the copy will change. The driver chooses the actual format and range. To undo your edits, reload the original data."
                                )
                            )
                            .foregroundStyle(.secondary).font(.callout)
                            Button(L10n.text("Изменить копию", "Edit Copy")) {
                                perform {
                                    let source = try EDIDEditor.parse(draft)
                                    let result = try EDIDEditor.edited(source, constraints: limits)
                                    guard result != source else {
                                        throw OverrideError(
                                            L10n.text(
                                                "Выбранные ограничения не меняют этот EDID.",
                                                "The selected limits have no effect on this EDID."))
                                    }
                                    draft = EDIDEditor.hex(result)
                                    limits = .init()
                                    message = L10n.text(
                                        "Копия изменена. Сохраните её в файл или примените временно.",
                                        "The copy has been updated. Save it to a file or apply it temporarily.")
                                }
                            }
                        }.padding(.top, 6)
                    }
                    if let baseline, let signal, let vics = try? EDIDEditor.vics(in: baseline.data) {
                        let timings = signal.timings.filter { vics.contains($0.vic) }
                        if !timings.isEmpty {
                            DisclosureGroup(L10n.text("Предпочтительная развёртка", "Preferred Timing")) {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let first = parsed?.firstTiming {
                                        LabeledContent(L10n.text("В копии EDID", "In EDID Copy"), value: first)
                                    }
                                    Menu(L10n.text("Заменить в копии…", "Replace in Copy…")) {
                                        ForEach(timings) { candidate in
                                            Button(candidate.title) {
                                                perform {
                                                    let data = try candidate.apply(
                                                        to: EDIDEditor.parse(draft), original: baseline.data)
                                                    draft = EDIDEditor.hex(data)
                                                    message =
                                                        L10n.text(
                                                            "В копию EDID добавлен предпочтительный режим ",
                                                            "Preferred timing added to the EDID copy · ")
                                                        + candidate.title
                                                }
                                            }
                                        }
                                    }.fixedSize()
                                    Text(
                                        L10n.text(
                                            "Заменяет первое описание развёртки. В списке только режимы CTA, которые подтвердили драйвер и сам дисплей. Формат EDID допускает тактовую частоту до 655,35 МГц. macOS может сохранить текущую развёртку.",
                                            "This replaces the first detailed timing descriptor. Only CTA modes confirmed by both the driver and the display are listed. EDID supports pixel clocks up to 655.35 MHz. macOS may keep the current timing."
                                        )
                                    )
                                    .font(.callout).foregroundStyle(.secondary).fixedSize(
                                        horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                            }
                        }
                    }
                    DisclosureGroup(L10n.text("Байты EDID", "EDID Bytes"), isExpanded: $hexExpanded) {
                        TextEditor(text: $draft).font(.system(size: 12, design: .monospaced)).frame(height: 155)
                            .accessibilityLabel(L10n.text("Шестнадцатеричные байты EDID", "EDID bytes in hexadecimal"))
                        HStack {
                            Button(L10n.text("Пересчитать суммы", "Recalculate Checksums")) {
                                perform { draft = EDIDEditor.hex(try EDIDEditor.checksums(EDIDEditor.parse(draft))) }
                            }
                            Spacer()
                            Button(L10n.text("Проверить", "Validate")) {
                                perform {
                                    try EDIDEditor.validate(EDIDEditor.parse(draft))
                                    message = L10n.text(
                                        "Структура и контрольные суммы верны.", "The structure and checksums are valid."
                                    )
                                }
                            }
                        }
                    }
                    Divider()
                    HStack {
                        Button(L10n.text("Проверить подмену на копии", "Test Override on a Copy")) {
                            perform {
                                guard let original = referenceCopy ?? baseline?.data else { throw DDCError.invalidEDID }
                                trial = try EDIDTrial(original: original, candidate: EDIDEditor.parse(draft))
                            }
                        }.disabled(referenceCopy == nil && baseline == nil)
                        Text(L10n.text("Без обращения к экрану", "No display access required")).font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let trial {
                        Text(trial.summary).font(.callout).textSelection(.enabled).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    HStack {
                        Button(L10n.text("Сохранить EDID…", "Save EDID…")) {
                            perform {
                                let data = try EDIDEditor.parse(draft)
                                try EDIDEditor.validate(data)
                                try save(data, name: "Monitor.edid")
                            }
                        }
                        Spacer()
                        if let baseline, EDIDPreview.supported && !device.builtin {
                            Button(L10n.text("Заводской EDID…", "Restore Factory EDID…")) {
                                preview(nil, device, baseline)
                            }
                            Button(L10n.text("Применить…", "Apply…")) {
                                perform { try preview(EDIDEditor.parse(draft), device, baseline) }
                            }.buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    Text(
                        L10n.text(
                            "Загрузите двоичный EDID для редактирования и экспорта. Подмену поддерживают совместимые внешние мониторы на Apple Silicon.",
                            "Open a binary EDID file to edit and export it. On Apple silicon, you can also override the EDID of compatible external monitors."
                        )
                    )
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(9)
        }
    }

    @MainActor private func load() async {
        busy = true
        defer { busy = false }
        do {
            let item = try OverrideDevice(id)
            device = item
            signal = await SignalInfo.presenting(item)
            installed = NativeOverride(model: item.hardware).installed
            baseline = nil
            if !item.builtin {
                let read = try await MonitorControl.identification(for: id)
                baseline = read
                if draft.isEmpty { draft = EDIDEditor.hex(read.data); referenceCopy = read.data }
            }
        } catch { message = error.localizedDescription }
    }

    private func add(_ items: [NativeScale]) throws {
        let combined = Set(scales + items)
        guard combined.count <= 128 else {
            throw OverrideError(L10n.text("Можно добавить до 128 размеров.", "You can add up to 128 sizes."))
        }
        scales = combined.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
    }

    private func perform(_ action: () throws -> Void) {
        message = nil
        do { try action() } catch { problem = error.localizedDescription }
    }

    private func save(_ data: Data, name: String) throws {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try data.write(to: url, options: .atomic)
        message = L10n.text("Файл сохранён — ", "File saved to ") + url.path
    }

    private func openEDID() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 1025) ?? Data()
            guard EDID(data: data) != nil, data.count <= 1024, data.count.isMultiple(of: 128) else {
                throw OverrideError(
                    L10n.text(
                        "Выберите двоичный файл из 1–8 блоков EDID по 128 байт.",
                        "Choose a binary file containing 1 to 8 EDID blocks of 128 bytes each."))
            }
            draft = EDIDEditor.hex(data)
            referenceCopy = data
            trial = nil
            limits = .init()
            hexExpanded = true
        }
    }

    private func confirm(_ title: String, _ details: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = details
        alert.addButton(withTitle: L10n.text("Отмена", "Cancel"))
        alert.addButton(withTitle: L10n.text("Продолжить", "Continue"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func install(_ device: OverrideDevice, undo: Bool) {
        perform {
            let model = NativeOverride(model: device.hardware)
            if !undo { try device.checkPhysical(baseline) }
            let original = undo ? nil : try model.read()
            let data = undo ? nil : try model.document(scales: scales, name: label, existing: original)
            let title =
                undo
                ? L10n.text("Вернуть исходную системную конфигурацию?", "Restore the original system configuration?")
                : L10n.text("Установить системную конфигурацию?", "Install this system configuration?")
            let old =
                original == nil
                ? ""
                : L10n.text(
                    " Существующий профиль будет скопирован и дополнен.",
                    " The existing profile will be backed up and updated.")
            guard
                confirm(
                    title,
                    L10n.text(
                        "Изменение коснётся всех дисплеев этой модели.\(old) Потребуются права администратора и перезагрузка. Резервная копия и запись об установке хранятся в \(model.backup).\n\nФайл — \(model.target)",
                        "This change affects all displays of this model.\(old) You’ll need administrator privileges and a restart. The backup and installation record are stored in \(model.backup).\n\nFile · \(model.target)"
                    )
                )
            else { return }
            defer { installed = model.installed }
            try model.authorize(install: data, replacing: original, device: device)
            message =
                undo
                ? L10n.text(
                    "Исходное состояние восстановлено. Перезагрузите Mac.",
                    "Original settings restored. Restart your Mac.")
                : L10n.text(
                    "Профиль записан. После перезагрузки проверьте список разрешений.",
                    "Profile saved. Restart your Mac and check the list of resolutions.")
        }
    }

    private func preview(_ data: Data?, _ device: OverrideDevice, _ current: EDID) {
        let title =
            data == nil
            ? L10n.text("Вернуть заводской EDID?", "Restore the factory EDID?")
            : L10n.text("Временно изменить EDID?", "Temporarily override the EDID?")
        guard
            confirm(
                title,
                L10n.text(
                    "Экран может погаснуть. Другая временная подмена будет заменена. Текущие данные сохранятся в Application Support/LumaDeck/EDID. Если изображение не вернётся, переподключите кабель. Память монитора не изменится.",
                    "The screen may go blank. This replaces any temporary override. A copy of the current data will be saved in Application Support/LumaDeck/EDID. If the picture doesn’t return, reconnect the cable. The monitor’s memory won’t change."
                )
            )
        else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                message = try await EDIDPreview.apply(data, to: device, baseline: current)
                baseline = try? await MonitorControl.identification(for: id)
                signal = SignalInfo.read(for: device)
            } catch { problem = error.localizedDescription }
        }
    }
}
