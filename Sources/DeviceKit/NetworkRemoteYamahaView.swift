import LumaLanguage
import SwiftUI

struct YamahaView: View {
    let host: String
    let access: any RemoteAuthorization
    @State private var state: YamahaState?
    @State private var pending: YamahaAction?
    @State private var operation: Task<Void, Never>?
    @State private var issue: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(L10n.text("Ресивер MusicCast", "MusicCast Receiver"), systemImage: "hifispeaker.2").font(
                        .headline)
                    Spacer()
                    if operation != nil { ProgressView().controlSize(.small) }
                    Button(state == nil ? L10n.text("Проверить", "Check") : L10n.text("Обновить", "Refresh")) {
                        send(.read)
                    }.buttonStyle(.borderedProminent)
                }
                if let state {
                    Picker(
                        L10n.text("Зона", "Zone"),
                        selection: Binding(get: { state.current.id }, set: { send(.read, in: $0) })
                    ) {
                        ForEach(state.zones, id: \.id) { Text($0.id.title).tag($0.id) }
                    }.pickerStyle(.segmented)
                    Text(state.status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if !state.current.inputs.isEmpty {
                            Menu(L10n.text("Вход", "Input")) {
                                ForEach(state.current.inputs, id: \.self) { name in
                                    Button(name) { pending = .input(name) }
                                }
                            }
                        }
                        if !state.current.scenes.isEmpty {
                            Menu(L10n.text("Сцена", "Scene")) {
                                ForEach(state.current.scenes, id: \.self) { number in
                                    Button(L10n.text("Сцена \(number)", "Scene \(number)")) { pending = .scene(number) }
                                }
                            }
                        }
                        if !state.current.programs.isEmpty {
                            Menu(L10n.text("Программа звука", "Sound Program")) {
                                ForEach(state.current.programs, id: \.self) { name in
                                    Button(name) { pending = .program(name) }
                                }
                            }
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))], spacing: 8) {
                        ForEach(state.current.buttons) { command in
                            let action = YamahaAction.key(command)
                            Button {
                                if action.confirm { pending = action } else { send(action) }
                            } label: {
                                Text(action.title).frame(maxWidth: .infinity)
                            }
                        }
                    }
                    if let notice = state.notice, issue == nil {
                        Text(notice).font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let issue { Text(issue).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }.padding(9)
        }
        .disabled(host.isEmpty || operation != nil)
        .onDisappear {
            operation?.cancel(); operation = nil; pending = nil
        }
        .alert(
            L10n.text("Подтвердите действие", "Confirm Action"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { action in
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
            Button(L10n.text("Отправить", "Send")) { send(action) }
        } message: { action in
            Text(
                L10n.text(
                    "\(action.title) · \(state?.current.id.title ?? "") · \(host)\n\nСцена может изменить вход, громкость и питание. Изображение с Mac может исчезнуть.",
                    "\(action.title) · \(state?.current.id.title ?? "") · \(host)\n\nA scene can change the input, volume, and power state. The picture from your Mac may disappear."
                )
            )
        }
    }

    private func send(_ action: YamahaAction, in zone: YamahaID? = nil) {
        guard operation == nil else { return }
        let selected = zone ?? state?.current.id ?? .main
        issue = nil
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { operation = nil } }
            do {
                let target = try RemoteAddress(host: host, kind: .musicCast)
                let updated = try await NetworkRemote(access: access).yamaha(
                    target: target, zone: selected, action: action)
                guard !Task.isCancelled else { return }
                state = updated
            } catch {
                guard !Task.isCancelled else { return }
                issue = error.localizedDescription
                if action == .read { state = nil }
            }
        }
    }
}
