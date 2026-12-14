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
            if busy { ProgressView("Проверка дисплея…").controlSize(.small) }
            if let problem { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let message {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(
                    .enabled)
            }
        }
        .disabled(busy)
        .task { await load() }
        .onChange(of: draft) { _, _ in trial = nil }
        .alert("Настройка дисплея", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("Закрыть") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func signalCard(_ device: OverrideDevice) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Форматы сигнала", systemImage: "waveform.path.ecg").font(.headline)
                    Spacer()
                    Button("Перечитать") { Task { await load() } }
                }
                if let signal {
                    LabeledContent(
                        "Текущая развёртка",
                        value:
                            "\(signal.width) × \(signal.height) · \(signal.hz.formatted(.number.precision(.fractionLength(0...2)))) Гц"
                    )
                    if !signal.formats.isEmpty {
                        DisclosureGroup("Возможности драйвера (\(signal.formats.count))") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(signal.formats, id: \.self) { Text($0) }
                                Text(
                                    "Часть форматов может быть недоступна на текущем подключении. Для выбора нужны совпадающие режимы QuartzCore и драйвера."
                                )
                                .font(.callout).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                        }
                    }
                } else {
                    Text("Драйвер не передал данные о форматах сигнала.").foregroundStyle(.secondary)
                }
                SignalControls(device: device, signal: $signal, physical: physical)
                if !physical {
                    Text("Для записи настроек требуется встроенная панель или внешний монитор с доступным EDID.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(9)
        }
    }

    private func nativeCard(_ device: OverrideDevice) -> some View {
        let model = NativeOverride(model: device.hardware)
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Label("Системные режимы HiDPI", systemImage: "rectangle.expand.vertical").font(.headline)
                Text(
                    "Настройки действуют на все дисплеи этой модели. После перезагрузки macOS сама определит, какие режимы использовать."
                )
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                TextField("Новое имя модели (необязательно)", text: $label).textFieldStyle(.roundedBorder)
                HStack {
                    Text("Размер в точках")
                    Spacer()
                    TextField("Ширина", text: $width).frame(width: 74)
                    Text("×")
                    TextField("Высота", text: $height).frame(width: 74)
                    Button("Добавить") {
                        perform { try add([NativeScale(Int(width) ?? 0, Int(height) ?? 0)]) }
                    }
                }
                if let ratio {
                    DisclosureGroup("Серия размеров с пропорциями \(ratio.0) × \(ratio.1)") {
                        HStack {
                            Text("От")
                            TextField("От", text: $low).frame(width: 62)
                            Text("до")
                            TextField("До", text: $high).frame(width: 62)
                            Text("Шаг")
                            TextField("Шаг", text: $increment).frame(width: 52)
                            Spacer()
                            Button("Добавить серию") {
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
                        Text("Добавлено режимов — \(scales.count)").foregroundStyle(.secondary)
                        Spacer()
                        Button("Очистить") { scales = [] }.buttonStyle(.link)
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
                                        "Удалить \(size.id)")
                                }.padding(7).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }.frame(height: min(138, CGFloat((scales.count + 2) / 3) * 40 + 4))
                }
                Divider()
                if installed {
                    Text("Установлен профиль LumaDeck. Перед новой установкой восстановите исходный файл.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Экспорт plist…") {
                        perform { try save(model.document(scales: scales, name: label), name: model.filename) }
                    }.disabled(scales.isEmpty && label.isEmpty)
                    Spacer()
                    if installed {
                        Button("Вернуть исходный файл…") { install(device, undo: true) }
                    } else {
                        Button("Установить…") { install(device, undo: false) }.buttonStyle(.borderedProminent)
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
                    Label("Редактор EDID", systemImage: "doc.badge.gearshape").font(.headline)
                    Spacer()
                    if let baseline {
                        Button("С монитора") {
                            draft = EDIDEditor.hex(baseline.data); referenceCopy = baseline.data; limits = .init()
                        }
                    }
                    Button("Открыть файл…", action: openEDID)
                }
                if !draft.isEmpty {
                    if let parsed {
                        LabeledContent(
                            parsed.name ?? parsed.manufacturer,
                            value: "EDID \(parsed.version) · \(parsed.data.count) байт")
                        if !parsed.features.isEmpty { Text(parsed.features.joined(separator: " · ")).font(.callout) }
                        if !(parsed.validBase && parsed.validExtensions) {
                            Label("Проверьте длину и контрольные суммы.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text("Не удалось прочитать EDID. Проверьте байты.").foregroundStyle(.orange)
                    }
                    DisclosureGroup("Ограничить заявленные возможности") {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Скрыть YCbCr в EDID и CTA (оставить RGB)", isOn: $limits.rgbOnly)
                            Toggle("Ограничить глубину цвета до 8 бит", isOn: $limits.eightBit)
                            Toggle("Скрыть метаданные HDR в CTA", isOn: $limits.hideHDR)
                            Toggle("Убрать выбор диапазона из CTA (QS и QY)", isOn: $limits.fixedRange)
                            TextField("Имя монитора в EDID (до 13 символов ASCII)", text: $limits.name).textFieldStyle(
                                .roundedBorder)
                            Text(
                                "Изменения затрагивают только копию. Реальный формат и диапазон выбирает драйвер. Для возврата перечитайте исходные данные."
                            )
                            .foregroundStyle(.secondary).font(.callout)
                            Button("Изменить копию") {
                                perform {
                                    let source = try EDIDEditor.parse(draft)
                                    let result = try EDIDEditor.edited(source, constraints: limits)
                                    guard result != source else {
                                        throw OverrideError("Выбранные ограничения не меняют этот EDID.")
                                    }
                                    draft = EDIDEditor.hex(result)
                                    limits = .init()
                                    message = "Копия изменена. Сохраните её в файл или примените временно."
                                }
                            }
                        }.padding(.top, 6)
                    }
                    if let baseline, let signal, let vics = try? EDIDEditor.vics(in: baseline.data) {
                        let timings = signal.timings.filter { vics.contains($0.vic) }
                        if !timings.isEmpty {
                            DisclosureGroup("Предпочтительная развёртка") {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let first = parsed?.firstTiming { LabeledContent("В копии EDID", value: first) }
                                    Menu("Заменить в копии…") {
                                        ForEach(timings) { candidate in
                                            Button(candidate.title) {
                                                perform {
                                                    let data = try candidate.apply(
                                                        to: EDIDEditor.parse(draft), original: baseline.data)
                                                    draft = EDIDEditor.hex(data)
                                                    message =
                                                        "В копию EDID добавлен предпочтительный режим "
                                                        + candidate.title
                                                }
                                            }
                                        }
                                    }.fixedSize()
                                    Text(
                                        "Заменяет первое описание развёртки. В списке только режимы CTA, которые подтвердили драйвер и сам дисплей. Формат EDID допускает тактовую частоту до 655,35 МГц. macOS может сохранить текущую развёртку."
                                    )
                                    .font(.callout).foregroundStyle(.secondary).fixedSize(
                                        horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                            }
                        }
                    }
                    DisclosureGroup("Байты EDID", isExpanded: $hexExpanded) {
                        TextEditor(text: $draft).font(.system(size: 12, design: .monospaced)).frame(height: 155)
                        HStack {
                            Button("Пересчитать суммы") {
                                perform { draft = EDIDEditor.hex(try EDIDEditor.checksums(EDIDEditor.parse(draft))) }
                            }
                            Spacer()
                            Button("Проверить") {
                                perform {
                                    try EDIDEditor.validate(EDIDEditor.parse(draft))
                                    message = "Структура и контрольные суммы верны."
                                }
                            }
                        }
                    }
                    Divider()
                    HStack {
                        Button("Проверить подмену на копии") {
                            perform {
                                guard let original = referenceCopy ?? baseline?.data else { throw DDCError.invalidEDID }
                                trial = try EDIDTrial(original: original, candidate: EDIDEditor.parse(draft))
                            }
                        }.disabled(referenceCopy == nil && baseline == nil)
                        Text("Без обращения к экрану").font(.caption).foregroundStyle(.secondary)
                    }
                    if let trial {
                        Text(trial.summary).font(.callout).textSelection(.enabled).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Сохранить EDID…") {
                            perform {
                                let data = try EDIDEditor.parse(draft)
                                try EDIDEditor.validate(data)
                                try save(data, name: "Monitor.edid")
                            }
                        }
                        Spacer()
                        if let baseline, EDIDPreview.supported && !device.builtin {
                            Button("Заводской EDID…") { preview(nil, device, baseline) }
                            Button("Применить…") {
                                perform { try preview(EDIDEditor.parse(draft), device, baseline) }
                            }.buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    Text(
                        "Загрузите двоичный EDID для редактирования и экспорта. Подмену поддерживают совместимые внешние мониторы на Apple Silicon."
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
        guard combined.count <= 128 else { throw OverrideError("Можно добавить до 128 размеров.") }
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
        message = "Файл сохранён — " + url.path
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
                throw OverrideError("Выберите двоичный файл из 1–8 блоков EDID по 128 байт.")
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
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Продолжить")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func install(_ device: OverrideDevice, undo: Bool) {
        perform {
            let model = NativeOverride(model: device.hardware)
            if !undo { try device.checkPhysical(baseline) }
            let original = undo ? nil : try model.read()
            let data = undo ? nil : try model.document(scales: scales, name: label, existing: original)
            let title = undo ? "Вернуть исходную системную конфигурацию?" : "Установить системную конфигурацию?"
            let old = original == nil ? "" : " Существующий профиль будет скопирован и дополнен."
            guard
                confirm(
                    title,
                    "Изменение коснётся всех дисплеев этой модели.\(old) Потребуются права администратора и перезагрузка. Резервная копия и запись об установке хранятся в \(model.backup).\n\nФайл — \(model.target)"
                )
            else { return }
            defer { installed = model.installed }
            try model.authorize(install: data, replacing: original, device: device)
            message =
                undo
                ? "Исходное состояние восстановлено. Перезагрузите Mac."
                : "Профиль записан. После перезагрузки проверьте список разрешений."
        }
    }

    private func preview(_ data: Data?, _ device: OverrideDevice, _ current: EDID) {
        let title = data == nil ? "Вернуть заводской EDID?" : "Временно изменить EDID?"
        guard
            confirm(
                title,
                "Экран может погаснуть. Другая временная подмена будет заменена. Текущие данные сохранятся в Application Support/LumaDeck/EDID. Если изображение не вернётся, переподключите кабель. Память монитора не изменится."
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
