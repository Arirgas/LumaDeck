import AppKit

enum StreamAction: String, CaseIterable {
    case pause, flipX, flipY, turn, cropLeft, cropRight, cropTop, cropBottom, resetCrop, fullScreen

    func applying(to input: VideoEffects) -> VideoEffects? {
        var result = input
        func step(_ current: Double, opposite: Double) -> Double {
            min(current + 0.01, max(0, 0.98 - opposite))
        }
        switch self {
        case .pause, .fullScreen: return nil
        case .flipX: result.mirrored.toggle()
        case .flipY: result.flipVertical.toggle()
        case .turn: result.turn = VideoTurn(rawValue: (input.turn.rawValue + 90) % 360) ?? .none
        case .cropLeft: result.crop.left = step(input.crop.left, opposite: input.crop.right)
        case .cropRight: result.crop.right = step(input.crop.right, opposite: input.crop.left)
        case .cropTop: result.crop.top = step(input.crop.top, opposite: input.crop.bottom)
        case .cropBottom: result.crop.bottom = step(input.crop.bottom, opposite: input.crop.top)
        case .resetCrop: result.crop = FrameMargins()
        }
        return result
    }
}

extension StudioController {
    /// Act only on an existing session. No command starts a capture or
    /// requests permission. Prefer the key preview, then the newest session.
    @discardableResult
    public func streamAction(_ command: String) -> Bool {
        guard let action = StreamAction(rawValue: command),
            let session = sessions.first(where: { $0.window.isKeyWindow }) ?? sessions.last
        else { return false }
        session.window.canvas.selector?.finish()
        switch action {
        case .pause:
            let old = session.frozen
            session.toggleFreeze()
            return old != session.frozen
        case .fullScreen:
            return session.togglePictureFullScreen()
        default:
            guard let changed = action.applying(to: session.effects) else { return false }
            session.pointer.disable()
            session.effects = changed
            return true
        }
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        (notification.object as? PreviewPanel)?.changingFullScreen = false
    }

    public func windowWillExitFullScreen(_ notification: Notification) {
        (notification.object as? PreviewPanel)?.changingFullScreen = true
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? PreviewPanel else { return }
        restorePresentation(window)
    }

    public func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        if let preview = window as? PreviewPanel { restorePresentation(preview) }
    }

    public func windowDidFailToExitFullScreen(_ window: NSWindow) {
        (window as? PreviewPanel)?.changingFullScreen = false
    }

    private func restorePresentation(_ window: PreviewPanel) {
        window.changingFullScreen = false
        guard let session = sessions.first(where: { $0.window === window }) else { return }
        window.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        session.style.apply(to: window)
        window.updateEffects(session.effects)
    }
}

extension CaptureSession {
    @discardableResult
    func togglePictureFullScreen() -> Bool {
        guard request.targetID == 0, !window.changingFullScreen, window.attachedSheet == nil,
            (window.tabbedWindows?.count ?? 0) <= 1
        else { return false }
        pointer.disable()
        window.canvas.selector?.finish()
        window.changingFullScreen = true
        if !window.styleMask.contains(.fullScreen) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.level = .normal
            window.styleMask.insert(.resizable)
            window.styleMask.remove(.fullSizeContentView)
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.contentAspectRatio = .zero
            window.collectionBehavior = [.fullScreenPrimary]
            window.makeKeyAndOrderFront(nil)
        }
        window.toggleFullScreen(nil)
        return true
    }
}
