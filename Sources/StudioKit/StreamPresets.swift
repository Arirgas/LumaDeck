import AppKit
import LumaLanguage

enum PiPLevel: String, CaseIterable, Codable {
    case standard = "Обычное", floating = "Поверх окон", foreground = "Поверх меню"
    var level: NSWindow.Level {
        switch self {
        case .standard: return .normal
        case .floating: return .floating
        case .foreground: return .statusBar
        }
    }
}

struct PanelStyle: Codable {
    var level = PiPLevel.floating
    var shadow = true
    var lock = false
    var fixedSize = false
    var hideTitle = false
    var allSpaces = true
    var snap = false

    @MainActor func apply(to window: PreviewPanel) {
        guard window.styleMask.contains(.titled), !window.styleMask.contains(.fullScreen), !window.changingFullScreen
        else { return }
        window.level = level.level
        window.hasShadow = shadow
        window.isMovable = !lock
        window.isMovableByWindowBackground = !lock && window.canvas.pointer?.mode == .disabled
        if fixedSize { window.styleMask.remove(.resizable) } else { window.styleMask.insert(.resizable) }
        let hideTitle = self.hideTitle && (window.tabbedWindows?.count ?? 0) <= 1
        if hideTitle {
            window.styleMask.insert(.fullSizeContentView)
        } else {
            window.styleMask.remove(.fullSizeContentView)
        }
        window.titleVisibility = hideTitle ? .hidden : .visible
        window.titlebarAppearsTransparent = hideTitle
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = hideTitle
        }
        if allSpaces {
            window.collectionBehavior.insert(.canJoinAllSpaces)
        } else {
            window.collectionBehavior.remove(.canJoinAllSpaces)
        }
        window.snapSize = snap
    }
}

struct RelativeWindowFrame: Codable {
    let identity: String
    let normalized: CGRect

    init(identity: String, window: CGRect, visible: CGRect) {
        self.identity = identity
        normalized = CGRect(
            x: (window.minX - visible.minX) / max(1, visible.width),
            y: (window.minY - visible.minY) / max(1, visible.height),
            width: window.width / max(1, visible.width), height: window.height / max(1, visible.height))
    }

    func resolved(on rect: CGRect) -> CGRect {
        let w = min(rect.width, max(96, normalized.width * rect.width))
        let h = min(rect.height, max(72, normalized.height * rect.height))
        let x = min(rect.maxX - w, max(rect.minX, rect.minX + normalized.minX * rect.width))
        let y = min(rect.maxY - h, max(rect.minY, rect.minY + normalized.minY * rect.height))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

struct StreamPreset: Codable, Identifiable {
    var id = UUID()
    let name: String
    let kind: CaptureKind
    let sourceKey: String?
    let destinationKey: String?
    let position: RelativeWindowFrame?
    let style: PanelStyle
    let fps: Int
    let cursor: Bool
    let hdr: Bool
    let effects: VideoEffects
    var automatic: Bool?
    var detail: CaptureDetail?

    var valid: Bool {
        guard !name.isEmpty, name.count <= 64, (0...200).contains(fps),
            (kind == .display) == (sourceKey != nil),
            sourceKey == nil || sourceKey != destinationKey,
            effects.chain.count <= 32, effects.moreLUTs.count <= 3,
            (0.2...1).contains(effects.opacity), (1...4).contains(effects.zoom),
            (-0.75...0.75).contains(effects.keystone),
            (-1...1).contains(effects.panX), (-1...1).contains(effects.panY),
            (0...1).contains(effects.blendAmount), (0...2).contains(effects.saturation),
            (0.5...1.5).contains(effects.contrast), (0...1).contains(effects.sharpen),
            (-3...3).contains(effects.exposure), (0.4...2.5).contains(effects.gamma),
            (-180...180).contains(effects.hue), (2500...10000).contains(effects.temperature),
            Set(effects.chain.map(\.id)).count == effects.chain.count,
            effects.chain.allSatisfy({ $0.filter.range.contains($0.intensity) })
        else { return false }
        if let frame = position?.normalized {
            guard frame.origin.x.isFinite, frame.origin.y.isFinite, frame.size.width.isFinite,
                frame.size.height.isFinite, frame.size.width > 0, frame.size.height > 0
            else { return false }
        }
        for margins in [effects.mask, effects.crop] {
            guard [margins.top, margins.bottom, margins.left, margins.right].allSatisfy({ (0...1).contains($0) }),
                margins.top + margins.bottom < 1, margins.right + margins.left < 1
            else { return false }
        }
        let cubes = [effects.lut].compactMap { $0 } + effects.moreLUTs
        return cubes.allSatisfy {
            (2...65).contains($0.dimension) && $0.data.count == $0.dimension * $0.dimension * $0.dimension * 16
        }
    }
}

enum StreamStorage {
    private static var url: URL {
        URL.applicationSupportDirectory.appending(path: "LumaDeck/StudioStreams-v1.plist")
    }
    static func read(from file: URL? = nil) -> [StreamPreset] {
        let path = file ?? url
        guard let data = try? Data(contentsOf: path, options: .mappedIfSafe), data.count <= 96 * 1024 * 1024,
            let items = try? PropertyListDecoder().decode([StreamPreset].self, from: data)
        else { return [] }
        var seen = Set<UUID>()
        return items.filter { $0.valid && seen.insert($0.id).inserted }
    }

    static func save(_ items: [StreamPreset], to file: URL? = nil) throws {
        let path = file ?? url
        guard items.allSatisfy(\.valid) else {
            throw StudioError(
                L10n.text("Проверьте параметры показа и его название.", "Check the stream settings and preset name."))
        }
        let data = try PropertyListEncoder().encode(items)
        guard data.count <= 96 * 1024 * 1024 else {
            throw StudioError(
                L10n.text(
                    "Шаблоны занимают более 96 МиБ. Сократите число LUT.",
                    "Your presets exceed the 96 MiB limit. Remove some LUTs and try again."))
        }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: path, options: .atomic)
    }
}

extension NSScreen {
    var placementKey: String? {
        guard let id = (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
            return nil
        }
        return DisplayKey.resolve(id)
    }
}

extension StudioController {
    func saveSession(_ session: CaptureSession, name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else {
            throw StudioError(
                L10n.text("Введите название длиной до 64 символов.", "Enter a name of up to 64 characters."))
        }
        guard !presets.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw StudioError(L10n.text("Уже есть шаблон с таким именем.", "A preset with this name already exists."))
        }
        let request = session.request
        let source = request.sourceID.flatMap(DisplayKey.resolve)
        let destination = DisplayKey.resolve(request.targetID)
        guard request.targetID == 0 || destination != nil else {
            throw StudioError(L10n.text("Не найден экран назначения.", "The destination display couldn’t be found."))
        }
        var position: RelativeWindowFrame?
        if destination == nil, let screen = session.window.screen, let key = screen.placementKey {
            position = RelativeWindowFrame(identity: key, window: session.window.frame, visible: screen.visibleFrame)
        }
        let value = StreamPreset(
            name: name, kind: request.kind, sourceKey: source,
            destinationKey: destination, position: position, style: session.style,
            fps: request.fps, cursor: request.cursor, hdr: request.hdr, effects: session.effects, detail: request.detail
        )
        let updated = presets + [value]
        try StreamStorage.save(updated)
        presets = updated
    }

    func forgetPreset(_ item: StreamPreset) {
        do {
            let updated = presets.filter { $0.id != item.id }
            try StreamStorage.save(updated)
            presets = updated
        } catch { previewError = error.localizedDescription }
    }

    func restore(_ item: StreamPreset, automatic: Bool = false) {
        guard !busy else { return }
        do {
            func display(_ key: String?) throws -> CGDirectDisplayID {
                guard let key else { return 0 }
                let matches = targets.filter { DisplayKey.resolve($0.id) == key }
                guard matches.count == 1, let match = matches.first else {
                    throw StudioError(
                        L10n.text(
                            "Подключите исходные дисплеи из шаблона «\(item.name)».",
                            "Connect the displays used by the “\(item.name)” preset."))
                }
                return match.id
            }
            let source = try display(item.sourceKey)
            let destination = try display(item.destinationKey)
            let request = try CaptureRequest(
                kind: item.kind, display: source, target: destination,
                occupied: occupied, fps: item.fps, cursor: item.cursor, hdr: item.hdr,
                effects: item.effects, position: item.position, style: item.style, presetID: item.id,
                detail: item.detail ?? .automatic)
            start(request, allowPrompt: !automatic)
        } catch { previewError = error.localizedDescription }
    }
}

/// Fire once for each transition to a complete, unambiguous desktop set.
/// Closing a stream or cancelling its start does not immediately reopen it.
struct StreamTrigger {
    private var ready = Set<UUID>()

    mutating func update(_ items: [StreamPreset], identities: [String]) -> [UUID] {
        let counts = Dictionary(grouping: identities, by: { $0 }).mapValues(\.count)
        let available = items.filter { item in
            guard item.automatic == true, item.kind == .display, let source = item.sourceKey,
                counts[source] == 1
            else { return false }
            return item.destinationKey.map { counts[$0] == 1 } ?? true
        }.map(\.id)
        defer { ready = Set(available) }
        return available.filter { !ready.contains($0) }
    }
}

extension StudioController {
    func setAutomatic(_ item: StreamPreset, enabled: Bool) {
        guard item.kind == .display, let index = presets.firstIndex(where: { $0.id == item.id }) else { return }
        var updated = presets
        updated[index].automatic = enabled
        do {
            try StreamStorage.save(updated)
            presets = updated
            _ = streamTrigger.update(presets, identities: targets.compactMap { DisplayKey.resolve($0.id) })
        } catch { previewError = error.localizedDescription }
    }

    func scheduleStreams() {
        streamTask?.cancel()
        guard presets.contains(where: { $0.automatic == true }) else { return }
        streamTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.7))
            for _ in 0..<90 {
                guard !Task.isCancelled, let self else { return }
                if !self.busy, self.mayStartAutomaticStreams() {
                    self.refreshScreens()
                    let added = self.streamTrigger.update(
                        self.presets, identities: self.targets.compactMap { DisplayKey.resolve($0.id) })
                    for next in added where !self.streamQueue.contains(next) { self.streamQueue.append(next) }
                    guard !self.streamQueue.isEmpty else { return }
                    let id = self.streamQueue.removeFirst()
                    guard let item = self.presets.first(where: { $0.id == id && $0.automatic == true }),
                        !self.sessions.contains(where: { $0.request.presetID == id })
                    else { continue }
                    guard CGPreflightScreenCaptureAccess() else {
                        self.streamQueue.removeAll()
                        self.previewError = L10n.text(
                            "Для автопоказа требуется ранее выданное разрешение на запись экрана.",
                            "To start a stream automatically, first allow LumaDeck to record the screen.")
                        return
                    }
                    self.restore(item, automatic: true)
                    if self.streamQueue.isEmpty { return }
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
            self?.streamQueue.removeAll()
        }
    }
}
