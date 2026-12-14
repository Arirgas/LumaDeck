import AppKit
import LumaLanguage

extension PointerGeometry {
    /// Drag coordinates use the preview's top-left origin. A projective
    /// transform can map a rectangle to a quadrilateral, so use its bounding box.
    func selectedMargins(_ selection: CGRect) -> FrameMargins? {
        let rect = selection.standardized.intersection(CGRect(origin: .zero, size: viewport))
        guard !rect.isNull, rect.width >= 3, rect.height >= 3 else { return nil }
        let sourceBox = CGRect(origin: .zero, size: source)
        let xs = [rect.minX, min(rect.maxX, viewport.width.nextDown)]
        let ys = [rect.minY, min(rect.maxY, viewport.height.nextDown)]
        var mapped = [CGPoint]()
        for x in xs {
            for y in ys {
                guard let point = point(CGPoint(x: x, y: y), in: sourceBox) else { return nil }
                mapped.append(point)
            }
        }
        let pointsX = mapped.map(\.x), pointsY = mapped.map(\.y)
        guard let x0 = pointsX.min()?.rounded(), let x1 = pointsX.max()?.rounded(),
            let y0 = pointsY.min()?.rounded(), let y1 = pointsY.max()?.rounded(),
            x1 - x0 >= max(2, source.width * 0.02), y1 - y0 >= max(2, source.height * 0.02)
        else { return nil }
        return FrameMargins(
            top: y0 / source.height, bottom: 1 - y1 / source.height, left: x0 / source.width,
            right: 1 - x1 / source.width)
    }
}

/// A temporary overlay on the existing preview, never a global tool window.
/// All input stays local to the preview. No capture is started by the selector.
@MainActor
final class CropSelection: NSView {
    private weak var session: CaptureSession?
    private var start: CGPoint?
    private var selection: CGRect?
    private var invalid = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(_ session: CaptureSession) {
        self.session = session
        super.init(frame: session.window.canvas.bounds)
        autoresizingMask = [.width, .height]
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("Unavailable") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, selection != nil { accept(); return }
        start = convert(event.locationInWindow, from: nil)
        selection = nil
        invalid = false
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y).standardized
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        start = nil
        invalid = margins() == nil
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) { finish() }
    override func cancelOperation(_ sender: Any?) { finish() }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: finish()
        case 36, 76: accept()
        default: super.keyDown(with: event)
        }
    }

    private func margins() -> FrameMargins? {
        guard let session, let selection else { return nil }
        return PointerGeometry(
            source: CGSize(width: session.size.width, height: session.size.height),
            viewport: bounds.size, effects: session.effects
        ).selectedMargins(selection)
    }

    private func accept() {
        guard let margins = margins() else { invalid = true; needsDisplay = true; return }
        finish()
        session?.effects.crop = margins
    }

    func finish() {
        window?.makeFirstResponder(nil)
        removeFromSuperview()
        session?.window.canvas.selector = nil
        if let session { session.style.apply(to: session.window) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shade = NSBezierPath(rect: bounds)
        if let selection, !selection.isEmpty { shade.appendRect(selection) }
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.35).setFill()
        shade.fill()
        if let selection, !selection.isEmpty {
            let frame = NSBezierPath(rect: selection)
            frame.lineWidth = session?.cropWidth ?? 2
            let color = session?.cropColor.color ?? .controlAccentColor
            (invalid ? NSColor.systemRed : color).setStroke()
            frame.stroke()
        }
        let text =
            invalid
            ? L10n.text("Выберите область внутри изображения", "Select an area inside the image")
            : L10n.text(
                "Обведите область   ·   ↩ принять   ·   Esc отменить",
                "Drag to select   ·   Return to apply   ·   Esc to cancel")
        let label = NSAttributedString(
            string: text,
            attributes: [
                .backgroundColor: NSColor.black.withAlphaComponent(0.8), .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            ])
        label.draw(in: CGRect(x: 6, y: 6, width: max(1, bounds.width - 12), height: 48))
    }
}

extension CaptureSession {
    func beginCrop() {
        if let existing = window.canvas.selector { existing.finish(); return }
        pointer.disable()
        let overlay = CropSelection(self)
        window.canvas.selector = overlay
        window.isMovableByWindowBackground = false
        window.canvas.addSubview(overlay)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(overlay)
    }
}
