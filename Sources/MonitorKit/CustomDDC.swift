import SwiftUI

/// The label and control type are shared. Each monitor gets its own VCP
/// assignment and endpoints, since hardware ranges vary across models.
struct DDCFeature: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = ""
    var toggle = false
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
                Text("Свои регуляторы").font(.headline)
                Spacer()
                Button("Создать…") { draft = DDCFeature() }.disabled(controls.isEmpty)
            }
            Text("Название и тип общие для всех экранов. Код и диапазон выбираются отдельно для каждого монитора.")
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
                        .help("\(code.label) · \(code.hex) · \(link.start)–\(link.end)")
                    } else {
                        Text(feature.title).lineLimit(1)
                        Spacer()
                        Text(link == nil ? "Не назначен" : (link?.enabled == true ? "Недоступен" : "Выключен"))
                            .foregroundStyle(.secondary)
                    }
                    Menu {
                        Button(link == nil ? "Назначить…" : "Изменить…") { draft = feature }.disabled(controls.isEmpty)
                        if let link {
                            Button(link.enabled ? "Выключить" : "Включить") {
                                guard let code = VCP(rawValue: link.code), let reading = readings[code] else { return }
                                var next = link
                                next.enabled.toggle()
                                update { try? $0.save(feature, mapping: next, on: displayKey, reading: reading) }
                            }.disabled(VCP(rawValue: link.code).flatMap { readings[$0] }.map(link.valid) != true)
                            Button("Убрать с этого монитора") { update { $0.unlink(feature, on: displayKey) } }
                        }
                        Button("Удалить везде…", role: .destructive) { removing = feature }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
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
            "Удалить регулятор со всех дисплеев?",
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { feature in
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) { update { $0.remove(feature) } }
        } message: { feature in
            Text("«\(feature.title)» и все его назначения будут удалены. Параметры мониторов не изменятся.")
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
        Text(definition.title).frame(maxWidth: 145, alignment: .leading).lineLimit(1)
        if definition.toggle {
            Spacer()
            if ![mapping.start, mapping.end].contains(reading.current) {
                Text("Сейчас \(reading.current)").foregroundStyle(.secondary)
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
            Text(String(draft.flatMap(mapping.value) ?? reading.current)).monospacedDigit()
                .frame(width: 48, alignment: .trailing)
            if let neutral = mapping.neutral {
                Button {
                    commit(neutral)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(neutral == reading.current)
                .help("Вернуть значение \(neutral)")
                .accessibilityLabel("Вернуть \(definition.title) к \(neutral)")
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
            Text("Регулятор DDC/CI").font(.headline)
            TextField("Название", text: $feature.title)
            Picker("Тип", selection: $feature.toggle) {
                Text("Ползунок").tag(false)
                Text("Переключатель").tag(true)
            }.pickerStyle(.segmented)
            Picker("Команда", selection: $code) {
                ForEach(codes, id: \.self) { Text("\($0.label) · \($0.hex)").tag($0) }
            }.onChange(of: code) { _, next in
                start = "0"
                end = String(readings[next]?.maximum ?? 0)
                neutral = ""
                sensitivity = 0
            }
            if let reading = readings[code] {
                Text("Сейчас \(reading.current) · максимум \(reading.maximum)").foregroundStyle(.secondary)
            }
            HStack {
                Text(feature.toggle ? "Выкл." : "Слева")
                TextField("Начало", text: $start)
                Text(feature.toggle ? "Вкл." : "Справа")
                TextField("Конец", text: $end)
            }
            Text(
                "Задайте два разных значения в пределах шкалы монитора. Для обратной шкалы укажите большее значение первым."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !feature.toggle {
                HStack {
                    Text("Возврат к")
                    TextField("Не задано", text: $neutral)
                    Button("Текущее") { neutral = readings[code].map { String($0.current) } ?? "" }
                }
                Stepper("Изгиб шкалы · \(sensitivity)", value: $sensitivity, in: -10...10)
                Text(
                    "При нуле шкала линейная. Положительные значения дают больше точности слева, отрицательные — справа."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") { submit() }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 390)
    }

    private func submit() {
        feature.title = feature.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feature.title.isEmpty, feature.title.count <= 48,
            let a = UInt16(start), let b = UInt16(end), let reading = readings[code],
            feature.toggle || neutral.isEmpty || UInt16(neutral) != nil
        else {
            error = "Введите название до 48 знаков и целые значения."
            return
        }
        do {
            try save(
                feature,
                DDCAssignment(
                    code: code.rawValue, start: a, end: b,
                    sensitivity: feature.toggle ? 0 : sensitivity, neutral: feature.toggle ? nil : UInt16(neutral)),
                reading)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
