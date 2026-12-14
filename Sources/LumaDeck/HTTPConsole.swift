import AppKit
import DeckCore
import SwiftUI

@MainActor
final class HTTPConsole: ObservableObject {
    @Published private(set) var address: String?
    @Published private(set) var status: String?
    @Published private(set) var result = ""
    @Published private(set) var failed = false
    @Published var line = "status"
    private var server: LoopbackHTTPServer?
    private var copiedAt: Int?
    private var expiry: Task<Void, Never>?

    init() {}

    func start(_ deck: Deck) {
        guard server == nil else { return }
        do {
            let session = try LoopbackHTTPServer { [weak deck] command in
                guard let deck else { throw HTTPCommand.Failure.unavailable }
                guard command.readOnly || deck.preferences.allowRemote == true else { throw HTTPCommand.Failure.denied }
                return try deck.runCommand(command.arguments)
            }
            server = session
            address = "http://127.0.0.1:\(session.port)/v1/command"
            status = nil
        } catch { status = error.localizedDescription }
    }

    func stop() {
        server?.stop()
        server = nil
        clearToken()
        address = nil
        status = nil
    }

    func copyToken() {
        guard let server else { return }
        clearToken()
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(server.token, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        guard board.writeObjects([item]) else { status = "Не удалось скопировать токен."; return }
        copiedAt = board.changeCount
        status = "Токен скопирован. Через минуту он будет удалён из буфера обмена."
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            self?.clearToken()
            self?.status = nil
        }
    }

    private func clearToken() {
        expiry?.cancel()
        expiry = nil
        if let copiedAt, NSPasteboard.general.changeCount == copiedAt {
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        }
        copiedAt = nil
    }

    func run(_ deck: Deck) {
        failed = false
        do {
            if line.trimmingCharacters(in: .whitespacesAndNewlines) == "help" {
                result = """
                    Только чтение
                    status · profiles · virtuals · state ID · signal ID

                    Изменение параметров
                    light ID 1…100 · dim ID 0…90
                    temperature ID 2500…9000 · nits ID число
                    contrast ID 60…150 · gamma ID 60…180
                    red|green|blue ID 50…125 · tint ID −100…100
                    boost ID 100…200 · reset ID
                    night|tone|ambient|hdr ID on|off
                    mode ID "код режима" · preset ID номер
                    profile UUID · virtual UUID
                    """
                return
            }
            let command = try HTTPCommand(line: line)
            guard command.readOnly || deck.preferences.allowRemote == true else {
                failed = true
                result = "Изменения выключены. Разрешите команды изменения настроек в разделе «Автоматизация»."
                return
            }
            let value = try deck.runCommand(command.arguments)
            if command.readOnly, let json = try? JSONSerialization.jsonObject(with: Data(value.utf8)),
                let data = try? JSONSerialization.data(
                    withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            {
                result = String(decoding: data, as: UTF8.self)
            } else {
                result = value
            }
        } catch {
            failed = true
            result = error.localizedDescription
        }
    }
}

struct HTTPConsoleView: View {
    @EnvironmentObject var deck: Deck
    var body: some View {
        ConsoleControls(console: deck.console, deck: deck)
    }
}

private struct ConsoleControls: View {
    @ObservedObject var console: HTTPConsole
    @ObservedObject var deck: Deck

    var body: some View {
        Surface {
            Label("Консоль LumaDeck", systemImage: "chevron.left.forwardslash.chevron.right").font(.headline)
            HStack {
                TextField("status или LumaDeck ctl status", text: $console.line)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { console.run(deck) }
                Button("Выполнить") { console.run(deck) }.glassAction(prominent: true)
                    .disabled(console.line.isEmpty)
            }
            HStack {
                ForEach(["status", "profiles", "virtuals", "help"], id: \.self) { action in
                    Button(action) {
                        console.line = action; console.run(deck)
                    }.buttonStyle(.link)
                }
                Spacer()
                Menu("Состояние экрана") {
                    ForEach(deck.available) { screen in
                        Button("\(screen.name) · \(screen.id)") {
                            console.line = "state \(screen.id)"
                            console.run(deck)
                        }
                    }
                }.fixedSize().disabled(deck.available.isEmpty)
            }
            if !console.result.isEmpty {
                ScrollView {
                    Text(console.result)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(console.failed ? Color.orange : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding(10)
                }
                .frame(minHeight: 65, maxHeight: 165)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }
            Text("Принимаются команды LumaDeck. Консоль доступна и без HTTP-сервера.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Surface {
            Toggle(
                isOn: Binding(
                    get: { console.address != nil },
                    set: { enabled in
                        if enabled { console.start(deck) } else { console.stop() }
                    })
            ) {
                Label("Локальный HTTP-сервер", systemImage: "network").font(.headline)
            }.toggleStyle(.switch)
            if let address = console.address {
                Text(address).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Button("Скопировать токен") { console.copyToken() }.glassAction()
                    Button("Сменить токен и порт") {
                        console.stop(); console.start(deck)
                    }.glassAction()
                }
                Text(
                    deck.preferences.allowRemote == true
                        ? "Чтение и изменение настроек доступны по токену. Передавайте токен только доверенным программам."
                        : "Доступно только чтение. Для изменений действует общий переключатель управления из других программ."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("POST · application/json · Authorization: Bearer <токен> · [\"status\"]")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            } else {
                Text(
                    "Сервер принимает запросы на этом Mac по адресу 127.0.0.1. При каждом включении выдаётся новый токен. После перезапуска приложения сервер выключен."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let status = console.status { Text(status).foregroundStyle(.secondary).font(.callout) }
        }
    }
}
