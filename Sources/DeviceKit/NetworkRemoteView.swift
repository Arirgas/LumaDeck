import LumaLanguage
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
                    Picker(L10n.text("Протокол", "Protocol"), selection: $kind) {
                        ForEach(RemoteProtocol.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Text(kind.description).foregroundStyle(.secondary).font(.callout).fixedSize(
                        horizontal: false, vertical: true)
                    HStack {
                        TextField(L10n.text("Частный IPv4-адрес", "Private IPv4 address"), text: $ip)
                        if kind == .assistant {
                            TextField(L10n.text("Порт", "Port"), text: $port).frame(width: 65)
                        }
                        if kind.supportsTLS { Toggle("TLS", isOn: $secure) }
                    }
                    if kind == .assistant {
                        TextField("media_player.living_room", text: $entity)
                        SecureField(
                            L10n.text(
                                "Токен длительного доступа Home Assistant", "Home Assistant long-lived access token"),
                            text: $token)
                    }
                    if !secure && kind.supportsTLS {
                        Label(
                            L10n.text(
                                "Без TLS ключи передаются открыто. Используйте только доверенную локальную сеть.",
                                "Without TLS, access tokens are sent in plain text. Use only a trusted local network."),
                            systemImage: "exclamationmark.triangle"
                        ).font(.callout).foregroundStyle(.orange)
                    }
                    if kind != .musicCast {
                        HStack {
                            Button(kind.socket ? L10n.text("Подключить", "Connect") : L10n.text("Проверить", "Check")) {
                                start(.check)
                            }
                            .buttonStyle(.borderedProminent).disabled(ip.isEmpty)
                            if !token.isEmpty {
                                Button(L10n.text("Забыть ключ", "Forget Token")) { reset() }.buttonStyle(.link)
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
                        Label(L10n.text("Сетевой пульт", "Network Remote"), systemImage: "appletvremote.gen4").font(
                            .headline)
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
                                Menu(L10n.text("Выбрать вход", "Choose Input")) {
                                    ForEach(sources, id: \.self) { source in
                                        Button(source) { start(.source, source: source) }
                                    }
                                }.fixedSize()
                            } else {
                                Text(
                                    L10n.text(
                                        "Нажмите «Проверить», чтобы получить доступные входы.",
                                        "Click Check to see the available inputs.")
                                ).font(.callout)
                                    .foregroundStyle(
                                        .secondary)
                            }
                        }
                    }.padding(9)
                }.disabled(ip.isEmpty)
            }
            Text(
                L10n.text(
                    "Только локальная сеть, без поиска устройств. Ключи хранятся в памяти до смены адреса или закрытия раздела. Набор команд зависит от модели.",
                    "Uses only your local network and doesn’t scan for devices. Tokens stay in memory until you change the address or leave this section. Available commands vary by model."
                )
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
            L10n.text("Подтвердите действие", "Confirm Action"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { command in
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
            Button(L10n.text("Отправить", "Send")) { send(command, source: input) }
        } message: { command in
            Text(
                L10n.text(
                    "\(input.map { "Вход «" + $0 + "»" } ?? title(command)) · \(kind.rawValue) · \(ip)\n\nСвязь или изображение с Mac могут прерваться.",
                    "\(input.map { "Input “" + $0 + "”" } ?? title(command)) · \(kind.rawValue) · \(ip)\n\nYou may lose the connection or the picture from your Mac."
                )
            )
        }
    }

    private func title(_ button: RemoteButton) -> String {
        if button == .standby && kind == .samsung { return L10n.text("Питание", "Power") }
        if button == .standby && kind == .musicCast { return L10n.text("Ожидание", "Standby") }
        if button == .wake && kind == .musicCast { return L10n.text("Включить", "Turn On") }
        if button == .play && (kind == .roku || kind == .philips) { return L10n.text("Пуск / пауза", "Play/Pause") }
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
            status =
                kind.socket
                ? L10n.text(
                    "При необходимости подтвердите подключение на телевизоре.",
                    "If prompted, confirm the connection on your TV.") : ""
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
