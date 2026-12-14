import LumaLanguage
import AppKit
import MetalKit
import SwiftUI

enum ReferenceSteps {
    static func steps(_ target: Double) -> [Double] {
        let peak = target.isFinite ? min(2, max(1, target)) : 1
        return (0...7).map { peak * (0.86 + Double($0) * 0.02) }
    }
}

/// A small EDR surface on the selected screen. It contains only synthetic
/// reference swatches and does not request access to the user's desktop.
@MainActor
private final class Swatches: MTKView {
    let queue: MTLCommandQueue
    let context: CIContext
    let space: CGColorSpace
    var gain = 1.0

    init?(area frame: NSRect) {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
            let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        else { return nil }
        self.queue = queue
        self.space = space
        context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false, .workingColorSpace: space])
        super.init(frame: frame, device: gpu)
        colorPixelFormat = .rgba16Float
        colorspace = space
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        autoresizingMask = [.width, .height]
        guard let metal = layer as? CAMetalLayer else { return nil }
        metal.wantsExtendedDynamicRangeContent = true
    }
    required init(coder: NSCoder) { fatalError("Unavailable") }
    override func draw(_ dirtyRect: NSRect) {
        guard let drawable = currentDrawable, let command = queue.makeCommandBuffer() else { return }
        let bounds = CGRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
        var image = CIImage(color: .black).cropped(to: bounds)
        for (index, value) in ReferenceSteps.steps(gain).enumerated() {
            let start = (bounds.width * CGFloat(index) / 8).rounded()
            let end = (bounds.width * CGFloat(index + 1) / 8).rounded()
            guard let color = CGColor(colorSpace: space, components: [value, value, value, 1]) else { return }
            let tile = CIImage(color: CIColor(cgColor: color)).cropped(
                to: CGRect(x: start, y: 0, width: end - start, height: bounds.height))
            image = tile.composited(over: image)
        }
        context.render(image, to: drawable.texture, commandBuffer: command, bounds: bounds, colorSpace: space)
        command.present(drawable)
        command.commit()
    }
}

@MainActor
final class WhiteReference: ObservableObject {
    @Published private(set) var id: CGDirectDisplayID?
    @Published private(set) var available = 1.0
    @Published private(set) var warning: String?
    @Published var gain = 1.0 { didSet { canvas?.gain = gain; canvas?.needsDisplay = true } }
    private var timer: Task<Void, Never>?
    private var panel: EffectPanel?
    private var canvas: Swatches?

    func start(_ display: CGDirectDisplayID) {
        stop()
        warning = nil
        guard let screen = NSScreen.forLight(display),
            screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1,
            CGDisplayIsInMirrorSet(display) == 0
        else { warning = L10n.text("Нет запаса EDR.", "No EDR headroom is available."); return }
        let area = screen.visibleFrame
        let width = min(560, area.width * 0.65)
        let rect = NSRect(x: area.midX - width / 2, y: area.minY + 24, width: width, height: 60).integral
        guard let view = Swatches(area: NSRect(origin: .zero, size: rect.size)) else {
            warning = L10n.text("Не удалось создать шкалу Metal.", "Couldn’t create the Metal test pattern.")
            return
        }
        let layer = EffectPanel(frame: rect)
        layer.contentView = view
        canvas = view
        panel = layer
        gain = 1
        id = display
        layer.showEffect()
        timer = Task { @MainActor [weak self] in
            for _ in 0..<90 {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, let now = NSScreen.forLight(display), now.visibleFrame == area,
                    now.maximumPotentialExtendedDynamicRangeColorComponentValue > 1,
                    CGDisplayIsAsleep(display) == 0, CGDisplayIsInMirrorSet(display) == 0,
                    ![.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
                else {
                    self?.stop()
                    return
                }
                available = max(1, Double(now.maximumExtendedDynamicRangeColorComponentValue))
                canvas?.needsDisplay = true
            }
            self?.stop()
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        panel?.removeEffect()
        panel = nil
        canvas = nil
        if id != nil { id = nil }
        available = 1
    }
}

@MainActor
struct ReferenceView: View {
    @ObservedObject var model: WhiteReference
    @ObservedObject var controller: LightController
    let id: CGDirectDisplayID
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.id == id {
                HStack {
                    Text(L10n.text("Шкала белого", "White Test"))
                    let gain =
                        model.gain.formatted(
                            .number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(2))) + "×"
                    Slider(value: $model.gain, in: 1...2, step: 0.01)
                        .accessibilityLabel(L10n.text("Усиление белого", "White level boost"))
                        .accessibilityValue(gain)
                    Text(gain).monospacedDigit()
                }
                Text(
                    L10n.text(
                        "Запас EDR сейчас \(model.available.formatted(.number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(2))))×. Найдите уровень, на котором два крайних светлых поля ещё различимы. Шкала закроется через 45 секунд.",
                        "Current EDR headroom is \(model.available.formatted(.number.locale(Locale(identifier: L10n.language)).precision(.fractionLength(2))))×. Find the highest level where you can still tell the two brightest patches apart. The test closes in 45 seconds."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L10n.text("Сохранить предел", "Save Limit")) {
                        controller.setGainLimit(min(model.available, model.gain), for: id)
                        model.stop()
                    }.disabled(model.gain < 1.01 || model.gain > model.available)
                    Button(L10n.text("Закрыть", "Close")) { model.stop() }
                }
            } else {
                Button(L10n.text("Проверить белый без записи экрана", "Test White Levels Without Screen Recording")) {
                    model.start(id)
                }
                .disabled(controller.settings(id).boost > 1 || controller.live.members[id] != nil)
                if let warning = model.warning { Text(warning).foregroundStyle(.orange) }
            }
        }.font(.callout)
            .onDisappear { if model.id == id { model.stop() } }
    }
}
