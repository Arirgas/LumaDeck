import LumaLanguage
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Carbon shortcuts use physical key codes. Read only codes and modifier
/// flags, so a shortcut remains stable when switching input languages.
enum ShortcutInput: Equatable {
    case cancel, clear, invalid, assign(KeyBinding)

    static let functions = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]
    static let additional: [(String, Int)] = [
        (L10n.text("Пробел", "Space"), kVK_Space), ("↩", kVK_Return), ("⇥", kVK_Tab), ("Home", kVK_Home),
        ("End", kVK_End),
        ("Page ↑", kVK_PageUp), ("Page ↓", kVK_PageDown), ("−", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal),
        ("[", kVK_ANSI_LeftBracket), ("]", kVK_ANSI_RightBracket), (";", kVK_ANSI_Semicolon),
        (",", kVK_ANSI_Comma), (".", kVK_ANSI_Period), ("/", kVK_ANSI_Slash),
        ("'", kVK_ANSI_Quote), ("`", kVK_ANSI_Grave), ("\\", kVK_ANSI_Backslash),
    ]
    static let keys = KeyBinding.keys + additional + functions.enumerated().map { ("F\($0.offset+1)", $0.element) }
    static let modifiers =
        KeyBinding.modifiers + [
            ("⌘", cmdKey), ("⌃", controlKey), ("⌥", optionKey),
            ("⌃ ⇧ ⌘", controlKey | shiftKey | cmdKey), ("⌥ ⇧ ⌘", optionKey | shiftKey | cmdKey),
            ("⌃ ⌥ ⇧", controlKey | optionKey | shiftKey), ("⌃ ⌥ ⇧ ⌘", controlKey | optionKey | shiftKey | cmdKey),
        ]

    static func modifier(_ flags: NSEvent.ModifierFlags) -> Int {
        var result = 0
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.shift) { result |= shiftKey }
        if flags.contains(.command) { result |= cmdKey }
        return result
    }

    static func symbols(_ mask: Int) -> String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .compactMap { mask & $0.0 != 0 ? $0.1 : nil }.joined()
    }

    static func label(_ binding: KeyBinding) -> String {
        let key = keys.first { $0.1 == binding.code }?.0 ?? L10n.text("Код \(binding.code)", "Key \(binding.code)")
        return symbols(binding.modifier) + key
    }

    static func decode(code: Int, flags: NSEvent.ModifierFlags) -> Self {
        if code == kVK_Escape { return .cancel }
        let mask = modifier(flags)
        if mask == 0 && (code == kVK_Delete || code == kVK_ForwardDelete) { return .clear }
        let binding = KeyBinding(code: code, modifier: mask)
        return supported(binding) ? .assign(binding) : .invalid
    }

    static func supported(_ binding: KeyBinding) -> Bool {
        guard keys.contains(where: { $0.1 == binding.code }) else { return false }
        if binding.modifier == 0 { return functions.contains(binding.code) }
        return modifiers.contains { $0.1 == binding.modifier }
    }

    static func conflict(_ candidate: KeyBinding, id: String, among actions: [KeyAction]) -> String? {
        guard candidate.enabled else { return nil }
        return actions.first {
            $0.id != id && $0.binding.enabled && $0.binding.code == candidate.code
                && $0.binding.modifier == candidate.modifier
        }?.label
    }
}

/// Carbon can deliver a queued press after unregistering a key. Never reuse
/// list offsets as identifiers when profiles or integrations can move.
struct ShortcutRoutes {
    private var next: UInt32 = 0
    private var entries: [UInt32: KeyAction] = [:]

    mutating func reset() { entries.removeAll() }

    mutating func reserve(_ action: KeyAction) -> UInt32 {
        next &+= 1
        entries[next] = action
        return next
    }

    mutating func discard(_ token: UInt32) { entries[token] = nil }

    func resolve(_ token: UInt32, among actions: [KeyAction]) -> KeyAction? {
        guard let entry = entries[token], entry.binding.enabled,
            let match = actions.first(where: { $0.id == entry.id }),
            match.binding == entry.binding, match.profile == entry.profile, match.control == entry.control,
            ShortcutInput.conflict(match.binding, id: match.id, among: actions) == nil
        else { return nil }
        return match
    }
}

@MainActor
private final class RecordingSlot: ObservableObject {
    static let shared = RecordingSlot()
    @Published var owner: UUID?
}

/// An ordinary first responder inside this window. It never installs a
/// global hook, observes events from other apps, or reads typed strings.
private struct ShortcutField: NSViewRepresentable {
    let armed: Bool
    let changed: (String) -> Void
    let complete: (ShortcutInput) -> Void

    final class Responder: NSView {
        var armed = false
        var changed: ((String) -> Void)?
        var complete: ((ShortcutInput) -> Void)?
        override var acceptsFirstResponder: Bool { armed }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard armed, window?.firstResponder === self, event.type == .keyDown else { return false }
            keyDown(with: event)
            return true
        }
        override func keyDown(with event: NSEvent) {
            guard armed, !event.isARepeat else { return }
            complete?(ShortcutInput.decode(code: Int(event.keyCode), flags: event.modifierFlags))
        }
        override func flagsChanged(with event: NSEvent) {
            guard armed else { return }
            changed?(ShortcutInput.symbols(ShortcutInput.modifier(event.modifierFlags)))
        }
        override func cancelOperation(_ sender: Any?) { if armed { complete?(.cancel) } }
        override func resignFirstResponder() -> Bool {
            if armed {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.armed, self.window?.firstResponder !== self else { return }
                    self.complete?(.cancel)
                }
            }
            return true
        }
    }

    func makeNSView(context: Context) -> Responder { Responder(frame: .zero) }
    func updateNSView(_ view: Responder, context: Context) {
        view.changed = changed
        view.complete = complete
        guard view.armed != armed else { return }
        view.armed = armed
        DispatchQueue.main.async { [weak view] in
            guard let view, let window = view.window else { return }
            if view.armed {
                if !window.makeFirstResponder(view) { view.complete?(.cancel) }
            } else if window.firstResponder === view {
                window.makeFirstResponder(nil)
            }
        }
    }
}

@MainActor
struct ShortcutRecorder: View {
    @Binding var binding: KeyBinding
    @EnvironmentObject private var deck: Deck
    @ObservedObject private var slot = RecordingSlot.shared
    @State private var token = UUID()
    @State private var hovered = false
    @State private var prefix = ""
    @State private var invalid = false

    static var isRecording: Bool { RecordingSlot.shared.owner != nil }
    private var recording: Bool { slot.owner == token }

    init(binding: Binding<KeyBinding>) { _binding = binding }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if recording {
                    finish(.cancel)
                } else {
                    prefix = ""
                    invalid = false
                    slot.owner = token
                    deck.registerKeys()
                }
            } label: {
                HStack(spacing: 4) {
                    if recording {
                        Image(systemName: invalid ? "exclamationmark.triangle" : "keyboard")
                        Text(
                            invalid
                                ? L10n.text("Нужен ⌃, ⌥ или ⌘", "Include ⌃, ⌥, or ⌘")
                                : prefix.isEmpty ? L10n.text("Нажмите…", "Press keys…") : prefix + "…")
                    } else {
                        if hovered { Image(systemName: "pencil") }
                        Text(binding.enabled ? ShortcutInput.label(binding) : L10n.text("Назначить", "Assign"))
                    }
                }
                .font(.system(.callout, design: .rounded).weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.78)
                .frame(width: 126, height: 25)
                .foregroundStyle(recording ? Color.white : Color.primary)
                .background(
                    recording ? Color.accentColor : Color.primary.opacity(hovered ? 0.13 : 0.06),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(
                recording
                    ? L10n.text("Esc — отмена. Delete — снять назначение.", "Esc cancels. Delete clears the shortcut.")
                    : L10n.text("Нажмите, чтобы записать сочетание", "Click to record a shortcut")
            )
            .accessibilityLabel(
                recording
                    ? L10n.text("Ожидание сочетания", "Waiting for a shortcut")
                    : L10n.text("Записать сочетание", "Record Shortcut")
            )
            .accessibilityValue(
                binding.enabled ? ShortcutInput.label(binding) : L10n.text("Не назначено", "Not Assigned")
            )
            .background(
                ShortcutField(
                    armed: recording,
                    changed: {
                        prefix = $0; invalid = false
                    }, complete: finish))
            Button {
                if recording { finish(.cancel) } else { clear() }
            } label: {
                Image(systemName: recording ? "xmark.circle.fill" : "xmark.circle").frame(width: 18, height: 20)
            }
            .buttonStyle(.plain)
            .opacity(hovered || recording ? 1 : 0.45)
            .disabled(!recording && !binding.enabled)
            .help(
                recording
                    ? L10n.text("Отменить запись", "Cancel Recording") : L10n.text("Снять назначение", "Clear Shortcut")
            )
        }
        .onHover { hovered = $0 }
        .onDisappear { if recording { finish(.cancel) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { finish(.cancel) }
        }
        .task(id: recording) {
            guard recording else { return }
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            finish(.cancel)
        }
    }

    private func clear() {
        var next = binding
        next.enabled = false
        binding = next
    }

    private func finish(_ result: ShortcutInput) {
        guard recording else { return }
        if result == .invalid { invalid = true; return }
        // Keep Carbon registration paused while validating and writing the
        // binding. Restore all active shortcuts on every exit, including Esc.
        switch result {
        case .assign(let next): binding = next
        case .clear: clear()
        case .cancel, .invalid: break
        }
        slot.owner = nil
        deck.registerKeys()
    }
}
