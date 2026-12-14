import LumaLanguage
import SwiftUI

/// The label and control type are shared. Each monitor gets its own VCP
/// assignment and endpoints, since hardware ranges vary across models.
struct DDCFeature: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = ""
    var toggle = false
    var command: Bool?
    var designation: String?
    var symbol: String?

    var kind: Int {
        get { command == true ? 2 : (toggle ? 1 : 0) }
        set { command = newValue == 2; toggle = newValue == 1 }
    }

    var icon: String {
        if let symbol, !symbol.isEmpty, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil {
            return symbol
        }
        return ["slider.horizontal.3", "switch.2", "button.programmable"][kind]
    }

    static func validName(_ alias: String) -> Bool {
        guard let first = alias.utf8.first, (97...122).contains(first), alias.utf8.count <= 32 else { return false }
        return alias.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
    }
}

struct DDCAssignment: Codable, Equatable {
    let code: UInt8
    let start: UInt16
    let end: UInt16
    var enabled = true
    var sensitivity = 0
    var neutral: UInt16?

    func valid(_ reading: Reading) -> Bool {
        guard VCP(rawValue: code)?.continuous == true, (-10...10).contains(sensitivity) else { return false }
        if let neutral, !(min(start, end)...max(start, end)).contains(neutral) { return false }
        return start != end && max(start, end) <= reading.maximum && reading.current <= reading.maximum
    }

    func position(_ raw: UInt16) -> Double {
        guard start != end, (-10...10).contains(sensitivity) else { return 0 }
        let fraction = min(1, max(0, (Double(raw) - Double(start)) / (Double(end) - Double(start))))
        return pow(fraction, pow(2, -Double(sensitivity) / 5))
    }

    func value(_ position: Double) -> UInt16? {
        guard (0...1).contains(position), start != end, (-10...10).contains(sensitivity) else { return nil }
        let fraction = pow(position, pow(2, Double(sensitivity) / 5))
        return UInt16((Double(start) + fraction * (Double(end) - Double(start))).rounded())
    }
}

struct DDCLibrary: Codable {
    var definitions: [DDCFeature] = []
    private(set) var mappings: [String: [String: DDCAssignment]] = [:]

    func mapping(_ feature: DDCFeature, on key: String) -> DDCAssignment? {
        mappings[key]?[feature.id.uuidString]
    }

    mutating func save(_ feature: DDCFeature, mapping: DDCAssignment, on key: String, reading: Reading) throws {
        guard !key.isEmpty, mapping.valid(reading),
            !feature.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            feature.title.count <= 48, feature.title.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw DDCError.invalidValue
        }
        if let alias = feature.designation {
            guard DDCFeature.validName(alias),
                !definitions.contains(where: { $0.id != feature.id && $0.designation == alias })
            else {
                throw OverrideError(
                    L10n.text(
                        "Для CLI нужно уникальное имя до 32 знаков. Начните со строчной латинской буквы. Допускаются цифры, дефис и подчёркивание.",
                        "Enter a unique command-line name of up to 32 characters. Start with a lowercase letter (a–z). You can also use numbers, hyphens, and underscores."
                    )
                )
            }
        }
        if let icon = feature.symbol, icon.utf8.count > 96 || icon.rangeOfCharacter(from: .controlCharacters) != nil {
            throw DDCError.invalidValue
        }
        if let index = definitions.firstIndex(where: { $0.id == feature.id }) {
            definitions[index] = feature
        } else {
            guard definitions.count < 64 else { throw DDCError.invalidValue }
            definitions.append(feature)
        }
        mappings[key, default: [:]][feature.id.uuidString] = mapping
    }

    mutating func unlink(_ feature: DDCFeature, on key: String) {
        mappings[key]?.removeValue(forKey: feature.id.uuidString)
    }

    mutating func remove(_ feature: DDCFeature) {
        definitions.removeAll { $0.id == feature.id }
        for key in Array(mappings.keys) { unlink(feature, on: key) }
    }
}

struct CustomDDC: View {
    let displayKey: String
    let readings: [VCP: Reading]
    let revision: Int
    @Binding var editing: Bool
    let change: (VCP, UInt16) -> Void
    @AppStorage("LumaDeck.customDDC.v1") private var data = Data()
    @State private var draft: DDCFeature?
    @State private var removing: DDCFeature?

    private var library: DDCLibrary { (try? JSONDecoder().decode(DDCLibrary.self, from: data)) ?? DDCLibrary() }
    private var controls: [VCP] { VCP.allCases.filter { $0.continuous && readings[$0] != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text("Свои регуляторы", "Custom Controls")).font(.headline)
                Spacer()
                Button(L10n.text("Создать…", "New…")) { draft = DDCFeature() }.disabled(controls.isEmpty)
            }
            Text(
                L10n.text(
                    "Название и тип общие для всех экранов. Код и диапазон выбираются отдельно для каждого монитора.",
                    "The name and type apply to all displays. Choose a separate code and range for each monitor.")
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(library.definitions) { feature in
                let link = library.mapping(feature, on: displayKey)
                HStack {
                    if let link, link.enabled, let code = VCP(rawValue: link.code),
                        let reading = readings[code], link.valid(reading)
                    {
                        ConfiguredControl(definition: feature, mapping: link, reading: reading, editing: $editing) {
                            change(code, $0)
                        }
                        .id("\(revision)-\(code.hex)-\(link.start)-\(link.end)")
                        .help(
                            "\(code.label) · \(code.hex) · \(link.start)–\(link.end)"
                                + (feature.designation.map { " · @" + $0 } ?? ""))
                    } else {
                        Text(feature.title).lineLimit(1)
                        Spacer()
                        Text(
                            link == nil
                                ? L10n.text("Не назначен", "Unassigned")
                                : (link?.enabled == true
                                    ? L10n.text("Недоступен", "Unavailable") : L10n.text("Выключен", "Disabled"))
                        )
                        .foregroundStyle(.secondary)
                    }
                    Menu {
                        Button(link == nil ? L10n.text("Назначить…", "Assign…") : L10n.text("Изменить…", "Edit…")) {
                            draft = feature
                        }.disabled(controls.isEmpty)
                        if let link {
                            Button(link.enabled ? L10n.text("Выключить", "Disable") : L10n.text("Включить", "Enable")) {
                                guard let code = VCP(rawValue: link.code), let reading = readings[code] else { return }
                                var next = link
                                next.enabled.toggle()
                                update { try? $0.save(feature, mapping: next, on: displayKey, reading: reading) }
                            }.disabled(VCP(rawValue: link.code).flatMap { readings[$0] }.map(link.valid) != true)
                            Button(L10n.text("Убрать с этого монитора", "Remove from This Monitor")) {
                                update { $0.unlink(feature, on: displayKey) }
                            }
                        }
                        Button(L10n.text("Удалить везде…", "Delete Everywhere…"), role: .destructive) {
                            removing = feature
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel(L10n.text("Параметры «\(feature.title)»", "Options for \(feature.title)"))
                }
            }
        }
        .onChange(of: draft != nil || removing != nil) { _, value in editing = value }
        .sheet(item: $draft) { item in
            DDCCustomEditor(
                feature: item, mapping: library.mapping(item, on: displayKey), codes: controls,
                readings: readings
            ) { feature, mapping, reading in
                var next = library
                try next.save(feature, mapping: mapping, on: displayKey, reading: reading)
                data = try JSONEncoder().encode(next)
            }
        }
        .alert(
            L10n.text("Удалить регулятор со всех дисплеев?", "Delete this control from all displays?"),
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { feature in
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
            Button(L10n.text("Удалить", "Delete"), role: .destructive) { update { $0.remove(feature) } }
        } message: { feature in
            Text(
                L10n.text(
                    "«\(feature.title)» и все его назначения будут удалены. Параметры мониторов не изменятся.",
                    "This deletes “\(feature.title)” and all its assignments. Your monitor settings won’t change."))
        }
    }

    private func update(_ body: (inout DDCLibrary) -> Void) {
        var next = library
        body(&next)
        if let stored = try? JSONEncoder().encode(next) { data = stored }
    }
}

private struct ConfiguredControl: View {
    let definition: DDCFeature
    let mapping: DDCAssignment
    let reading: Reading
    @Binding var editing: Bool
    let commit: (UInt16) -> Void
    @State private var draft: Double?

    var body: some View {
        let value = draft ?? mapping.position(reading.current)
        Image(systemName: definition.icon).frame(width: 18).foregroundStyle(.secondary).accessibilityHidden(true)
        Text(definition.title).frame(maxWidth: 145, alignment: .leading).lineLimit(1)
        if definition.command == true {
            Spacer()
            Button(L10n.text("Применить · \(mapping.end)", "Apply · \(mapping.end)")) { commit(mapping.end) }.disabled(
                reading.current == mapping.end)
        } else if definition.toggle {
            Spacer()
            if ![mapping.start, mapping.end].contains(reading.current) {
                Text(L10n.text("Сейчас \(reading.current)", "Current value · \(reading.current)")).foregroundStyle(
                    .secondary)
            }
            Toggle(
                definition.title,
                isOn: Binding(
                    get: { reading.current == mapping.end },
                    set: { commit($0 ? mapping.end : mapping.start) })
            )
            .toggleStyle(.switch).labelsHidden()
        } else {
            Slider(value: Binding(get: { value }, set: { draft = $0 }), in: 0...1) { editing in
                self.editing = editing
                if !editing, let draft, let target = mapping.value(draft), target != reading.current { commit(target) }
            }.accessibilityLabel(definition.title)
                .accessibilityValue(String(draft.flatMap(mapping.value) ?? reading.current))
            Text(String(draft.flatMap(mapping.value) ?? reading.current)).monospacedDigit()
                .frame(width: 48, alignment: .trailing)
            if let neutral = mapping.neutral {
                Button {
                    commit(neutral)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(neutral == reading.current)
                .help(L10n.text("Вернуть значение \(neutral)", "Reset to \(neutral)"))
                .accessibilityLabel(
                    L10n.text("Вернуть \(definition.title) к \(neutral)", "Reset \(definition.title) to \(neutral)"))
            }
        }
    }
}

private struct DDCCustomEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var feature: DDCFeature
    @State private var code: VCP
    @State private var start: String
    @State private var end: String
    @State private var neutral: String
    @State private var sensitivity: Int
    @State private var error: String?
    let codes: [VCP]
    let readings: [VCP: Reading]
    let save: (DDCFeature, DDCAssignment, Reading) throws -> Void

    init(
        feature: DDCFeature, mapping: DDCAssignment?, codes: [VCP], readings: [VCP: Reading],
        save: @escaping (DDCFeature, DDCAssignment, Reading) throws -> Void
    ) {
        self.codes = codes
        self.readings = readings
        self.save = save
        let previous = mapping.flatMap { VCP(rawValue: $0.code) }
        let selected = previous.flatMap { codes.contains($0) ? $0 : nil } ?? codes.first ?? .brightness
        let existing = selected == previous ? mapping : nil
        _feature = State(initialValue: feature)
        _code = State(initialValue: selected)
        _start = State(initialValue: String(existing?.start ?? 0))
        _end = State(initialValue: String(existing?.end ?? readings[selected]?.maximum ?? 0))
        _neutral = State(initialValue: existing?.neutral.map(String.init) ?? "")
        _sensitivity = State(initialValue: existing?.sensitivity ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Регулятор DDC/CI", "DDC/CI Control")).font(.headline)
            TextField(L10n.text("Название", "Name"), text: $feature.title)
            HStack {
                Image(systemName: feature.icon).frame(width: 18).accessibilityHidden(true)
                TextField(
                    L10n.text("Значок SF Symbols", "SF Symbol name"),
                    text: Binding(get: { feature.symbol ?? "" }, set: { feature.symbol = $0.isEmpty ? nil : $0 }))
            }
            TextField(
                L10n.text("Имя CLI без @ (необязательно)", "Command-line name without @ (optional)"),
                text: Binding(get: { feature.designation ?? "" }, set: { feature.designation = $0.isEmpty ? nil : $0 }))
            Picker(L10n.text("Тип", "Type"), selection: $feature.kind) {
                Text(L10n.text("Ползунок", "Slider")).tag(0)
                Text(L10n.text("Переключатель", "Switch")).tag(1)
                Text(L10n.text("Кнопка", "Button")).tag(2)
            }.pickerStyle(.segmented)
            Picker(L10n.text("Команда", "Command"), selection: $code) {
                ForEach(codes, id: \.self) { Text("\($0.label) · \($0.hex)").tag($0) }
            }.onChange(of: code) { _, next in
                start = "0"
                end = String(readings[next]?.maximum ?? 0)
                neutral = ""
                sensitivity = 0
            }
            if let reading = readings[code] {
                Text(
                    L10n.text(
                        "Сейчас \(reading.current) · максимум \(reading.maximum)",
                        "Current value · \(reading.current) of \(reading.maximum)")
                ).foregroundStyle(.secondary)
            }
            if feature.command == true {
                LabeledContent(L10n.text("Значение кнопки", "Button Value")) {
                    TextField(L10n.text("Значение", "Value"), text: $end).frame(width: 90)
                }
            } else {
                HStack {
                    Text(feature.toggle ? L10n.text("Выкл.", "Off") : L10n.text("Слева", "Left"))
                    TextField(L10n.text("Начало", "Start"), text: $start)
                    Text(feature.toggle ? L10n.text("Вкл.", "On") : L10n.text("Справа", "Right"))
                    TextField(L10n.text("Конец", "End"), text: $end)
                }
                Text(
                    L10n.text(
                        "Задайте два разных значения в пределах шкалы монитора. Для обратной шкалы укажите большее значение первым.",
                        "Enter two different values within the monitor’s range. To reverse the scale, enter the larger value first."
                    )
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if feature.kind == 0 {
                HStack {
                    Text(L10n.text("Возврат к", "Reset to"))
                    TextField(L10n.text("Не задано", "Not set"), text: $neutral)
                    Button(L10n.text("Текущее", "Use Current")) {
                        neutral = readings[code].map { String($0.current) } ?? ""
                    }
                }
                Stepper(
                    L10n.text("Изгиб шкалы · \(sensitivity)", "Slider curve · \(sensitivity)"), value: $sensitivity,
                    in: -10...10)
                Text(
                    L10n.text(
                        "При нуле шкала линейная. Положительные значения дают больше точности слева, отрицательные — справа.",
                        "At zero, the slider is linear. Positive values give finer control on the left, negative values on the right."
                    )
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(L10n.text("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("Сохранить", "Save")) { submit() }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 390)
    }

    private func submit() {
        feature.title = feature.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if feature.command == true { start = UInt16(end) == 0 ? "1" : "0" }
        guard !feature.title.isEmpty, feature.title.count <= 48,
            let a = UInt16(start), let b = UInt16(end), let reading = readings[code],
            feature.kind != 0 || neutral.isEmpty || UInt16(neutral) != nil
        else {
            error = L10n.text(
                "Введите название до 48 знаков и целые значения.",
                "Enter a name of up to 48 characters and use whole numbers for the values.")
            return
        }
        do {
            try save(
                feature,
                DDCAssignment(
                    code: code.rawValue, start: a, end: b,
                    sensitivity: feature.kind != 0 ? 0 : sensitivity, neutral: feature.kind != 0 ? nil : UInt16(neutral)
                ),
                reading)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct NamedDDC {
    let code: VCP
    let definition: DDCFeature
    let mapping: DDCAssignment

    init(name: String, key: String, library: DDCLibrary) throws {
        let designation = String(name.dropFirst())
        let matches = library.definitions.filter { $0.designation == designation }
        guard name.hasPrefix("@"), DDCFeature.validName(designation), matches.count == 1,
            let feature = matches.first, let assigned = library.mapping(feature, on: key), assigned.enabled,
            let parameter = VCP(rawValue: assigned.code), parameter.continuous
        else { throw DDCError.unknownFeature }
        definition = feature
        mapping = assigned
        code = parameter
    }

    static func lookup(_ name: String, display: CGDirectDisplayID) throws -> Self? {
        guard name.hasPrefix("@") else { return nil }
        let device = try OverrideDevice(display)
        try device.requireCurrent()
        guard let data = UserDefaults.standard.data(forKey: "LumaDeck.customDDC.v1"),
            let library = try? JSONDecoder().decode(DDCLibrary.self, from: data)
        else { throw DDCError.unknownFeature }
        return try Self(name: name, key: device.uuid, library: library)
    }

    func validate(_ value: UInt16, reading: Reading) throws {
        guard mapping.valid(reading),
            (min(mapping.start, mapping.end)...max(mapping.start, mapping.end)).contains(value),
            !definition.toggle || value == mapping.start || value == mapping.end,
            definition.command != true || value == mapping.end
        else { throw DDCError.invalidValue }
    }
}
