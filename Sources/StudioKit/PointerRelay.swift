import AppKit
import ScreenCaptureKit
import LumaLanguage

enum PointerHighlight: String, CaseIterable {
    case off = "Выключено", accent = "Системный", blue = "Синий", red = "Красный"
    case green = "Зелёный", yellow = "Жёлтый", purple = "Фиолетовый"
    var color: NSColor {
        switch self {
        case .off: return .clear
        case .accent: return .controlAccentColor
        case .blue: return .systemBlue
        case .red: return .systemRed
        case .green: return .systemGreen
        case .yellow: return .systemYellow
        case .purple: return .systemPurple
        }
    }
}

enum PointerMode: String, CaseIterable {
    case disabled = "Выключено"
    case jump = "⌘-щелчок переносит указатель"
    case relay = "Передавать мышь и прокрутку"
    case exclude = "Не пускать указатель на экран показа"
    case through = "Пропускать щелчки сквозь окно"
}

private struct WindowHit {
    let pid: pid_t
    let number: CGWindowID
    let bounds: CGRect

    static func visible() -> [WindowHit] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return windows.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0,
                let number = info[kCGWindowNumber as String] as? CGWindowID,
                let rectangle = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: rectangle),
                (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return WindowHit(pid: pid, number: number, bounds: bounds)
        }
    }
}

/// Receives only events over this preview. No global input monitoring,
/// keyboard forwarding, background automation or saved activation state.
@MainActor
final class PointerRelay: ObservableObject {
    @Published private(set) var mode = PointerMode.disabled
    @Published private(set) var error: String?
    @Published private(set) var canReturn = false
    @Published var highlight = PointerHighlight.off { didSet { trackPointer() } }
    @Published var thickness: CGFloat = 3
    private var tracker: Task<Void, Never>?

    private static weak var guardOwner: PointerRelay?
    private weak var panel: PreviewPanel?
    private let source: CGDirectDisplayID?
    private let destination: CGDirectDisplayID
    private let selectedWindow: (id: CGWindowID, pid: pid_t)?
    private var returnPoint: CGPoint?
    private var lastMove: TimeInterval = 0
    private var lastWarp: TimeInterval = 0
    private var pressed: (target: WindowHit, point: CGPoint, button: CGMouseButton)?

    init(request: CaptureRequest, filter: SCContentFilter, panel: PreviewPanel) {
        self.panel = panel
        source = request.sourceID
        destination = request.targetID
        if #available(macOS 15.2, *), request.kind == .window,
            filter.includedWindows.count == 1, let item = filter.includedWindows.first,
            let app = item.owningApplication
        {
            selectedWindow = (item.windowID, app.processID)
        } else {
            selectedWindow = nil
        }
        panel.canvas.pointer = self
    }

    var modes: [PointerMode] {
        var result: [PointerMode] = [.disabled]
        if source != nil || selectedWindow != nil { result += [.jump, .relay] }
        if destination != 0 && source != nil { result.append(.exclude) }
        if destination == 0 { result.append(.through) }
        return result
    }

    private func trackPointer() {
        tracker?.cancel()
        panel?.canvas.layer?.borderWidth = 0
        guard highlight != .off, source != nil else { return }
        tracker = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.updateBorder()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func updateBorder() {
        guard let source, let panel, panel.isVisible, panel.occlusionState.contains(.visible),
            let buffer = panel.canvas.frameBuffer, CGDisplayIsActive(source) != 0
        else {
            panel?.canvas.layer?.borderWidth = 0
            return
        }
        let cursor = NSEvent.mouseLocation
        let location = CGPoint(x: cursor.x, y: CGDisplayBounds(CGMainDisplayID()).height - cursor.y)
        let geometry = PointerGeometry(
            source: CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)),
            viewport: panel.canvas.drawableSize, effects: panel.canvas.effects)
        let match = geometry.pixel(for: location, in: CGDisplayBounds(source)) != nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.canvas.layer?.borderColor = highlight.color.cgColor
        panel.canvas.layer?.borderWidth = match ? thickness : 0
        CATransaction.commit()
    }

    func set(_ next: PointerMode) {
        guard mode != next, let panel else { return }
        disable(clearHighlight: false)
        guard modes.contains(next), next != .disabled else { return }
        if next == .relay && !CGPreflightPostEventAccess() {
            error = L10n.text(
                "Для передачи мыши дайте LumaDeck универсальный доступ и снова выберите режим.",
                "Allow LumaDeck in the Accessibility settings, then select the pointer mode again.")
            return
        }
        if next == .exclude {
            Self.guardOwner?.disable()
            Self.guardOwner = self
        }
        if next == .through { panel.ignoresMouseEvents = true }
        panel.isMovableByWindowBackground = false
        panel.acceptsMouseMovedEvents = next == .relay || next == .exclude
        panel.canvas.updateTrackingAreas()
        mode = next
    }

    func disable(clearHighlight: Bool = true) {
        if clearHighlight && highlight != .off { highlight = .off }
        releasePressed()
        if Self.guardOwner === self { Self.guardOwner = nil }
        panel?.ignoresMouseEvents = false
        panel?.acceptsMouseMovedEvents = false
        panel?.isMovableByWindowBackground = destination == 0 && panel?.isMovable == true
        mode = .disabled
        returnPoint = nil
        canReturn = false
        error = nil
    }

    func returnCursor() {
        guard let returnPoint else { return }
        self.returnPoint = nil
        canReturn = false
        _ = CGWarpMouseCursorPosition(returnPoint)
    }

    private func mapped(_ event: NSEvent, bounds: CGRect) -> CGPoint? {
        guard let canvas = panel?.canvas, let buffer = canvas.frameBuffer else { return nil }
        let point = canvas.convert(event.locationInWindow, from: nil)
        let rect = canvas.bounds
        guard rect.contains(point), rect.width > 0, rect.height > 0 else { return nil }
        let x = (point.x - rect.minX) / rect.width
        let y = canvas.isFlipped ? (point.y - rect.minY) / rect.height : (rect.maxY - point.y) / rect.height
        let size = canvas.drawableSize
        let geometry = PointerGeometry(
            source: CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)),
            viewport: size, effects: canvas.effects)
        return geometry.point(CGPoint(x: x * size.width, y: y * size.height), in: bounds)
    }

    func handle(_ event: NSEvent) -> Bool {
        guard mode != .disabled, mode != .through, let panel, panel.isVisible else { return false }
        let move = event.type == .mouseMoved || event.type == .mouseEntered
        let now = ProcessInfo.processInfo.systemUptime
        if move && now - lastMove < 1 / 45.0 { return true }
        if move { lastMove = now }
        if mode == .jump && !(event.type == .leftMouseDown && event.modifierFlags.contains(.command)) {
            return false
        }
        if mode == .exclude {
            guard move, NSEvent.pressedMouseButtons == 0, now - lastWarp > 0.18,
                let source, source != destination, CGDisplayIsActive(source) != 0,
                CGDisplayMirrorsDisplay(destination) == 0, CGDisplayMirrorsDisplay(source) == 0
            else { return false }
            let frame = CGDisplayBounds(source)
            let point = mapped(event, bounds: frame) ?? CGPoint(x: frame.midX, y: frame.midY)
            lastWarp = now
            _ = CGWarpMouseCursorPosition(point)
            return true
        }
        let windows = mode == .relay || selectedWindow != nil ? WindowHit.visible() : []
        let frame: CGRect
        if let source, CGDisplayIsActive(source) != 0 {
            frame = CGDisplayBounds(source)
        } else if let selectedWindow,
            let target = windows.first(where: {
                $0.number == selectedWindow.id && $0.pid == selectedWindow.pid
            })
        {
            frame = target.bounds
        } else {
            releasePressed(); return true
        }

        guard let point = mapped(event, bounds: frame) else {
            if event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp {
                releasePressed()
            }
            return true
        }
        if mode == .jump {
            returnPoint = event.cgEvent?.location
            canReturn = returnPoint != nil
            _ = CGWarpMouseCursorPosition(point)
            return true
        }
        guard mode == .relay else { return false }
        let up = event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp
        let drag =
            event.type == .leftMouseDragged || event.type == .rightMouseDragged || event.type == .otherMouseDragged
        let down = event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown
        guard down || up || drag || move || event.type == .scrollWheel else { return false }
        guard event.type != .mouseEntered, let copy = event.cgEvent?.copy() else { return true }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let target: WindowHit
        if up || drag {
            guard let held = pressed,
                let same = windows.first(where: { $0.number == held.target.number && $0.pid == held.target.pid })
            else {
                releasePressed()
                return true
            }
            target = same
            if up { pressed = nil } else { pressed?.point = point }
        } else {
            guard let hit = windows.first(where: { $0.bounds.contains(point) }) else { return true }
            guard hit.pid != ownPID, selectedWindow == nil || selectedWindow?.id == hit.number else {
                if down {
                    error = L10n.text(
                        "Исходная точка перекрыта другим окном. Откройте исходное окно и повторите.",
                        "Another window is covering this part of the source. Bring the source window to the front and try again."
                    )
                }
                return true
            }
            target = hit
            if down {
                releasePressed()
                guard (0...2).contains(event.buttonNumber),
                    let button = CGMouseButton(rawValue: UInt32(event.buttonNumber))
                else { return true }
                pressed = (target, point, button)
                error = nil
            }
        }
        send(copy, point: point, target: target)
        return true
    }

    private func send(_ event: CGEvent, point: CGPoint, target: WindowHit) {
        event.location = point
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.number))
        event.setIntegerValueField(
            .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.number))
        event.postToPid(target.pid)
    }

    private func releasePressed() {
        guard let held = pressed else { return }
        pressed = nil
        let up: CGEventType =
            held.button == .left ? .leftMouseUp : (held.button == .right ? .rightMouseUp : .otherMouseUp)
        if let release = CGEvent(
            mouseEventSource: nil, mouseType: up,
            mouseCursorPosition: held.point, mouseButton: held.button)
        {
            send(release, point: held.point, target: held.target)
        }
    }
}
