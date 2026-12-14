import SwiftUI

public struct NetworkRemoteView: View {
    @State private var kind = RemoteProtocol.assistant
    @State private var ip = ""
    @State private var port = "8123"
    @State private var secure = true
    @State private var token = ""
    @State private var entity = "media_player."
    @State private var sources: [String] = []
    @State private var busy = false
    @State private var status = ""
    @State private var error = false
    @State private var pending: RemoteButton?
    @State private var input: String?
    @State private var generation = 0
    @State private var operation: Task<Void, Never>?

    private let access: any RemoteAuthorization
    public init(access: any RemoteAuthorization) { self.access = access }

    public var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            GroupBox {
                VStack(alignment: .leading, spacing: 11) {
                    Picker("Протокол", selection: $kind) {
                        ForEach(RemoteProtocol.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Text(kind.description).foregroundStyle(.secondary).font(.callout).fixedSize(
                        horizontal: false, vertical: true)
                    HStack {
                        TextField("Частный IPv4-адрес", text: $ip)
                        if kind == .assistant {
                            TextField("Порт", text: $port).frame(width: 65)
                        }
                        if kind.supportsTLS { Toggle("TLS", isOn: $secure) }
                    }
                    if kind == .assistant {
                        TextField("media_player.living_room", text: $entity)
                        SecureField("Токен длительного доступа Home Assistant", text: $token)
                    }
                    if !secure && kind.supportsTLS {
                        Label(
                            "Без TLS ключи передаются открыто. Используйте только доверенную локальную сеть.",
                            systemImage: "exclamationmark.triangle"
                        ).font(.callout).foregroundStyle(.orange)
                    }
                    if kind != .musicCast {
                        HStack {
                            Button(kind.socket ? "Подключить" : "Проверить") { start(.check) }
                                .buttonStyle(.borderedProminent).disabled(ip.isEmpty)
                            if !token.isEmpty {
                                Button("Забыть ключ") { reset() }.buttonStyle(.link)
                            }
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                        }
                    }
                    if !status.isEmpty {
                        Text(status).foregroundStyle(error ? Color.orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.textFieldStyle(.roundedBorder).padding(9)
            }
            if kind == .musicCast {
                YamahaView(host: ip, access: access).id(ip)
            } else {
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Сетевой пульт", systemImage: "appletvremote.gen4").font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110))], spacing: 8) {
                            ForEach(kind.buttons) { command in
                                Button {
                                    start(command)
                                } label: {
                                    Text(title(command)).frame(maxWidth: .infinity)
                                }
                            }
                        }
                        if kind == .assistant {
                            if !sources.isEmpty {
                                Menu("Выбрать вход") {
                                    ForEach(sources, id: \.self) { source in
                                        Button(source) { start(.source, source: source) }
                                    }
                                }.fixedSize()
                            } else {
                                Text("Нажмите «Проверить», чтобы получить доступные входы.").font(.callout)
                                    .foregroundStyle(
                                        .secondary)
                            }
                        }
                    }.padding(9)
                }.disabled(ip.isEmpty)
            }
            Text(
                "Только локальная сеть, без поиска устройств. Ключи хранятся в памяти до смены адреса или закрытия раздела. Набор команд зависит от модели."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(busy)
        .onChange(of: ip) { _, _ in reset() }
        .onChange(of: port) { _, _ in reset() }
        .onChange(of: secure) { _, _ in reset() }
        .onChange(of: kind) { _, kind in
            reset(); secure = kind.supportsTLS
        }
        .onChange(of: entity) { _, _ in sources = [] }
        .onChange(of: token) { _, _ in sources = [] }
        .onDisappear { reset() }
        .alert(
            "Подтвердите действие", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { command in
            Button("Отмена", role: .cancel) {}
            Button("Отправить") { send(command, source: input) }
        } message: { command in
            Text(
                "\(input.map { "Вход «" + $0 + "»" } ?? title(command)) · \(kind.rawValue) · \(ip)\n\nСвязь или изображение с Mac могут прерваться."
            )
        }
    }

    private func title(_ button: RemoteButton) -> String {
        if button == .standby && kind == .samsung { return "Питание" }
        if button == .standby && kind == .musicCast { return "Ожидание" }
        if button == .wake && kind == .musicCast { return "Включить" }
        if button == .play && (kind == .roku || kind == .philips) { return "Пуск / пауза" }
        return button.title
    }

    private func reset() {
        operation?.cancel()
        operation = nil
        generation += 1
        token = ""
        sources = []
        input = nil
        pending = nil
        status = ""
        busy = false
    }

    private func start(_ button: RemoteButton, source: String? = nil) {
        if button.confirm || button == .source {
            input = source
            pending = button
        } else {
            send(button, source: source)
        }
    }

    private func send(_ button: RemoteButton, source: String?) {
        guard !busy else { return }
        let current = generation
        do {
            let address = try RemoteAddress(
                host: ip, kind: kind, secure: secure, port: port, token: token, entity: entity)
            busy = true
            status = kind.socket ? "При необходимости подтвердите подключение на телевизоре." : ""
            error = false
            operation = Task { @MainActor in
                defer { if current == generation { busy = false; operation = nil } }
                do {
                    let result = try await NetworkRemote(access: access).send(button, target: address, source: source)
                    guard current == generation else { return }
                    status = result.message
                    if let key = result.token { token = key }
                    if let inputs = result.sources { sources = inputs }
                } catch {
                    guard current == generation else { return }
                    status = error.localizedDescription
                    self.error = true
                }
            }
        } catch { status = error.localizedDescription; self.error = true }
    }
}
