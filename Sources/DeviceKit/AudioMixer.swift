import LumaLanguage
import AppKit
import Combine
import CoreAudio
import SignalBridge

struct MixerSettings: Equatable {
    var volume = 0.6
    var muted = false
    var balance = 0.0
    var bass = 0.0
    var mid = 0.0
    var treble = 0.0
    var processing = StudioSound()

    var controls: LDAudioControls {
        LDAudioControls(
            volume: muted ? 0 : Float(volume), balance: Float(balance), bass: Float(bass),
            mid: Float(mid), treble: Float(treble))
    }

    mutating func step(_ delta: Double) {
        let next = (volume * 100).rounded() + delta
        volume = min(100, max(0, next)) / 100
    }

    mutating func tone(bass: Double = 0, mid: Double = 0, treble: Double = 0) {
        self.bass = bass
        self.mid = mid
        self.treble = treble
    }
}

// One owner transfers the engine to HAL during start, then back to the main
// actor. Only the atomic cancellation flag can be sent while start is pending.
private final class MixerEngine: @unchecked Sendable {
    private var storage: OpaquePointer?

    init?(rate: Double, controls: LDAudioControls) {
        guard let handle = LDAudioCreate(rate, controls) else { return nil }
        storage = handle
    }

    func start(on device: AudioDeviceID) -> OSStatus {
        guard let storage else { return OSStatus(LDMixUnavailable) }
        return LDAudioStart(storage, device, L10n.isEnglish)
    }

    func cancel() {
        if let storage { LDAudioCancelStart(storage) }
    }

    func apply(_ value: MixerSettings) {
        if let storage { LDAudioAdjust(storage, value.controls); value.processing.apply(storage, volume: value.volume) }
    }

    func health() -> OSStatus {
        guard let storage else { return OSStatus(LDMixUnavailable) }
        return LDAudioCheck(storage)
    }

    func peak() -> Double {
        guard let storage else { return 0 }
        return Double(LDAudioPeak(storage))
    }

    @discardableResult
    func close() -> OSStatus {
        guard let handle = storage else { return noErr }
        storage = nil
        return LDAudioDestroy(handle)
    }

    deinit { close() }
}

@MainActor
public final class AudioMixer: ObservableObject {
    @Published public private(set) var isActive = false
    @Published public private(set) var starting = false
    @Published private(set) var available = false
    @Published private(set) var outputName = L10n.text("Системный выход", "System Output")
    @Published private(set) var rate = 0.0
    @Published private(set) var notice: String?
    @Published private(set) var peak = 0.0
    @Published var settings = MixerSettings() {
        didSet { if isActive { engine?.apply(settings) } }
    }

    private var engine: MixerEngine?
    private var output: AudioDeviceID = kAudioObjectUnknown
    private var generation = UUID()
    private var timer: AnyCancellable?
    private var stopOnSleep: AnyCancellable?
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var outputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    public init() {}

    /// For quick-menu bindings. The mixer is never started implicitly.
    public var volume: Double {
        get { settings.volume }
        set {
            guard isActive, newValue.isFinite else { return }
            settings.volume = min(1, max(0, newValue))
        }
    }

    public var isMuted: Bool {
        get { settings.muted }
        set {
            guard isActive else { return }
            settings.muted = newValue
        }
    }

    @discardableResult
    public func volumeUp() -> Bool {
        guard isActive else { return false }
        settings.step(5)
        return true
    }

    @discardableResult
    public func volumeDown() -> Bool {
        guard isActive else { return false }
        settings.step(-5)
        return true
    }

    @discardableResult
    public func toggleMute() -> Bool {
        guard isActive else { return false }
        settings.muted.toggle()
        return true
    }

    func refresh() {
        guard !isActive, !starting else { return }
        var device: AudioDeviceID = 0
        var sampleRate: Double = 0
        let status = LDAudioInspect(&device, &sampleRate)
        output = device
        outputName = Self.name(device) ?? L10n.text("Системный выход", "System Output")
        rate = sampleRate
        available = status == noErr
        notice = available ? nil : Self.describe(status)
    }

    func start() {
        guard !isActive, !starting else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil else {
            notice = L10n.text(
                "Для обработки звука запустите собранное приложение LumaDeck.app.",
                "Open LumaDeck.app to process audio.")
            return
        }
        let expected = output
        refresh()
        guard available else { return }
        guard output == expected else {
            notice = L10n.text(
                "Выход изменился. Проверьте устройство перед включением.",
                "The audio output changed. Check the selected device before turning on audio processing.")
            return
        }
        guard let candidate = MixerEngine(rate: rate, controls: settings.controls) else {
            notice = L10n.text("Не удалось подготовить обработку звука.", "Couldn’t prepare audio processing.")
            return
        }
        candidate.apply(settings)
        engine = candidate
        starting = true
        let token = UUID()
        generation = token
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.stop(
                    message: L10n.text(
                        "Системный выход изменился. Обработка остановлена.",
                        "Audio processing stopped because the system output changed."))
            }
        }
        let result = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &outputAddress, .main, listener)
        guard result == noErr else {
            starting = false
            engine = nil
            notice = L10n.text(
                "Не удалось отслеживать смену аудиовыхода. Обработка выключена.",
                "Audio processing is off because LumaDeck couldn’t monitor changes to the audio output.")
            return
        }
        outputListener = listener
        let workspace = NSWorkspace.shared.notificationCenter
        stopOnSleep = workspace.publisher(for: NSWorkspace.willSleepNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.stop(
                    message: L10n.text(
                        "Обработка остановлена при приостановке сеанса.",
                        "Audio processing stopped when your session became inactive."))
            }
        Task { [weak self] in
            let status = await Task.detached(priority: .userInitiated) { candidate.start(on: expected) }.value
            guard let self else { candidate.close(); return }
            self.starting = false
            guard token == self.generation else {
                let cleanup = candidate.close()
                self.engine = nil
                let reason = self.notice
                self.refresh()
                self.notice = reason
                self.reportCleanup(cleanup)
                return
            }
            guard status == noErr else {
                self.stop(message: Self.describe(status))
                return
            }
            self.isActive = true
            candidate.apply(self.settings)
            self.timer = Timer.publish(every: 0.2, on: .main, in: .common)
                .autoconnect().sink { [weak self] _ in self?.tick() }
        }
    }

    private func tick() {
        guard isActive, let engine else { return }
        let status = engine.health()
        guard status == noErr else {
            stop(message: Self.describe(status))
            return
        }
        peak = engine.peak()
    }

    public func stop() { stop(message: nil) }

    private func stop(message: String?) {
        guard engine != nil || starting || isActive else { return }
        generation = UUID()
        timer = nil
        stopOnSleep = nil
        if let outputListener {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &outputAddress, .main, outputListener)
            self.outputListener = nil
        }
        isActive = false
        peak = 0
        if starting {
            engine?.cancel()
            notice = message ?? L10n.text("Запуск отменён.", "Startup canceled.")
            return
        }
        let status = engine?.close() ?? noErr
        engine = nil
        refresh()
        if let message { notice = message }
        reportCleanup(status)
    }

    private func reportCleanup(_ status: OSStatus) {
        if status != noErr {
            notice =
                L10n.text(
                    "Core Audio не подтвердил отключение (код \(status)). Завершите LumaDeck, чтобы освободить аудиоустройства.",
                    "Core Audio couldn’t confirm that the mixer disconnected (code \(status)). Quit LumaDeck to release the audio devices."
                )
        }
    }

    private static func name(_ device: AudioDeviceID) -> String? {
        guard device != kAudioObjectUnknown else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func describe(_ status: OSStatus) -> String {
        switch Int(status) {
        case LDMixUnsupported:
            return L10n.text(
                "Система не предоставила идентификатор аудиопотока.", "macOS didn’t provide an audio stream ID.")
        case LDMixNoOutput:
            return L10n.text("Системный аудиовыход недоступен.", "The system audio output is unavailable.")
        case LDMixHasInput:
            return L10n.text(
                "Для исключения микрофона выберите устройство только с выходом, например HDMI или DisplayPort.",
                "To keep the microphone out of the mix, select an output-only device such as HDMI or DisplayPort.")
        case LDMixOutputChanged:
            return L10n.text(
                "Системный выход изменился. Обработка остановлена.",
                "Audio processing stopped because the system output changed.")
        case LDMixFormat, LDMixBadBuffer:
            return
                L10n.text(
                    "Требуется совместимый выход с двумя или более каналами PCM Float32 и стабильной частотой дискретизации.",
                    "Select a compatible output with at least two channels of 32-bit floating-point PCM audio and a stable sample rate."
                )
        case LDMixProcessUnavailable:
            return L10n.text(
                "Не удалось исключить LumaDeck из обработки. Для предотвращения обратной связи звук не перехвачен.",
                "LumaDeck couldn’t exclude its own audio from the mix. Audio capture stayed off to prevent feedback.")
        case LDMixUnavailable:
            return L10n.text(
                "Для обработки системного звука требуется macOS 14.2 или новее.",
                "System audio processing requires macOS 14.2 or later.")
        case LDMixCancelled: return L10n.text("Запуск отменён.", "Startup canceled.")
        default:
            return L10n.text(
                "Core Audio вернул ошибку \(status). Проверьте устройство и разрешение на запись системного звука.",
                "Core Audio returned error \(status). Check the audio device and allow LumaDeck to record system audio."
            )
        }
    }
}
