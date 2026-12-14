import SwiftUI

@MainActor
struct VirtualEditor: View {
    @ObservedObject var controller: StudioController
    let onCreate: (VirtualConfiguration) -> Void

    @State private var width = "1920"
    @State private var height = "1080"
    @State private var refresh = "60"
    @State private var name = ""
    @State private var retina = true
    @State private var hdr = false
    @State private var additionalSizes = ""
    @State private var additionalRates = ""
    @State private var diagonal = ""
    @State private var linkedDevice: DisplayKey?
    @State private var linkRule = LinkRule.manual
    @State private var presentation = LinkPresentation.desktop
    @State private var matchAspect = false
    @State private var showModes = false
    @State private var showLinks = false
    @State private var editing: VirtualConfiguration?
    @State private var issue: String?
    @State private var confirmAuto: VirtualConfiguration?
    @State private var confirmDelete: VirtualConfiguration?

    var body: some View {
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
                    form
                } else {
                    Text("В этой версии macOS создание виртуальных экранов недоступно.")
                        .foregroundStyle(.secondary)
                }
                if let issue { StudioIssue(message: issue) }
                ForEach(controller.panels) { item in
                    Divider()
                    HStack {
                        Image(systemName: "display").foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).fontWeight(.medium).lineLimit(1)
                            Text(liveMode(item)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Отключить") { controller.removeVirtualDisplay(item.id) }
                    }
                }
                if !controller.savedDisplays.isEmpty {
                    Divider()
                    Text("Сохранённые экраны").fontWeight(.medium)
                    ForEach(controller.savedDisplays) { entry in savedRow(entry) }
                }
            }.padding(9)
        }
        .alert(
            "Подключать экран при каждом запуске?",
            isPresented: Binding(
                get: { confirmAuto != nil }, set: { if !$0 { confirmAuto = nil } }),
            presenting: confirmAuto
        ) { entry in
            Button("Подключать") { setAuto(entry, value: true) }
            Button("Отмена", role: .cancel) {}
        } message: { entry in
            Text(
                "При запуске LumaDeck экран «\(entry.name)» может изменить расстановку и запустить видеоповтор. Для сохранения изменений потребуется подтверждение."
            )
        }
        .alert(
            "Удалить сохранённый экран?",
            isPresented: Binding(
                get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            presenting: confirmDelete
        ) { entry in
            Button("Удалить", role: .destructive) {
                do {
                    try controller.forget(entry)
                    if editing?.id == entry.id { resetEdit() }
                    issue = nil
                } catch { issue = error.localizedDescription }
            }
            Button("Отмена", role: .cancel) {}
        } message: { entry in
            Text(
                "Настройки «\(entry.name)» будут удалены. Подключённый экран останется до ручного отключения или выхода из приложения."
            )
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                field("Ширина", $width)
                Button {
                    let old = width
                    width = height
                    height = old
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderless)
                .padding(.bottom, 4)
                .help("Поменять ширину и высоту местами")
                field("Высота", $height)
                field("Гц", $refresh)
                HStack {
                    Toggle("HiDPI", isOn: $retina)
                    Toggle("HDR", isOn: $hdr).disabled(!controller.supportsVirtualHDR)
                }
                .toggleStyle(.switch).controlSize(.small).padding(.bottom, 3)
                Spacer(minLength: 0)
                Button(action: create) { Label("Создать", systemImage: "plus") }.studioPrimary()
                    .disabled(editing != nil)
            }
            modesSection
            linkSection
            HStack {
                TextField("Название для сохранения", text: $name)
                    .textFieldStyle(.roundedBorder)
                if editing != nil {
                    Button("Отмена") { resetEdit() }
                }
                Button(editing == nil ? "Сохранить" : "Обновить", action: save)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let mode = try? mode() {
                Text("\(mode.pixelSize) · Экран отключится при выходе из LumaDeck.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if editing?.autoConnect == true {
                Text("После редактирования потребуется заново включить подключение при запуске.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if hdr {
                Text("Экспериментальный HDR. Если macOS не подтвердит расширенный диапазон, экран отключится.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text(
                "macOS может включить видеоповтор или переместить окна. Без подтверждения экран отключится через 15 секунд."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func savedRow(_ entry: VirtualConfiguration) -> some View {
        let active = controller.isConnected(entry)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).lineLimit(1)
                Text(entry.description).font(.caption).foregroundStyle(.secondary)
                if let link = entry.options?.link {
                    Text("\(link.display.label) · \(link.rule.rawValue)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if (entry.options?.link?.rule ?? .manual) == .manual {
                Toggle(
                    "При запуске",
                    isOn: Binding(
                        get: { entry.autoConnect },
                        set: { value in
                            if value { confirmAuto = entry } else { setAuto(entry, value: false) }
                        })
                )
                .toggleStyle(.switch).controlSize(.small)
            }
            Button(active ? "Подключён" : "Подключить") { onCreate(entry) }
                .disabled(active || !controller.supportsVirtual)
            Menu {
                Button("Изменить") { edit(entry) }.disabled(active || !controller.supportsVirtual)
                Button("Удалить…", role: .destructive) { confirmDelete = entry }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private var modesSection: some View {
        DisclosureGroup("Дополнительные разрешения и частоты", isExpanded: $showModes) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    TextField("1280×720; 1600×900", text: $additionalSizes)
                        .accessibilityLabel("Дополнительные размеры")
                    Button("Подобрать по пропорциям") {
                        guard let mode = try? mode() else { return }
                        let sizes = [0.5, 0.625, 0.75, 0.875].map { factor in
                            VirtualSize(
                                width: Int((Double(mode.width) * factor).rounded()),
                                height: Int((Double(mode.height) * factor).rounded()))
                        }.filter { $0.width >= 320 && $0.height >= 320 }
                        additionalSizes = sizes.map(\.description).joined(separator: "; ")
                    }
                }
                HStack {
                    TextField("Частоты, Гц • 30; 59,94; 120", text: $additionalRates)
                    TextField("Диагональ, дюймы", text: $diagonal).frame(width: 151)
                }
                Text(
                    "Каждое разрешение будет доступно со всеми указанными частотами, если их примет macOS. Размеры задаются в точках. Выбор режима после подключения — в разделе разрешений."
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.textFieldStyle(.roundedBorder).padding(.top, 8)
        }
    }

    private var linkSection: some View {
        DisclosureGroup("Связанный дисплей", isExpanded: $showLinks) {
            VStack(alignment: .leading, spacing: 9) {
                let targets = controller.linkTargets
                Picker(
                    "Дисплей",
                    selection: Binding(
                        get: { linkedDevice?.identity ?? "" },
                        set: { identity in
                            linkedDevice = targets.first { $0.key.identity == identity }?.key
                        })
                ) {
                    Text("Без привязки").tag("")
                    ForEach(targets) { target in
                        Text(target.key.label + " · " + String(target.id)).tag(target.key.identity)
                    }
                    if let selected = linkedDevice, !targets.contains(where: { $0.key.identity == selected.identity }) {
                        Text(selected.label + " · отключён").tag(selected.identity)
                    }
                }
                if linkedDevice != nil {
                    Picker("Подключать", selection: $linkRule) {
                        ForEach(LinkRule.allCases, id: \.self) { rule in Text(rule.rawValue).tag(rule) }
                    }
                    if linkRule != .absent {
                        Picker("Показ", selection: $presentation) {
                            ForEach(LinkPresentation.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                        }.pickerStyle(.segmented)
                        Toggle("Подогнать пропорции и ориентацию при подключении", isOn: $matchAspect)
                        if let selected = linkedDevice, matchAspect,
                            let shape = targets.first(where: { $0.key.identity == selected.identity })?.size,
                            let mode = try? configuration().modes(matching: shape).first
                        {
                            Text("С учётом пропорций · " + mode.description).font(.callout)
                        }
                        if presentation == .stream {
                            Text(
                                "После подтверждения начнётся показ виртуального рабочего стола на связанном дисплее. Требуется ранее выданное разрешение записи экрана."
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if linkRule != .manual {
                        Text(
                            "После сохранения правило сработает при запуске или при изменении подключения. Если условие перестанет выполняться, виртуальный экран отключится."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.top, 8)
        }
    }

    private func liveMode(_ panel: VirtualPanel) -> String {
        guard let mode = CGDisplayCopyDisplayMode(panel.id) else { return panel.configuration.description }
        return "\(mode.width) × \(mode.height) · " + mode.refreshRate.formatted() + " Гц"
            + (mode.pixelWidth > mode.width ? " · HiDPI" : "")
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: text).textFieldStyle(.roundedBorder)
                .monospacedDigit().frame(minWidth: 50, idealWidth: 64, maxWidth: 80)
        }
    }

    private func preset(_ title: String, _ w: Int, _ h: Int) -> some View {
        Button("\(title) · \(String(w)) × \(String(h))") {
            width = String(w)
            height = String(h)
            issue = nil
        }
    }

    private func mode() throws -> VirtualMode {
        try VirtualMode(width: width, height: height, refresh: refresh, retina: retina)
    }

    private func configuration() throws -> VirtualConfiguration {
        let mode = try mode()
        var item = VirtualConfiguration(
            id: editing?.id ?? UUID(), width: mode.width, height: mode.height,
            refresh: mode.refresh, retina: mode.retina, hdr: hdr, name: name,
            autoConnect: false)
        let diagonalInches = Double(diagonal.replacingOccurrences(of: ",", with: "."))
        if !diagonal.isEmpty && diagonalInches == nil { throw StudioError("Укажите диагональ в дюймах.") }
        let link = linkedDevice.map { target in
            DisplayLink(
                display: target, rule: linkRule, presentation: linkRule == .absent ? .desktop : presentation,
                matchAspect: linkRule != .absent && matchAspect)
        }
        item.options = try VirtualOptions(
            sizes: VirtualSize.parse(additionalSizes),
            rates: VirtualOptions.rates(from: additionalRates),
            diagonal: diagonalInches, link: link)
        _ = try item.validatedMode()
        _ = try item.modes()
        return item
    }

    private func create() {
        do {
            onCreate(try configuration())
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func save() {
        do {
            let item = try configuration()
            guard !controller.isConnected(item) else { throw StudioError("Сначала отключите этот экран.") }
            try controller.save(item)
            resetEdit()
        } catch { issue = error.localizedDescription }
    }

    private func edit(_ entry: VirtualConfiguration) {
        editing = entry
        name = entry.name
        width = String(entry.width)
        height = String(entry.height)
        refresh = entry.refresh.formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
        retina = entry.retina
        hdr = entry.hdr
        let options = entry.options ?? VirtualOptions()
        additionalSizes = options.sizes.map(\.description).joined(separator: "; ")
        additionalRates = options.rates.map { String($0) }.joined(separator: "; ")
        diagonal = options.diagonal.map { String($0) } ?? ""
        linkedDevice = options.link?.display
        linkRule = options.link?.rule ?? .manual
        presentation = options.link?.presentation ?? .desktop
        matchAspect = options.link?.matchAspect ?? false
        showModes = !additionalSizes.isEmpty || !additionalRates.isEmpty || !diagonal.isEmpty
        showLinks = linkedDevice != nil
        issue = nil
    }

    private func resetEdit() {
        editing = nil
        name = ""
        additionalSizes = ""
        additionalRates = ""
        diagonal = ""
        linkedDevice = nil
        linkRule = .manual
        presentation = .desktop
        matchAspect = false
        issue = nil
    }

    private func setAuto(_ entry: VirtualConfiguration, value: Bool) {
        do {
            var updated = entry
            updated.autoConnect = value
            try controller.save(updated)
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}
