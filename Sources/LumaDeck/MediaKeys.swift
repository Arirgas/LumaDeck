import LumaLanguage
import AppKit
import ApplicationServices
import Combine
import IOKit
import SwiftUI

/// The only events requested are NX_SYSDEFINED. No regular keyboard or
/// modifier events enter the tap. Use IOKit's auxiliary-control key identifiers.
struct MediaKeyRouting {
    enum Decision: Equatable { case system, consume, perform(UInt32) }
    private var held = Set<Int32>()

    mutating func receive(
        type: UInt, subtype: Int, data1: Int, modifiers: NSEvent.ModifierFlags,
        brightness: Bool, mixer: Bool
    ) -> Decision {
        guard type == NSEvent.EventType.systemDefined.rawValue, subtype == Int(NX_SUBTYPE_AUX_CONTROL_BUTTONS) else {
            return .system
        }
        let key = Int32((data1 >> 16) & 0xffff)
        let state = Int32((data1 >> 8) & 0xff)
        let repeated = data1 & 1 != 0
        if state == NX_KEYUP { return held.remove(key) == nil ? .system : .consume }
        guard state == NX_KEYDOWN else { return .system }
        if !repeated { held.remove(key) }
        guard modifiers.intersection([.command, .shift, .control, .option]).isEmpty else { return .system }
        let action: UInt32
        switch key {
        case NX_KEYTYPE_BRIGHTNESS_UP where brightness: action = 1
        case NX_KEYTYPE_BRIGHTNESS_DOWN where brightness: action = 2
        case NX_KEYTYPE_SOUND_UP where mixer: action = 12
        case NX_KEYTYPE_SOUND_DOWN where mixer: action = 13
        case NX_KEYTYPE_MUTE where mixer: action = 14
        default: return .system
        }
        // Never take over a key that was already held before opt-in. A held
        // Mute key toggles once, while volume and brightness may repeat.
        if repeated {
            guard held.contains(key) else { return .system }
            if key == NX_KEYTYPE_MUTE { return .consume }
        }
        held.insert(key)
        return .perform(action)
    }
}

@MainActor
private final class MediaPreferences: ObservableObject {
    static let shared = MediaPreferences()
    private static let brightnessKey = "LumaDeck.MediaKeys.Brightness"
    private static let volumeKey = "LumaDeck.MediaKeys.Mixer"
    @Published var brightness = UserDefaults.standard.bool(forKey: brightnessKey) {
        didSet { UserDefaults.standard.set(brightness, forKey: Self.brightnessKey); owner?.reconcile() }
    }
    @Published var volume = UserDefaults.standard.bool(forKey: volumeKey) {
        didSet { UserDefaults.standard.set(volume, forKey: Self.volumeKey); owner?.reconcile() }
    }
    @Published var note: String?
    @Published var missingAccess = false
    weak var owner: MediaKeys?
}

@MainActor
final class MediaKeys {
    private let preferences = MediaPreferences.shared
    private weak var deck: Deck?
    private var action: ((UInt32) -> Void)?
    private var subscriptions = Set<AnyCancellable>()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var routing = MediaKeyRouting()
    private var generation: UInt64 = 0

    func start(deck: Deck, action: @escaping (UInt32) -> Void) {
        stop()
        self.deck = deck
        self.action = action
        preferences.owner = self
        deck.mixer.$isActive.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcile() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcile() }.store(in: &subscriptions)
        reconcile()
    }

    func stop() {
        subscriptions.removeAll()
        detach()
        if preferences.owner === self { preferences.owner = nil }
        deck = nil
        action = nil
    }

    private func detach() {
        generation &+= 1
        routing = MediaKeyRouting()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
    }

    fileprivate func reconcile() {
        preferences.missingAccess = false
        guard let deck, preferences.brightness || preferences.volume else {
            detach()
            preferences.note = nil
            return
        }
        guard AXIsProcessTrusted() else {
            detach()
            preferences.missingAccess = true
            preferences.note =
                L10n.text(
                    "Разрешите управление в «Конфиденциальность и безопасность» → «Универсальный доступ», затем вернитесь в LumaDeck.",
                    "Allow LumaDeck in System Settings → Privacy & Security → Accessibility, then return to the app.")
            return
        }
        guard preferences.brightness || (preferences.volume && deck.mixer.isActive) else {
            detach()
            preferences.note = L10n.text(
                "После запуска микшера клавиши звука будут управлять им.",
                "Start the mixer to control its volume with the media keys.")
            return
        }
        if let port, CGEvent.tapIsEnabled(tap: port) {
            preferences.note = L10n.text("Управление включено.", "Media key control is on.")
            return
        }
        detach()
        let mask: CGEventMask = 1 << NSEvent.EventType.systemDefined.rawValue
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    // Installed on the main run loop only. Action execution is deferred
                    // until after macOS receives the return value from this callback.
                    let consumed = MainActor.assumeIsolated {
                        Unmanaged<MediaKeys>.fromOpaque(context).takeUnretainedValue().handle(type, event)
                    }
                    return consumed ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            preferences.note = L10n.text(
                "macOS не разрешила управление клавишами. Проверьте доступ и перезапустите приложение.",
                "macOS blocked media key control. Check Accessibility access, then reopen LumaDeck.")
            return
        }
        guard let runLoop = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            preferences.note = L10n.text(
                "Не удалось подключить обработчик клавиш.", "Couldn’t start media key control.")
            return
        }
        port = tap
        source = runLoop
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoop, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        preferences.note = L10n.text("Управление включено.", "Media key control is on.")
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let timedOut = type == .tapDisabledByTimeout
            DispatchQueue.main.async { [weak self] in
                guard let self, self.port != nil else { return }
                self.detach()
                if timedOut {
                    self.reconcile()
                } else {
                    self.preferences.note = L10n.text(
                        "macOS остановила управление клавишами.", "macOS stopped media key control.")
                }
            }
            return false
        }
        guard type.rawValue == NSEvent.EventType.systemDefined.rawValue, let deck, !deck.locked,
            let aux = NSEvent(cgEvent: event), aux.type == .systemDefined,
            aux.subtype.rawValue == NX_SUBTYPE_AUX_CONTROL_BUTTONS
        else { return false }
        let light = deck.preferences.followPointer == true ? !deck.available.isEmpty : deck.current?.active == true
        let result = routing.receive(
            type: aux.type.rawValue, subtype: Int(aux.subtype.rawValue), data1: aux.data1,
            modifiers: aux.modifierFlags, brightness: preferences.brightness && light,
            mixer: preferences.volume && deck.mixer.isActive)
        switch result {
        case .system: return false
        case .consume: return true
        case .perform(let id):
            let token = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, let deck = self.deck, self.generation == token, !deck.locked,
                    id < 12 ? self.preferences.brightness : (self.preferences.volume && deck.mixer.isActive)
                else { return }
                self.action?(id)
            }
            return true
        }
    }
}

@MainActor
struct MediaKeySettings: View {
    @ObservedObject private var controls = MediaPreferences.shared
    var body: some View {
        Surface {
            Label(L10n.text("Аппаратные клавиши", "Media Keys"), systemImage: "keyboard").font(.headline)
            Toggle(
                L10n.text("Яркость выбранного дисплея", "Use brightness keys for the selected display"),
                isOn: $controls.brightness
            ).toggleStyle(.switch)
            Toggle(
                L10n.text("Громкость и выключение звука в микшере", "Use volume and mute keys for the mixer"),
                isOn: $controls.volume
            ).toggleStyle(.switch)
            Text(
                L10n.text(
                    "При выключенном микшере клавиши звука остаются у macOS. Сочетания с ⌘, ⇧, ⌥ и ⌃ сохраняют системное действие. Обычные клавиши и текст не считываются.",
                    "When the mixer is off, macOS handles volume keys. Shortcuts with ⌘, ⇧, ⌥, or ⌃ keep their usual behavior. LumaDeck doesn’t read ordinary keystrokes or text."
                )
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let note = controls.note {
                Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if controls.missingAccess {
                        Button(L10n.text("Открыть универсальный доступ", "Open Accessibility Settings")) {
                            if let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                            {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    Button(L10n.text("Проверить доступ", "Check Access")) { controls.owner?.reconcile() }
                }
            }
        }
    }
}
