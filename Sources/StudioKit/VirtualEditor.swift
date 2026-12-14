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
                            Text(item.configuration.description).font(.caption).foregroundStyle(.secondary)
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
            }
            Spacer()
            Toggle(
                "При запуске",
                isOn: Binding(
                    get: { entry.autoConnect },
                    set: { value in
                        if value { confirmAuto = entry } else { setAuto(entry, value: false) }
                    })
            )
            .toggleStyle(.switch).controlSize(.small)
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
        let item = VirtualConfiguration(
            id: editing?.id ?? UUID(), width: mode.width, height: mode.height,
            refresh: mode.refresh, retina: mode.retina, hdr: hdr, name: name,
            autoConnect: false)
        _ = try item.validatedMode()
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
        issue = nil
    }

    private func resetEdit() {
        editing = nil
        name = ""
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
