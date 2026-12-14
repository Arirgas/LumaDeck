import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
func color(_ hex: Int, _ alpha: Double = 1) -> NSColor {
    NSColor(
        srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255,
        alpha: alpha)
}

func draw(_ n: Int, to file: String) throws {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    }
    func gradient(_ path: NSBezierPath, _ colors: [Int], angle: CGFloat = 65) {
        NSGradient(colors: colors.map { color($0) })!.draw(in: path, angle: angle)
    }
    func edge(_ path: NSBezierPath, _ width: Double, _ alpha: Double) {
        path.lineWidth = width
        color(0xffffff, alpha).setStroke()
        path.stroke()
    }
    let body = rounded(100, 100, 824, 824, 190)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = CGFloat(n) * 0.024
    shadow.shadowOffset = .init(width: 0, height: -CGFloat(n) * 0.016)
    shadow.shadowColor = color(0x001526, 0.3)
    shadow.set()
    color(0x08324b).setFill()
    body.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(body, [0x051A33, 0x126376, 0x46CFBF], angle: 58)
    edge(body, 5, 0.40)
    let stand = rounded(365, 214, 294, 43, 22)
    gradient(stand, [0x7ACACD, 0xEBFFFC])
    gradient(rounded(479, 240, 66, 100, 11), [0xC5F6F1, 0x3B919F])
    let display = rounded(193, 307, 638, 464, 67)
    gradient(display, [0x97E2DC, 0xFFFFFF], angle: 95)
    edge(display, 4, 0.77)
    let screen = rounded(227, 341, 570, 396, 37)
    NSGraphicsContext.saveGraphicsState()
    screen.addClip()
    gradient(screen, [0xF9BA87, 0x48C6C1, 0x0B4567], angle: 65)
    let sun = NSBezierPath(ovalIn: NSRect(x: 516, y: 457, width: 199, height: 199))
    gradient(sun, [0xFFAD54, 0xFFF9D1], angle: 88)
    func hills(_ points: [(CGFloat, CGFloat)], _ colors: [Int]) {
        let path = NSBezierPath()
        path.move(to: .init(x: 200, y: 310))
        for (x, y) in points { path.line(to: .init(x: x, y: y)) }
        path.line(to: .init(x: 820, y: 310))
        path.close()
        gradient(path, colors, angle: 80)
    }
    hills([(200, 510), (365, 622), (511, 479), (583, 535), (664, 472), (830, 568)], [0x23A79C, 0xA9FFF0])
    hills([(200, 470), (322, 509), (405, 452), (496, 523), (647, 417), (835, 557)], [0x0F506B, 0x1B99A3])
    hills([(200, 455), (292, 404), (391, 450), (541, 394), (726, 462), (820, 421)], [0x091830, 0x184D64])
    NSGraphicsContext.restoreGraphicsState()
    edge(screen, 4, 0.55)
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(file))
}
for size in [16, 32, 128, 256, 512] {
    try draw(size, to: "icon_\(size)x\(size).png")
    try draw(size * 2, to: "icon_\(size)x\(size)@2x.png")
}
