import SwiftUI
import UniformTypeIdentifiers
import ColorSync

public struct MonitorView: View {
    private let displayID: CGDirectDisplayID

    private let propagated: ((String, UInt16, UInt16, UInt16) -> Void)?
    public init(displayID: CGDirectDisplayID, propagated: ((String, UInt16, UInt16, UInt16) -> Void)? = nil) {
        self.displayID = displayID
        self.propagated = propagated
    }

    public var body: some View {
        MonitorPanel(id: displayID, propagated: propagated).id(displayID)
    }
}

private struct MonitorPanel: View {
    let id: CGDirectDisplayID
    let propagated: ((String, UInt16, UInt16, UInt16) -> Void)?

    @State private var snapshot: MonitorSnapshot?
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?
    @State private var proposedInput: UInt16?
    @State private var proposedPower: UInt16?
    @State private var file: EDID?
    @State private var fileError: String?
    @State private var revision = 0
    @State private var extended = false
    @State private var tv = false
    @State private var sixAxis = false
    @State private var refreshGeneration = 0
    @State private var pollSeconds = 0
    @State private var editing = false

    private var selectedCodes: [VCP] {
        guard extended else { return VCP.basic }
        return VCP.basic + VCP.advanced + (tv ? VCP.tv : []) + (sixAxis ? VCP.sixAxis : [])
    }

    private var builtIn: Bool { CGDisplayIsBuiltin(id) != 0 }
    private var screen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            information
            if !builtIn {
                controls
                if let snapshot, snapshot.edid.validBase {
                    advanced(snapshot)
                }
            }
            if let edid = snapshot?.edid { EDIDCard(edid: edid, fromFile: false) }
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Проверка EDID").fontWeight(.medium)
                            Text("Открывает копию описания монитора без изменения системы.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Открыть файл…", action: openFile)
                    }
                    if let fileError { Text(fileError).font(.callout).foregroundStyle(.red) }
                }.padding(9)
            }
            if let file { EDIDCard(edid: file, fromFile: true) }
        }
        .task(id: refreshGeneration) { if !builtIn { await refresh() } }
        .task(id: pollSeconds) {
            guard !builtIn, pollSeconds > 0 else { return }
            while !Task.isCancelled && pollSeconds > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(pollSeconds) * 1_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                if !busy && !editing && proposedInput == nil && proposedPower == nil { await refresh() }
            }
        }
        .alert(
            "Изменить питание монитора?",
            isPresented: Binding(
                get: { proposedPower != nil }, set: { if !$0 { proposedPower = nil } }), presenting: proposedPower
        ) { state in
            Button("Установить «\(VCP.powerName(state))»", role: .destructive) { change(.power, value: state) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text(
                "Изображение и управление по DDC могут пропасть. Для включения может потребоваться физическая кнопка или пульт телевизора."
            )
        }
        .alert(
            "Переключить видеовход?",
            isPresented: Binding(
                get: { proposedInput != nil }, set: { if !$0 { proposedInput = nil } }
            ), presenting: proposedInput
        ) { input in
            Button("Переключить на \(VCP.inputName(input))") { change(.input, value: input) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Изображение с Mac может исчезнуть. Чтобы вернуть его, выберите прежний вход в меню самого монитора.")
        }
    }

    private var information: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(
                        builtIn ? "Встроенный дисплей" : "Диагностика дисплея",
                        systemImage: builtIn ? "laptopcomputer" : "display"
                    )
                    .font(.headline)
                    Spacer()
                    Text("ID \(String(id))").foregroundStyle(.secondary).monospacedDigit()
                }
                Divider()
                if let mode = CGDisplayCopyDisplayMode(id) {
                    LabeledContent("Буфер изображения", value: "\(mode.pixelWidth) × \(mode.pixelHeight) пикс.")
                    LabeledContent("Рабочая область", value: "\(mode.width) × \(mode.height) пт")
                }
                if let screen {
                    if let color = screen.colorSpace?.localizedName {
                        LabeledContent("Цветовое пространство", value: color)
                    }
                    let current = screen.maximumExtendedDynamicRangeColorComponentValue
                    let peak = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
                    LabeledContent("EDR сейчас / максимум", value: String(format: "%.2f× / %.2f×", current, peak))
                }
                let identity = MonitorID(id)
                LabeledContent(
                    "Производитель / модель", value: String(format: "0x%04X / 0x%04X", identity.vendor, identity.model)
                )
                .textSelection(.enabled)
                if builtIn {
                    Divider()
                    Text(
                        "DDC/CI управляет внешними мониторами. Для этой панели используйте регулировки яркости и цвета в приложении."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(9)
        }
    }

    private var controls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Аппаратное управление", systemImage: "slider.horizontal.3").font(.headline)
                    Text("DDC/CI").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Обновить") { refreshGeneration += 1 }.disabled(busy)
                }
                if let snapshot, !snapshot.readings.isEmpty {
                    Divider()
                    ForEach([VCP.brightness, .contrast, .volume], id: \.self) { code in
                        if let value = snapshot.readings[code] {
                            MonitorSlider(code: code, reading: value, editing: $editing) { change(code, value: $0) }
                                .id("\(revision)-\(code.rawValue)")
                                .disabled(busy)
                        }
                    }
                    if let mute = snapshot.readings[.mute] {
                        Toggle(
                            VCP.mute.label,
                            isOn: Binding(
                                get: { mute.current & 255 == 1 }, set: { change(.mute, value: $0 ? 1 : 2) }
                            )
                        ).toggleStyle(.switch).disabled(busy)
                    }
                    if let input = snapshot.readings[.input] {
                        let choices = (snapshot.inputs.isEmpty ? VCP.standardInputs : snapshot.inputs)
                            .filter { input.maximum == 0 || $0 <= input.maximum }
                        Divider()
                        LabeledContent(VCP.input.label) {
                            Menu(VCP.inputName(input.current)) {
                                ForEach(choices, id: \.self) { code in
                                    Button(VCP.inputName(code)) { proposedInput = code }
                                        .disabled(code == input.current)
                                }
                            }.fixedSize().disabled(busy)
                        }
                        if snapshot.inputs.isEmpty {
                            Text(
                                "Список входов недоступен. В меню приведены стандартные коды, конкретная модель может поддерживать лишь часть из них."
                            )
                            .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                } else if let notice {
                    Text(notice).font(.callout).foregroundStyle(.secondary)
                } else if snapshot == nil && busy {
                    Text("Проверяем доступные команды монитора…").font(.callout).foregroundStyle(.secondary)
                }
            }.padding(9)
        }
    }

    private func advanced(_ current: MonitorSnapshot) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Дополнительные команды").font(.headline)
                    Spacer()
                    Picker("Опрос", selection: $pollSeconds) {
                        Text("Вручную").tag(0)
                        ForEach([5, 15, 30, 60], id: \.self) { Text("Каждые \($0) с").tag($0) }
                    }.fixedSize()
                }
                if extended {
                    HStack {
                        Toggle("Команды ТВ", isOn: $tv)
                            .onChange(of: tv) { _, _ in refreshGeneration += 1 }
                        Toggle("Коррекция по шести цветам", isOn: $sixAxis)
                            .onChange(of: sixAxis) { _, _ in refreshGeneration += 1 }
                    }
                    if let power = current.readings[.power] {
                        LabeledContent("Питание монитора") {
                            if current.powerStates.isEmpty {
                                Text(VCP.powerName(power.current) + " · только чтение").foregroundStyle(.secondary)
                            } else {
                                Menu(VCP.powerName(power.current)) {
                                    ForEach(current.powerStates, id: \.self) { state in
                                        Button(VCP.powerName(state)) { proposedPower = state }.disabled(
                                            state == power.current)
                                    }
                                }.fixedSize()
                            }
                        }
                    }
                    let extra = selectedCodes.dropFirst(VCP.basic.count).filter {
                        $0.continuous && current.readings[$0] != nil
                    }
                    if extra.isEmpty && current.readings[.power] == nil && !busy {
                        Text("Монитор не подтвердил дополнительные команды.").foregroundStyle(.secondary)
                    }
                    ForEach(extra, id: \.self) { code in
                        if let value = current.readings[code] {
                            MonitorSlider(code: code, reading: value, editing: $editing) { change(code, value: $0) }
                                .id("\(revision)-\(code.rawValue)")
                                .help("\(code.hex) · \(value.current) / \(value.maximum)")
                        }
                    }
                    if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                        Divider()
                        CustomDDC(
                            displayKey: CFUUIDCreateString(nil, uuid) as String, readings: current.readings,
                            revision: revision, editing: $editing, change: { change($0, value: $1) })
                    }
                    DisclosureGroup("Показания VCP") {
                        ForEach(VCP.allCases, id: \.self) { code in
                            if let value = current.readings[code] {
                                LabeledContent(
                                    "\(code.hex) · \(code.label)", value: "\(value.current) / \(value.maximum)")
                            }
                        }
                    }
                } else {
                    Text(
                        "Проверить регулировку каналов RGB, резкость, насыщенность, оттенок и уровни чёрного. Опрос не меняет настройки монитора."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Проверить и настроить…") {
                        extended = true
                        refreshGeneration += 1
                    }
                }
            }.padding(9).disabled(busy)
        }
    }

    @MainActor private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false; revision += 1 }
        error = nil
        notice = nil
        do {
            let result = try await MonitorControl.snapshot(for: id, codes: selectedCodes)
            guard !Task.isCancelled else { return }
            snapshot = result
            if !result.edid.validBase {
                pollSeconds = 0
                error = DDCError.invalidEDID.localizedDescription
            } else if result.readings.isEmpty {
                error = DDCError.noReply.localizedDescription
            }
        } catch is CancellationError {
            return
        } catch {
            pollSeconds = 0
            snapshot = nil
            self.error = error.localizedDescription
        }
    }

    private func change(_ code: VCP, value: UInt16) {
        guard !busy, let edid = snapshot?.edid else { return }
        busy = true
        error = nil
        notice = nil
        Task { @MainActor in
            defer { busy = false; revision += 1 }
            do {
                let change = try await MonitorControl.set(code, value: value, for: id, edid: edid)
                if let levels = change.linkedLevels {
                    propagated?(code.name, levels.before, levels.after, levels.maximum)
                }
                snapshot?.readings[code] = change.actual
                if change.actual == nil {
                    pollSeconds = 0
                    notice = "Команда отправлена. Результат не подтверждён, так как связь с монитором могла прерваться."
                }
            } catch {
                self.error = error.localizedDescription
                snapshot?.readings.removeValue(forKey: code)
            }
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Проверить"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = nil
        fileError = nil
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: 128 * 256 + 1) ?? Data()
            guard let edid = EDID(data: bytes) else {
                fileError = "Нужен двоичный файл EDID с заголовком и базовым блоком размером 128 байт."
                return
            }
            file = edid
        } catch {
            fileError = error.localizedDescription
        }
    }
}

private struct MonitorSlider: View {
    let code: VCP
    let reading: Reading
    @Binding var editing: Bool
    let commit: (UInt16) -> Void
    @State private var draft: Double?

    var body: some View {
        let value = draft ?? Double(reading.current)
        HStack {
            Text(code.label).frame(width: 138, alignment: .leading)
            Slider(
                value: Binding(get: { value }, set: { draft = $0 }),
                in: 0...Double(reading.maximum), step: 1
            ) { editing in
                self.editing = editing
                if !editing, let draft, UInt16(draft) != reading.current { commit(UInt16(draft)) }
            }.accessibilityLabel(code.label)
            Text(String(format: "%.0f %%", value * 100 / Double(reading.maximum)))
                .monospacedDigit().frame(width: 50, alignment: .trailing)
        }
    }
}

private struct EDIDCard: View {
    let edid: EDID
    let fromFile: Bool
    @State private var saveError: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label(fromFile ? "EDID из файла" : "EDID монитора", systemImage: "doc.text.magnifyingglass")
                        .font(.headline)
                    Spacer()
                    if !fromFile { Button("Сохранить EDID…", action: save) }
                }
                Divider()
                LabeledContent("Версия", value: "\(edid.version) · \(edid.data.count) байт")
                LabeledContent(
                    "Модель", value: "\(edid.manufacturer) · \(edid.name ?? String(format: "0x%04X", edid.id.model))")
                if let serial = edid.serialLabel ?? (edid.id.serial > 0 ? String(edid.id.serial) : nil) {
                    LabeledContent("Серийный номер", value: serial)
                }
                if let size = edid.dimensions { LabeledContent("Размер панели", value: size) }
                if let timing = edid.firstTiming { LabeledContent("Первый подробный режим", value: timing) }
                if !edid.features.isEmpty {
                    LabeledContent("Возможности CTA", value: edid.features.joined(separator: " · "))
                }
                LabeledContent("Дополнительные блоки", value: "\(edid.data.count / 128 - 1) из \(edid.extensionCount)")
                let valid = edid.validBase && edid.validExtensions
                Label(
                    valid ? "Контрольные суммы верны" : "Неполные данные или неверная контрольная сумма",
                    systemImage: valid ? "checkmark.circle" : "exclamationmark.triangle"
                )
                .foregroundStyle(valid ? Color.secondary : .orange).font(.callout)
                if let saveError { Text(saveError).foregroundStyle(.red).font(.callout) }
            }.padding(9).textSelection(.enabled)
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(format: "%@-%04X.edid", edid.manufacturer, edid.id.model)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try edid.data.write(to: url, options: .atomic)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }
}
