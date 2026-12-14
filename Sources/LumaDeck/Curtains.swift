import AppKit
import SwiftUI
import DeckCore

/// A temporary opaque cover, never a power command. A single click on any
/// part of the covered screen dismisses it without forwarding the click.
private final class CoverView: NSView {
    var dismiss: () -> Void = {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { dismiss() }
    override func rightMouseDown(with event: NSEvent) { dismiss() }
    override func otherMouseDown(with event: NSEvent) { dismiss() }
}

@MainActor final class Curtains: ObservableObject {
    @Published private var covers = [UInt32: NSPanel]()
    private var guides = [NSPanel]()
    private var hideTask: Task<Void, Never>?
    private func panel(for rect: NSRect) -> NSPanel {
        let p = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return p
    }
    func covered(_ id: UInt32) -> Bool { covers[id] != nil }
    func flip(_ s: Screen) {
        if let p = covers.removeValue(forKey: s.id) { p.orderOut(nil); return }
        guard s.active, s.isCurrent, s.mirroredBy == 0,
            let native = NSScreen.screens.first(where: {
                $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 == s.id
            })
        else { return }
        let p = panel(for: native.frame)
        p.backgroundColor = .black
        let box = CoverView(frame: .init(origin: .zero, size: native.frame.size))
        box.dismiss = { [weak self] in self?.covers.removeValue(forKey: s.id)?.orderOut(nil) }
        p.contentView = box
        covers[s.id] = p
        p.orderFrontRegardless()
    }
    func identify(_ screens: [Screen]) {
        clear()
        for native in NSScreen.screens {
            guard let id = native.deviceDescription[.init("NSScreenNumber")] as? UInt32,
                let s = screens.first(where: { $0.id == id })
            else { continue }
            let rect = NSRect(x: native.frame.midX - 175, y: native.frame.midY - 74, width: 350, height: 148)
            let p = panel(for: rect)
            p.ignoresMouseEvents = true
            p.isOpaque = false
            p.backgroundColor = .clear
            p.contentView = NSHostingView(
                rootView: VStack(spacing: 8) {
                    Text("ID " + String(id)).font(.system(size: 42, weight: .semibold, design: .rounded))
                    Text(s.name).font(.title2).lineLimit(1)
                    Text(s.symbol).foregroundStyle(.secondary)
                }.frame(width: 350, height: 148).floatingPane(radius: 32))
            guides.append(p)
            p.orderFrontRegardless()
        }
        hideTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            self?.clearGuides()
        }
    }
    private func clearGuides() {
        hideTask?.cancel()
        for p in guides { p.orderOut(nil) }
        guides.removeAll()
    }
    func clear() {
        clearGuides()
        for p in covers.values { p.orderOut(nil) }
        if !covers.isEmpty { covers.removeAll() }
    }
}
