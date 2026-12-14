import LumaLanguage
import AppKit
import ApplicationServices
import DeckCore
import SwiftUI

@MainActor
final class WindowRecall: ObservableObject {
    var mayRestore: () -> Bool = { true }
    @Published private(set) var snapshots: [WindowSnapshot] = []
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var canUndo = false

    private static let key = "LumaDeck.WindowPositions.v1"
    private var previous: [MovedWindow] = []
    private var undoDesktops: [WindowDesktop] = []
    private var topology: [String]?
    private var scheduled: Task<Void, Never>?
    private var generation = UUID()

    init() {
        topology = WindowDesktop.signature(Self.desktops())
        if let data = UserDefaults.standard.data(forKey: Self.key),
            let items = try? PropertyListDecoder().decode([WindowSnapshot].self, from: data)
        {
            var seen = Set<UUID>()
            snapshots = items.filter { seen.insert($0.id).inserted }
        }
    }

    private static func desktops() -> [WindowDesktop] {
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        return NSScreen.screens.compactMap { screen in
            guard
                let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay
            else { return nil }
            let frame = WindowDesktop.accessibilityFrame(screen.visibleFrame, mainHeight: mainHeight)
            return WindowDesktop(key: Screen.key(for: id), usable: frame)
        }.sorted { $0.key < $1.key }
    }

    func changed(_ screens: [Screen]) {
        let current = screens.filter { $0.active && $0.mirroredBy == 0 }.map(\.key).sorted()
        if Self.desktops() != undoDesktops { forgetUndo() }
        guard current != topology else { return }
        topology = current
        generation = UUID()
        scheduled?.cancel()
        guard let item = snapshots.first(where: { $0.automatic && $0.signature == current }) else { return }
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            // A display confirmation or a profile may still be in progress.
            for _ in 0..<45 {
                guard !Task.isCancelled, let self,
                    self.snapshots.contains(where: { $0.automatic && $0.id == item.id })
                else { return }
                if !self.busy, self.mayRestore(), WindowDesktop.signature(Self.desktops()) == current {
                    self.restore(item)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func persist(_ list: [WindowSnapshot]) {
        do {
            let data = try PropertyListEncoder().encode(list)
            UserDefaults.standard.set(data, forKey: Self.key)
            snapshots = list
        } catch { message = error.localizedDescription }
    }

    func remove(_ item: WindowSnapshot) {
        guard !busy else { return }
        persist(snapshots.filter { $0.id != item.id })
    }

    func automatic(_ item: WindowSnapshot, enabled: Bool) {
        guard !busy else { return }
        persist(WindowSnapshot.settingAutomatic(item.id, enabled: enabled, in: snapshots))
    }

    private func forgetUndo() {
        previous.removeAll()
        undoDesktops.removeAll()
        canUndo = false
    }

    private func permitted() -> Bool {
        guard !busy, mayRestore() else { return false }
        guard AXIsProcessTrusted() else {
            message = L10n.text(
                "Включите универсальный доступ для LumaDeck в настройках macOS.",
                "Allow LumaDeck in System Settings → Privacy & Security → Accessibility.")
            return false
        }
        return true
    }

    private func collect(
        salt: UUID, apps: Set<String>? = nil,
        perform: @escaping ([ActiveWindow], [WindowDesktop]) async -> Void
    ) {
        guard permitted() else { return }
        let desktops = Self.desktops()
        guard WindowDesktop.signature(desktops) != nil else {
            message = L10n.text(
                "Не удалось различить подключённые экраны.", "Couldn’t tell the connected displays apart.")
            return
        }
        let tasks: [WindowOwner] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, !app.isHidden,
                app.processIdentifier != getpid(), let bundle = app.bundleIdentifier,
                apps?.contains(bundle) ?? true
            else { return nil }
            return WindowOwner(id: app.processIdentifier, bundle: bundle)
        }
        let token = generation
        busy = true
        message = L10n.text("Проверяю доступные окна…", "Looking for available windows…")
        Task {
            defer { busy = false }
            let windows = await Task.detached(priority: .userInitiated) {
                WindowAccess.collect(tasks, salt: salt)
            }.value
            guard generation == token, Self.desktops() == desktops, mayRestore(), AXIsProcessTrusted() else {
                message = L10n.text(
                    "Экраны или права доступа изменились. Повторите операцию.",
                    "Displays or permissions changed. Try again.")
                return
            }
            await perform(windows, desktops)
        }
    }

    func save(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(name.count) else {
            message = L10n.text("Введите название до 64 символов.", "Enter a name of up to 64 characters."); return
        }
        guard !snapshots.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            message = L10n.text("Выберите другое название для снимка.", "Choose another name for this snapshot.")
            return
        }
        let salt = UUID()
        collect(salt: salt) { [weak self] live, desktops in
            guard let self else { return }
            guard let snapshot = WindowSnapshot(id: salt, name: name, desktops: desktops, windows: live.map(\.model))
            else {
                self.message = L10n.text(
                    "Не найдено доступных окон. Откройте обычное окно приложения.",
                    "No windows found. Open a standard app window and try again.")
                return
            }
            self.message = L10n.text(
                "Сохранено окон — \(snapshot.count).",
                "Saved \(snapshot.count) \(snapshot.count == 1 ? "window" : "windows").")
            self.persist(self.snapshots + [snapshot])
        }
    }

    func restore(_ item: WindowSnapshot) {
        guard WindowDesktop.signature(Self.desktops()) == item.signature else {
            message = L10n.text(
                "Подключите те же экраны, на которых сохранён снимок.",
                "Reconnect the displays you used when you saved this snapshot.")
            return
        }
        collect(salt: item.id, apps: item.applications) { [weak self] live, desktops in
            guard let self else { return }
            let moves = item.plan(desktops: desktops, windows: live.map(\.model))
            let requests = moves.map {
                MovedWindow(handle: live[$0.index].handle, before: live[$0.index].frame, after: $0.destination)
            }
            let result = await self.apply(requests, desktops: desktops)
            self.forgetUndo()
            if !result.reversedMoves.isEmpty, Self.desktops() == desktops {
                self.previous = result.reversedMoves
                self.undoDesktops = desktops
                self.canUndo = true
            }
            self.message =
                L10n.text(
                    "Восстановлено окон — \(result.matched) из \(item.count).",
                    "Restored \(result.matched) of \(item.count) \(item.count == 1 ? "window" : "windows").")
                + (result.matched == item.count
                    ? ""
                    : L10n.text(
                        " Другие окна недоступны, не распознаны или ограничили размер.",
                        " Some windows were unavailable, couldn’t be matched, or had size limits."))
        }
    }

    func undo() {
        guard permitted(), canUndo, Self.desktops() == undoDesktops else { forgetUndo(); return }
        let requests = previous, desktops = undoDesktops
        forgetUndo()
        busy = true
        Task {
            defer { busy = false }
            let result = await apply(requests, desktops: desktops)
            message = L10n.text(
                "Возвращено окон — \(result.matched) из \(requests.count). Окна, перемещённые вручную, пропущены.",
                "Moved \(result.matched) of \(requests.count) \(requests.count == 1 ? "window" : "windows") back. Windows you moved manually were skipped."
            )
        }
    }

    private func apply(_ moves: [MovedWindow], desktops: [WindowDesktop]) async -> WindowResult {
        let token = generation
        var result = WindowResult()
        for request in moves {
            guard generation == token, mayRestore(), AXIsProcessTrusted(), Self.desktops() == desktops else { break }
            let receipt = await Task.detached(priority: .userInitiated) {
                WindowAccess.apply(request)
            }.value
            if receipt.matched { result.matched += 1 }
            if let undo = receipt.undo { result.reversedMoves.append(undo) }
        }
        return result
    }
}

private struct WindowOwner: Sendable {
    let id: pid_t
    let bundle: String
}

private struct ActiveWindow: @unchecked Sendable {
    let handle: AXUIElement
    let frame: CGRect
    let model: ObservedWindow
}

private struct MovedWindow: @unchecked Sendable {
    let handle: AXUIElement
    let before: CGRect
    let after: CGRect
}

private struct WindowResult {
    var matched = 0
    var reversedMoves: [MovedWindow] = []
}

/// AX calls may block on a busy application. Consume handles sequentially on
/// worker tasks. The main actor checks the current desktop before each move.
private enum WindowAccess {
    private static func attribute(_ window: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func editable(_ window: AXUIElement) -> Bool {
        var writable = DarwinBoolean(false)
        return attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
            && attribute(window, kAXMinimizedAttribute) as? Bool == false
            && attribute(window, "AXFullScreen") as? Bool != true
            && AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success
            && writable.boolValue
    }

    private static func frame(_ window: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let p = attribute(window, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
            AXValueGetValue(p as! AXValue, .cgPoint, &point),
            let s = attribute(window, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
            AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func collect(_ apps: [WindowOwner], salt: UUID) -> [ActiveWindow] {
        var result: [ActiveWindow] = []
        // AppKit forbids crossing into our own accessibility tree from
        // this background worker, even when AX permission is granted.
        for app in apps where app.id > 0 && app.id != getpid() {
            guard AXIsProcessTrusted() else { return [] }
            let client = AXUIElementCreateApplication(app.id)
            AXUIElementSetMessagingTimeout(client, 0.18)
            guard let windows = attribute(client, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for window in windows {
                AXUIElementSetMessagingTimeout(window, 0.18)
                guard editable(window), let rect = frame(window) else { continue }
                let identity = ObservedWindow(
                    bundleID: app.bundle,
                    identifier: attribute(window, kAXIdentifierAttribute) as? String,
                    title: attribute(window, kAXTitleAttribute) as? String, salt: salt, frame: rect)
                result.append(ActiveWindow(handle: window, frame: rect, model: identity))
            }
        }
        return result
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1
            && abs(a.height - b.height) <= 1
    }

    private static func write(_ value: CGRect, to window: AXUIElement) {
        var point = value.origin, size = value.size
        guard let position = AXValueCreate(.cgPoint, &point), let dimension = AXValueCreate(.cgSize, &size) else {
            return
        }
        guard AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success else {
            return
        }
        var resize = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &resize) == .success, resize.boolValue {
            if AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimension) == .success {
                // AppKit sometimes corrects the position after changing size.
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
            }
        }
    }

    static func apply(_ move: MovedWindow) -> (matched: Bool, undo: MovedWindow?) {
        var owner: pid_t = 0
        guard AXUIElementGetPid(move.handle, &owner) == .success, owner > 0, owner != getpid(),
            editable(move.handle), let original = frame(move.handle), close(move.before, original)
        else {
            return (false, nil)
        }
        if close(original, move.after) { return (true, nil) }
        write(move.after, to: move.handle)
        guard let final = frame(move.handle) else { return (false, nil) }
        let reverse = close(original, final) ? nil : MovedWindow(handle: move.handle, before: final, after: original)
        return (close(final, move.after), reverse)
    }
}

struct WindowRecallView: View {
    @EnvironmentObject var deck: Deck
    var body: some View {
        WindowRecallPanel(recall: deck.windows, screens: deck.available.map(\.key).sorted()).disabled(deck.locked)
    }
}

private struct WindowRecallPanel: View {
    @ObservedObject var recall: WindowRecall
    let screens: [String]
    @State private var name = ""
    @State private var deleting: WindowSnapshot?
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label(L10n.text("Окна приложений", "App Windows"), systemImage: "macwindow.on.rectangle").font(
                    .headline)
                Text(
                    L10n.text(
                        "Снимок сохраняет размеры и положение открытых окон для текущего набора экранов. Для возврата по подключению включите «Авто» у одного снимка.",
                        "A snapshot saves window sizes and positions for the current displays. Turn on Auto for one snapshot to restore it when the displays reconnect."
                    )
                )
                .font(.caption).foregroundStyle(.secondary)
                if !trusted {
                    Text(
                        L10n.text(
                            "Для чтения и перемещения окон разрешите LumaDeck универсальный доступ. Заголовки окон сохраняются только в виде хешей.",
                            "Allow Accessibility access so LumaDeck can find and move windows. Only hashes of window titles are saved."
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Button(L10n.text("Открыть универсальный доступ…", "Open Accessibility Settings…")) {
                        if let url = URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                HStack {
                    TextField(L10n.text("Название снимка", "Snapshot Name"), text: $name).textFieldStyle(.roundedBorder)
                    Button(L10n.text("Сохранить окна", "Save Window Layout")) { recall.save(name) }
                        .disabled(!trusted || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ForEach(recall.snapshots) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).lineLimit(1).fontWeight(.medium)
                            Text(
                                L10n.text(
                                    "Окон — \(item.count) · Экранов — \(item.signature.count)",
                                    "\(item.count) \(item.count == 1 ? "window" : "windows") · \(item.signature.count) \(item.signature.count == 1 ? "display" : "displays")"
                                )
                                    + (screens == item.signature
                                        ? "" : L10n.text(" · Другой набор", " · Different Displays"))
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle(
                            L10n.text("Авто", "Auto"),
                            isOn: Binding(get: { item.automatic }, set: { recall.automatic(item, enabled: $0) })
                        )
                        .toggleStyle(.checkbox).disabled(!trusted && !item.automatic)
                        Button(L10n.text("Вернуть", "Restore")) { recall.restore(item) }.disabled(
                            !trusted || item.signature != screens)
                        Button {
                            deleting = item
                        } label: {
                            Image(systemName: "trash")
                        }.help(L10n.text("Удалить снимок", "Delete Snapshot"))
                    }
                }
                if let message = recall.message {
                    HStack {
                        if recall.busy { ProgressView().controlSize(.small) }
                        Text(message).font(.caption)
                        if recall.canUndo {
                            Button(L10n.text("Отменить перенос", "Undo Window Moves")) { recall.undo() }.disabled(
                                !trusted)
                        }
                    }
                }
            }.padding(9).frame(maxWidth: .infinity, alignment: .leading).disabled(recall.busy)
        }
        .onAppear { trusted = AXIsProcessTrusted() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AXIsProcessTrusted()
        }
        .alert(
            L10n.text("Удалить снимок окон?", "Delete this window snapshot?"),
            isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { item in
            Button(L10n.text("Удалить", "Delete"), role: .destructive) { recall.remove(item) }
            Button(L10n.text("Отмена", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(item.name)
        }
    }
}
