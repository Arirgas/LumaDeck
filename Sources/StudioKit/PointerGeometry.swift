import CoreGraphics

private extension CGRect {
    // Core Image and Quartz use opposite Y axes. A top-edge point at y=0
    // becomes exactly maxY and would otherwise fail CGRect.contains.
    func containsImagePoint(_ point: CGPoint) -> Bool {
        !isEmpty && point.x >= minX && point.y >= minY && point.x <= maxX && point.y <= maxY
    }
}

/// The preview and Quartz input use top-left coordinates. Crops, masks and
/// transforms use bottom-left Core Image coordinates. Reverse the exact
/// rendering operations, including the projective trapezoid.
struct PointerGeometry {
    let source: CGSize
    let viewport: CGSize
    let effects: VideoEffects

    func point(_ pixel: CGPoint, in destination: CGRect) -> CGPoint? {
        let view = CGRect(origin: .zero, size: viewport)
        let input = CGRect(origin: .zero, size: source)
        guard !input.isEmpty, !view.isEmpty, !destination.isEmpty, view.contains(pixel) else { return nil }
        let crop = effects.crop.visible(in: input)
        let region = CGRect(origin: .zero, size: crop.size)
        let turned = CGRect(
            origin: .zero,
            size: effects.turn.swapsAxes
                ? CGSize(width: crop.height, height: crop.width) : crop.size)
        let inverse = effects.transform(source: turned, bounds: view).inverted()
        let projected = pixel.applying(inverse)
        guard turned.containsImagePoint(projected) else { return nil }
        var x = projected.x / turned.width, y = projected.y / turned.height
        if effects.keystone != 0 {
            let top = 1 - max(0, effects.keystone)
            let bottom = 1 - max(0, -effects.keystone)
            let width = bottom * (1 - y) + top * y
            guard width > 0 else { return nil }
            x = 0.5 + (x - 0.5) / width
            y = top * y / width
            guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        }
        if effects.mirrored { x = 1 - x }
        if effects.flipVertical { y = 1 - y }
        switch effects.turn {
        case .none: break
        case .right: (x, y) = (1 - y, x)
        case .inverted: (x, y) = (1 - x, 1 - y)
        case .left: (x, y) = (y, 1 - x)
        }
        let local = CGPoint(x: x * crop.width, y: y * crop.height)
        guard effects.mask.visible(in: region).containsImagePoint(local) else { return nil }
        let inCapture = CGPoint(x: local.x + crop.minX, y: source.height - local.y - crop.minY)
        // ScreenCaptureKit centers a resized source within its fixed buffer.
        let fit = min(source.width / destination.width, source.height / destination.height)
        let image = CGRect(
            x: (source.width - destination.width * fit) * 0.5,
            y: (source.height - destination.height * fit) * 0.5,
            width: destination.width * fit, height: destination.height * fit)
        guard image.containsImagePoint(inCapture) else { return nil }
        return CGPoint(
            x: min(destination.maxX.nextDown, destination.minX + (inCapture.x - image.minX) / fit),
            y: min(destination.maxY.nextDown, destination.minY + (inCapture.y - image.minY) / fit))
    }
}

extension PointerGeometry {
    /// Forward map for source-pointer highlighting. This mirrors point(_:in:)
    /// but accepts a Quartz desktop position and returns a Metal texture point.
    func pixel(for point: CGPoint, in destination: CGRect) -> CGPoint? {
        let view = CGRect(origin: .zero, size: viewport)
        let input = CGRect(origin: .zero, size: source)
        guard destination.contains(point), !view.isEmpty, !input.isEmpty else { return nil }
        let fit = min(source.width / destination.width, source.height / destination.height)
        let capture = CGPoint(
            x: (point.x - destination.midX) * fit + source.width / 2,
            y: (destination.midY - point.y) * fit + source.height / 2)
        let crop = effects.crop.visible(in: input)
        let local = CGPoint(x: capture.x - crop.minX, y: capture.y - crop.minY)
        guard effects.mask.visible(in: CGRect(origin: .zero, size: crop.size)).containsImagePoint(local) else {
            return nil
        }
        var x = local.x / crop.width, y = local.y / crop.height
        switch effects.turn {
        case .none: break
        case .right: (x, y) = (y, 1 - x)
        case .inverted: (x, y) = (1 - x, 1 - y)
        case .left: (x, y) = (1 - y, x)
        }
        if effects.mirrored { x = 1 - x }
        if effects.flipVertical { y = 1 - y }
        if effects.keystone != 0 {
            let top = 1 - max(0, effects.keystone)
            let bottom = 1 - max(0, -effects.keystone)
            let denominator = top * (1 - y) + bottom * y
            guard denominator > 0 else { return nil }
            y = bottom * y / denominator
            x = 0.5 + (x - 0.5) * (bottom * (1 - y) + top * y)
        }
        let turned = CGRect(
            origin: .zero,
            size: effects.turn.swapsAxes
                ? CGSize(width: crop.height, height: crop.width) : crop.size)
        let position = CGPoint(x: x * turned.width, y: y * turned.height)
            .applying(effects.transform(source: turned, bounds: view))
        return view.contains(position) ? position : nil
    }
}
