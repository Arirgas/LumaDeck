import SwiftUI
import LumaLanguage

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
    @State private var alternatives = [DisplayKey]()
    @State private var video = LinkedVideo()
    @State private var protectMirror = false
    @State private var orientationOnly = false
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
                    Label(L10n.text("Виртуальные экраны", "Virtual Displays"), systemImage: "display.2").font(.headline)
                    Spacer()
                    Menu(L10n.text("Шаблоны", "Presets")) {
                        preset("HD", 1280, 720)
                        preset("Full HD", 1920, 1080)
                        preset("QHD", 2560, 1440)
                        preset("4K UHD", 3840, 2160)
                        Divider()
                        preset("16∶10", 1440, 900)
                        preset("21∶9", 3440, 1440)
                        preset(L10n.text("Квадрат", "Square"), 1080, 1080)
                        preset(L10n.text("Вертикальный", "Portrait"), 1080, 1920)
                    }
                    .fixedSize()
                    .disabled(!controller.supportsVirtual)
                }
                if controller.supportsVirtual {
                    form
                } else {
                    Text(
                        L10n.text(
                            "В этой версии macOS создание виртуальных экранов недоступно.",
                            "Virtual displays aren’t available on this version of macOS.")
                    )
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
                        if controller.canResumeLinked(item) {
                            Button(L10n.text("Начать трансляцию", "Start Stream")) { controller.resumeLinked(item) }
                        }
                        Button(L10n.text("Отключить", "Disconnect")) { controller.removeVirtualDisplay(item.id) }
                    }
                }
                if !controller.savedDisplays.isEmpty {
                    Divider()
                    Text(L10n.text("Сохранённые экраны", "Saved Displays")).fontWeight(.medium)
                    ForEach(controller.savedDisplays) { entry in savedRow(entry) }
                }
            }.padding(9)
        }
        .alert(
            L10n.text("Подключать экран при каждом запуске?", "Connect this display every time LumaDeck opens?"),
            isPresented: Binding(
                get: { confirmAuto != nil }, set: { if !$0 { confirmAuto = nil } }),
            presenting: confirmAuto
        ) { entry in
            Button(L10n.text("Подключать", "Connect")) { setAuto(entry, value: true) }
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
        } message: { entry in
            Text(
                L10n.text(
                    "При запуске LumaDeck экран «\(entry.name)» может изменить расстановку и запустить видеоповтор. Для сохранения изменений потребуется подтверждение.",
                    "Connecting “\(entry.name)” at launch may change the display arrangement or turn on mirroring. You’ll be asked to confirm the changes."
                )
            )
        }
        .alert(
            L10n.text("Удалить сохранённый экран?", "Delete this saved display?"),
            isPresented: Binding(
                get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            presenting: confirmDelete
        ) { entry in
            Button(L10n.text("Удалить", "Delete"), role: .destructive) {
                do {
                    try controller.forget(entry)
                    if editing?.id == entry.id { resetEdit() }
                    issue = nil
                } catch { issue = error.localizedDescription }
            }
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
        } message: { entry in
            Text(
                L10n.text(
                    "Настройки «\(entry.name)» будут удалены. Подключённый экран останется до ручного отключения или выхода из приложения.",
                    "The settings for “\(entry.name)” will be deleted. If the display is connected, it will remain available until you disconnect it or quit LumaDeck."
                )
            )
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                field(L10n.text("Ширина", "Width"), $width)
                Button {
                    let old = width
                    width = height
                    height = old
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderless)
                .padding(.bottom, 4)
                .studioActionLabel(L10n.text("Поменять ширину и высоту местами", "Swap Width and Height"))
                field(L10n.text("Высота", "Height"), $height)
                field(L10n.text("Гц", "Hz"), $refresh)
                HStack {
                    Toggle("HiDPI", isOn: $retina)
                    Toggle("HDR", isOn: $hdr).disabled(!controller.supportsVirtualHDR)
                }
                .toggleStyle(.switch).controlSize(.small).padding(.bottom, 3)
                Spacer(minLength: 0)
                Button(action: create) { Label(L10n.text("Создать", "Create"), systemImage: "plus") }.studioPrimary()
                    .disabled(editing != nil)
            }
            modesSection
            linkSection
            HStack {
                TextField(L10n.text("Название для сохранения", "Display name"), text: $name)
                    .textFieldStyle(.roundedBorder)
                if editing != nil {
                    Button(L10n.text("Отмена", "Cancel")) { resetEdit() }
                }
                Button(editing == nil ? L10n.text("Сохранить", "Save") : L10n.text("Обновить", "Update"), action: save)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let mode = try? mode() {
                Text(
                    L10n.text(
                        "\(mode.pixelSize) · Экран отключится при выходе из LumaDeck.",
                        "\(mode.pixelSize) · The display disconnects when you quit LumaDeck.")
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            if editing?.autoConnect == true {
                Text(
                    L10n.text(
                        "После редактирования потребуется заново включить подключение при запуске.",
                        "After editing, turn on Connect at Launch again to reconnect this display automatically.")
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            if hdr {
                Text(
                    L10n.text(
                        "Экспериментальный HDR. Если macOS не подтвердит расширенный диапазон, экран отключится.",
                        "HDR is experimental. If macOS can’t confirm HDR support, the display will disconnect.")
                )
                .font(.callout).foregroundStyle(.secondary)
            }
            Text(
                L10n.text(
                    "macOS может включить видеоповтор или переместить окна. Без подтверждения экран отключится через 15 секунд.",
                    "macOS may turn on mirroring or move your windows. Confirm within 15 seconds to keep the display connected."
                )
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
                    Text("\(link.display.label) · \(link.rule.localizedTitle)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if (entry.options?.link?.rule ?? .manual) == .manual {
                Toggle(
                    L10n.text("При запуске", "Connect at Launch"),
                    isOn: Binding(
                        get: { entry.autoConnect },
                        set: { value in
                            if value { confirmAuto = entry } else { setAuto(entry, value: false) }
                        })
                )
                .toggleStyle(.switch).controlSize(.small)
            }
            Button(active ? L10n.text("Подключён", "Connected") : L10n.text("Подключить", "Connect")) {
                onCreate(entry)
            }
            .disabled(active || !controller.supportsVirtual)
            Menu {
                Button(L10n.text("Изменить", "Edit")) { edit(entry) }.disabled(active || !controller.supportsVirtual)
                Button(L10n.text("Удалить…", "Delete…"), role: .destructive) { confirmDelete = entry }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(L10n.text("Действия с экраном", "Display Actions"))
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private var modesSection: some View {
        DisclosureGroup(
            L10n.text("Дополнительные разрешения и частоты", "Additional Resolutions & Refresh Rates"),
            isExpanded: $showModes
        ) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    TextField("1280×720; 1600×900", text: $additionalSizes)
                        .accessibilityLabel(L10n.text("Дополнительные размеры", "Additional Resolutions"))
                    Button(L10n.text("Подобрать по пропорциям", "Match Aspect Ratio")) {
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
                    TextField(
                        L10n.text("Частоты, Гц • 30; 59,94; 120", "Refresh rates in Hz · 30; 59.94; 120"),
                        text: $additionalRates)
                    TextField(L10n.text("Диагональ, дюймы", "Diagonal in inches"), text: $diagonal).frame(width: 161)
                }
                Text(
                    L10n.text(
                        "Каждое разрешение будет доступно со всеми указанными частотами, если их примет macOS. Размеры задаются в точках. Выбор режима после подключения — в разделе разрешений.",
                        "Each resolution is paired with all the refresh rates macOS accepts. Enter dimensions in points. Once connected, choose a mode in Resolution."
                    )
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.textFieldStyle(.roundedBorder).padding(.top, 8)
        }
    }

    private var linkSection: some View {
        DisclosureGroup(L10n.text("Связанный дисплей", "Linked Displays"), isExpanded: $showLinks) {
            VStack(alignment: .leading, spacing: 9) {
                let targets = controller.linkTargets
                let remembered = choices(targets)
                Picker(
                    L10n.text("Дисплей", "Display"),
                    selection: Binding(
                        get: { linkedDevice?.identity ?? "" },
                        set: { identity in
                            linkedDevice = remembered.first { $0.identity == identity }
                            alternatives.removeAll { $0.identity == identity }
                            if identity.isEmpty { alternatives.removeAll() }
                        })
                ) {
                    Text(L10n.text("Без привязки", "None")).tag("")
                    ForEach(remembered, id: \.identity) { target in
                        Text(label(target, targets)).tag(target.identity)
                    }
                }
                if linkedDevice != nil {
                    alternativeSection(remembered, targets)
                    Picker(L10n.text("Подключать", "Connect"), selection: $linkRule) {
                        ForEach(LinkRule.allCases, id: \.self) { rule in Text(rule.localizedTitle).tag(rule) }
                    }
                    if linkRule != .absent {
                        Picker(L10n.text("Показ", "Display Mode"), selection: $presentation) {
                            ForEach(LinkPresentation.allCases, id: \.self) { item in Text(item.localizedTitle).tag(item)
                            }
                        }.pickerStyle(.segmented)
                        Toggle(
                            L10n.text(
                                "Подогнать пропорции и ориентацию при подключении",
                                "Match aspect ratio and orientation on connection"), isOn: $matchAspect)
                        if !matchAspect {
                            Toggle(
                                L10n.text(
                                    "Подогнать только ориентацию при подключении",
                                    "Match orientation only on connection"), isOn: $orientationOnly)
                        }
                        if let config = try? configuration(), let selected = config.options?.link?.target(in: targets),
                            let mode = try? config.modes(matching: selected.size).first
                        {
                            Text(L10n.text("Сейчас · ", "Current · ") + selected.key.label + " · " + mode.description)
                                .font(.callout)
                        }
                        if presentation == .mirror {
                            Toggle(
                                L10n.text(
                                    "Предлагать восстановить прерванный видеоповтор",
                                    "Offer to restore mirroring if it stops"), isOn: $protectMirror)
                            Text(
                                L10n.text(
                                    "При смене связанного монитора повтор требует подтверждения. Необходим режим HiDPI.",
                                    "If the linked display changes, confirm that you want to resume mirroring. Requires HiDPI."
                                )
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        if presentation == .stream {
                            linkedVideo
                            Text(
                                L10n.text(
                                    "После подтверждения начнётся показ виртуального рабочего стола на связанном дисплее. Требуется ранее выданное разрешение записи экрана.",
                                    "After you confirm, the virtual desktop will stream to the linked display. Allow screen recording before you connect."
                                )
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if linkRule != .manual {
                        Text(
                            L10n.text(
                                "После сохранения правило сработает при запуске или при изменении подключения. Если условие перестанет выполняться, виртуальный экран отключится.",
                                "The saved rule runs when LumaDeck opens or the connected displays change. The virtual display disconnects when the condition no longer applies."
                            )
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.top, 8)
        }
    }

    private func choices(_ targets: [LinkTarget]) -> [DisplayKey] {
        let saved = controller.savedDisplays.flatMap { $0.options?.link?.ordered ?? [] }
        var seen = Set<String>()
        let choices = targets.map(\.key) + saved + [linkedDevice].compactMap { $0 } + alternatives
        return choices.filter { seen.insert($0.identity).inserted }
    }

    private func label(_ key: DisplayKey, _ targets: [LinkTarget]) -> String {
        if let source = targets.first(where: { $0.key.identity == key.identity }) {
            return key.label + " · " + String(source.id)
        }
        return key.label + L10n.text(" · отключён", " · Offline")
    }

    @ViewBuilder
    private func alternativeSection(_ remembered: [DisplayKey], _ targets: [LinkTarget]) -> some View {
        let choices = remembered.filter { candidate in
            candidate.identity != linkedDevice?.identity
                && !alternatives.contains(where: { $0.identity == candidate.identity })
        }
        HStack {
            Menu(L10n.text("Добавить резервный монитор", "Add Backup Display")) {
                ForEach(choices, id: \.identity) { device in
                    Button(label(device, targets)) { alternatives.append(device) }
                }
            }.fixedSize().disabled(choices.isEmpty || alternatives.count >= 31)
            Spacer()
            if !alternatives.isEmpty {
                Button(L10n.text("Убрать резервные", "Remove Backups")) { alternatives.removeAll() }
            }
        }
        ForEach(alternatives, id: \.identity) { device in
            HStack {
                Text(label(device, targets)).lineLimit(1)
                Spacer()
                Button {
                    if let selected = linkedDevice, let index = alternatives.firstIndex(of: device) {
                        linkedDevice = device
                        alternatives[index] = selected
                    }
                } label: {
                    Image(systemName: "arrow.up.to.line")
                }.studioActionLabel(L10n.text("Сделать основным", "Make Primary"))
                Button {
                    if let index = alternatives.firstIndex(of: device), index > 0 {
                        alternatives.swapAt(index, index - 1)
                    }
                } label: {
                    Image(systemName: "arrow.up")
                }.studioActionLabel(L10n.text("Повысить приоритет", "Move Up")).disabled(device == alternatives.first)
                Button {
                    alternatives.removeAll { $0.identity == device.identity }
                } label: {
                    Image(systemName: "minus.circle")
                }.studioActionLabel(L10n.text("Убрать из списка", "Remove from List"))
            }
        }
        if !alternatives.isEmpty {
            Text(
                L10n.text(
                    "Приоритет идёт сверху вниз. Правило подключения учитывает наличие хотя бы одного из этих мониторов. Если все отключены, срабатывает обратное правило. Показ может перейти на любой из выбранных мониторов.",
                    "Displays are listed in priority order. “When Connected” applies when any linked display is connected. “When Disconnected” applies when all are offline. The stream may switch to any display on this list."
                )
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var linkedVideo: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker(L10n.text("Частота", "Frame Rate"), selection: $video.fps) {
                    Text(L10n.text("Без лимита", "Unlimited")).tag(0)
                    ForEach([1, 5, 10, 15, 24, 30, 48, 60, 90, 120, 144, 165, 200], id: \.self) { fps in
                        Text(L10n.text("\(fps) кадр/с", "\(fps) fps")).tag(fps)
                    }
                }
                Toggle(L10n.text("Курсор", "Show Pointer"), isOn: $video.cursor)
                Toggle("HDR", isOn: $video.hdr)
            }
            Picker(L10n.text("Размер кадра", "Frame Size"), selection: $video.quality) {
                ForEach(CaptureDetail.allCases, id: \.self) { value in Text(value.description).tag(value) }
            }
            Picker(L10n.text("Эффекты показа", "Stream Effects"), selection: $video.effectPreset) {
                Text(L10n.text("Без обработки", "No Effects")).tag(nil as UUID?)
                ForEach(controller.presets) { preset in Text(preset.name).tag(Optional(preset.id)) }
                if let chosen = video.effectPreset, !controller.presets.contains(where: { $0.id == chosen }) {
                    Text(L10n.text("Шаблон удалён", "Preset Deleted")).tag(Optional(chosen))
                }
            }
            if video.effectPreset != nil {
                Text(
                    L10n.text(
                        "Из шаблона применятся только геометрия, маски, цвет, фильтры и LUT. Его исходный экран и место вывода не используются.",
                        "Only geometry, masks, color, filters, and LUTs are applied. The preset’s source and destination displays are ignored."
                    )
                )
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func liveMode(_ panel: VirtualPanel) -> String {
        guard let mode = CGDisplayCopyDisplayMode(panel.id) else { return panel.configuration.description }
        return "\(mode.width) × \(mode.height) · " + StudioFormat.rate(mode.refreshRate) + L10n.text(" Гц", " Hz")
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
        if !diagonal.isEmpty && diagonalInches == nil {
            throw StudioError(L10n.text("Укажите диагональ в дюймах.", "Enter the diagonal size in inches."))
        }
        let link = linkedDevice.map { target in
            DisplayLink(
                display: target, rule: linkRule, presentation: linkRule == .absent ? .desktop : presentation,
                matchAspect: linkRule != .absent && matchAspect,
                alternatives: alternatives.isEmpty ? nil : alternatives,
                video: linkRule != .absent && presentation == .stream ? video : nil,
                protectMirror: linkRule != .absent && presentation == .mirror && protectMirror,
                orientationOnly: linkRule != .absent && !matchAspect && orientationOnly)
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
            guard !controller.isConnected(item) else {
                throw StudioError(L10n.text("Сначала отключите этот экран.", "Disconnect this display first."))
            }
            try controller.save(item)
            resetEdit()
        } catch { issue = error.localizedDescription }
    }

    private func edit(_ entry: VirtualConfiguration) {
        editing = entry
        name = entry.name
        width = String(entry.width)
        height = String(entry.height)
        refresh = StudioFormat.editable(entry.refresh)
        retina = entry.retina
        hdr = entry.hdr
        let options = entry.options ?? VirtualOptions()
        additionalSizes = options.sizes.map(\.description).joined(separator: "; ")
        additionalRates = options.rates.map(StudioFormat.editable).joined(separator: "; ")
        diagonal = options.diagonal.map(StudioFormat.editable) ?? ""
        linkedDevice = options.link?.display
        alternatives = options.link?.alternatives ?? []
        protectMirror = options.link?.protectMirror ?? false
        video = options.link?.video ?? LinkedVideo()
        orientationOnly = options.link?.orientationOnly ?? false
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
        alternatives.removeAll()
        video = LinkedVideo()
        orientationOnly = false
        protectMirror = false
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
