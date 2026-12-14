import SwiftUI
import UniformTypeIdentifiers

public struct MonitorView: View {
    private let displayID: CGDirectDisplayID

    public init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
    }

    public var body: some View {
        MonitorPanel(id: displayID).id(displayID)
    }
}

private struct MonitorPanel: View {
    let id: CGDirectDisplayID

    @State private var snapshot: MonitorSnapshot?
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?
    @State private var proposedInput: UInt16?
    @State private var file: EDID?
    @State private var fileError: String?
    @State private var revision = 0

    private var builtIn: Bool { CGDisplayIsBuiltin(id) != 0 }
    private var screen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            information
            if !builtIn { controls }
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
        .task { if !builtIn { await refresh() } }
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
                    Button("Обновить") { Task { await refresh() } }.disabled(busy)
                }
                if let snapshot, !snapshot.readings.isEmpty {
                    Divider()
                    ForEach([VCP.brightness, .contrast, .volume], id: \.self) { code in
                        if let value = snapshot.readings[code] {
                            MonitorSlider(code: code, reading: value) { change(code, value: $0) }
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
                        let choices: [UInt16] =
                            snapshot.inputs.isEmpty ? [1, 3, 0x0f, 0x10, 0x11, 0x12] : snapshot.inputs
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

    @MainActor private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false; revision += 1 }
        error = nil
        notice = nil
        do {
            let result = try await MonitorControl.snapshot(for: id)
            snapshot = result
            if !result.edid.validBase {
                error = DDCError.invalidEDID.localizedDescription
            } else if result.readings.isEmpty {
                error = DDCError.noReply.localizedDescription
            }
        } catch {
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
                let actual = try await MonitorControl.set(code, value: value, for: id, edid: edid)
                snapshot?.readings[code] = actual
                if actual == nil { notice = "Команда отправлена. Для проверки входа обновите показания." }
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
    let commit: (UInt16) -> Void
    @State private var draft: Double?

    var body: some View {
        let value = draft ?? Double(reading.current)
        HStack {
            Text(code.label).frame(width: 125, alignment: .leading)
            Slider(
                value: Binding(get: { value }, set: { draft = $0 }),
                in: 0...Double(reading.maximum), step: 1
            ) { editing in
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
