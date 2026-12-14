import LumaLanguage
import AudioToolbox
import CoreAudio
import SwiftUI

/// The properties used here carry one UInt32, Float32, CFString or a device ID list.
/// Device operations are scoped to output. No audio streams or taps are opened.
private struct AudioProperty {
    let object: AudioObjectID
    let address: AudioObjectPropertyAddress

    init(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput
    ) {
        self.object = object
        address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain
        )
    }

    static let route = AudioProperty(
        AudioObjectID(kAudioObjectSystemObject),
        kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
    static let devices = AudioProperty(
        AudioObjectID(kAudioObjectSystemObject),
        kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal)

    var writable: Bool {
        var address = self.address
        var result: DarwinBoolean = false
        return AudioObjectHasProperty(object, &address)
            && AudioObjectIsPropertySettable(object, &address, &result) == noErr && result.boolValue
    }

    func readWord() -> UInt32? {
        var address = self.address
        var word: UInt32 = 0
        var length = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(object, &address),
            AudioObjectGetPropertyData(object, &address, 0, nil, &length, &word) == noErr,
            length == MemoryLayout<UInt32>.size
        else { return nil }
        return word
    }

    func write(_ value: UInt32) -> Bool {
        guard writable else { return false }
        var address = self.address
        var word = value
        let length = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(object, &address, 0, nil, length, &word) == noErr
    }

    func name() -> String? {
        var address = self.address
        var value: Unmanaged<CFString>?
        var length = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &length, &value) == noErr,
            let value
        else { return nil }
        return value.takeRetainedValue() as String
    }

    func deviceIDs() -> [AudioObjectID] {
        var address = self.address
        var length: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &length) == noErr,
            length >= stride, length % stride == 0, length <= 1_048_576
        else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(length / stride))
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(object, &address, 0, nil, &length, bytes.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(ids.prefix(Int(length / stride)))
    }
}

/// Receive changes only while the view is present. Pair listener registration with
/// removal using the exact same block, address and queue.
private final class AudioObservation {
    private let property: AudioProperty
    private let block: AudioObjectPropertyListenerBlock

    init?(_ field: AudioProperty, onChange: @escaping @MainActor () -> Void) {
        property = field
        block = { _, _ in
            Task { @MainActor in onChange() }
        }
        var address = field.address
        guard AudioObjectHasProperty(field.object, &address),
            AudioObjectAddPropertyListenerBlock(field.object, &address, .main, block) == noErr
        else { return nil }
    }

    deinit {
        var address = property.address
        AudioObjectRemovePropertyListenerBlock(property.object, &address, .main, block)
    }
}

struct SoundOutput: Identifiable, Equatable {
    let id: AudioObjectID
    let name: String

    static func selectable() -> [Self] {
        AudioProperty.devices.deviceIDs().compactMap { id -> Self? in
            guard id != kAudioObjectUnknown,
                AudioProperty(id, kAudioDevicePropertyDeviceCanBeDefaultDevice).readWord() == 1,
                AudioProperty(id, kAudioDevicePropertyDeviceIsAlive, scope: kAudioObjectPropertyScopeGlobal)
                    .readWord() != 0,
                AudioProperty(id, kAudioDevicePropertyIsHidden, scope: kAudioObjectPropertyScopeGlobal)
                    .readWord() != 1
            else { return nil }
            let name = AudioProperty(id, kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal).name()
            return Self(id: id, name: name ?? L10n.text("Аудиовыход \(id)", "Audio Output \(id)"))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@MainActor
final class SystemAudio: ObservableObject {
    @Published private(set) var devices: [SoundOutput] = []
    @Published private(set) var current: AudioObjectID = 0
    @Published private(set) var volume: Double?
    @Published private(set) var muted: Bool?
    @Published private(set) var canSelect = false
    @Published private(set) var error: String?
    private var routing: [AudioObservation] = []
    private var levels: [AudioObservation] = []
    private var volumeProperty: AudioProperty?
    private var muteProperty: AudioProperty?
    private var pendingRead: Task<Void, Never>?
    private var visible = false

    func start() {
        guard !visible else { return }
        visible = true
        routing = [AudioProperty.route, .devices].compactMap { property in
            AudioObservation(property) { [weak self] in self?.refresh() }
        }
        refresh()
    }

    func stop() {
        visible = false
        pendingRead?.cancel()
        routing = []
        levels = []
    }

    func refresh() {
        guard visible else { return }
        devices = SoundOutput.selectable()
        canSelect = AudioProperty.route.writable
        current = AudioProperty.route.readWord() ?? 0
        levels = []
        volumeProperty = nil
        muteProperty = nil
        volume = nil
        muted = nil
        guard current != 0, devices.contains(where: { $0.id == current }) else {
            current = 0
            return
        }
        let candidates = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar]
        volumeProperty = candidates.map { AudioProperty(current, $0) }.first {
            $0.writable && $0.readWord() != nil
        }
        let mute = AudioProperty(current, kAudioDevicePropertyMute)
        if mute.writable { muteProperty = mute }
        levels = [volumeProperty, muteProperty].compactMap { $0 }.compactMap { property in
            AudioObservation(property) { [weak self] in self?.refreshLevels() }
        }
        refreshLevels()
    }

    private func refreshLevels() {
        guard visible else { return }
        volume = volumeProperty?.readWord().flatMap {
            let scalar = Double(Float(bitPattern: $0))
            return (0...1).contains(scalar) ? scalar : nil
        }
        muted = muteProperty?.readWord().map { $0 != 0 }
    }

    /// The HAL can apply route changes asynchronously, including on devices that
    /// don't send level notifications. Read back once after the operation settles.
    private func verify(_ requested: AudioObjectID? = nil) {
        pendingRead?.cancel()
        pendingRead = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard let self, self.visible else { return }
            if let requested {
                self.refresh()
                if self.current != requested {
                    self.error = L10n.text("macOS не переключила аудиовыход.", "macOS couldn’t switch audio outputs.")
                }
            } else {
                self.refreshLevels()
            }
        }
    }

    func choose(_ id: AudioObjectID) {
        guard id != current, devices.contains(where: { $0.id == id }) else { return }
        guard AudioProperty.route.write(id) else { fail(); return }
        error = nil
        verify(id)
    }

    func setVolume(_ value: Double) {
        guard (0...1).contains(value), let field = volumeProperty,
            AudioProperty.route.readWord() == field.object,
            field.write(Float(value).bitPattern)
        else { fail(); return }
        error = nil
        volume = value
        verify()
    }

    func setMute(_ value: Bool) {
        guard let field = muteProperty, AudioProperty.route.readWord() == field.object,
            field.write(value ? 1 : 0)
        else { fail(); return }
        error = nil
        muted = value
        verify()
    }

    private func fail() {
        error = L10n.text(
            "Не удалось изменить настройку. Проверьте подключение аудиоустройства.",
            "Couldn’t change the setting. Check the audio device’s connection.")
        refresh()
    }
}

@MainActor
public struct SystemAudioView: View {
    @StateObject private var audio = SystemAudio()

    public init() {}

    public var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Picker(
                        L10n.text("Выход звука", "Audio output"),
                        selection: Binding(get: { audio.current }, set: { audio.choose($0) })
                    ) {
                        if audio.current == 0 {
                            Text(L10n.text("Нет доступного выхода", "No output available")).tag(AudioObjectID(0))
                        }
                        ForEach(audio.devices) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                    .disabled(!audio.canSelect || audio.devices.isEmpty)
                    Button {
                        audio.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help(L10n.text("Обновить список аудиоустройств", "Refresh the list of audio devices"))
                    .buttonStyle(.borderless)
                }
                if let level = audio.volume {
                    HStack(spacing: 10) {
                        Text(L10n.text("Громкость", "Volume"))
                        Slider(value: Binding(get: { audio.volume ?? level }, set: { audio.setVolume($0) }), in: 0...1)
                            .accessibilityLabel(L10n.text("Громкость macOS", "macOS volume"))
                        Text(L10n.text("\(Int((level * 100).rounded())) %", "\(Int((level * 100).rounded()))%"))
                            .monospacedDigit()
                            .foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
                    }
                } else if audio.current != 0 {
                    Text(
                        L10n.text(
                            "Этот выход не поддерживает регулировку громкости в macOS. Попробуйте программную громкость ниже или пульт телевизора.",
                            "macOS can’t adjust the volume of this output. Try Software Volume below or use your TV remote."
                        )
                    )
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let muted = audio.muted {
                    Toggle(
                        L10n.text("Выключить звук", "Mute"),
                        isOn: Binding(get: { audio.muted ?? muted }, set: { audio.setMute($0) }))
                }
                if let error = audio.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout)
                }
                Text(
                    L10n.text(
                        "Выход по умолчанию для приложений на Mac. Выбор действует независимо от выбранного дисплея.",
                        "This is the default output for apps on your Mac. It doesn’t depend on which display you select."
                    )
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(9)
        } label: {
            Label(L10n.text("Звук macOS", "macOS Audio"), systemImage: "speaker.wave.2").font(.headline)
        }
        .onAppear { audio.start() }
        .onDisappear { audio.stop() }
    }
}
