import AppKit

func draw(size: Int) throws -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }
    let scale = CGFloat(size) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
    let face = NSBezierPath(roundedRect: NSRect(x: 94, y: 94, width: 836, height: 836), xRadius: 190, yRadius: 190)
    NSGradient(
        starting: NSColor(srgbRed: 0.035, green: 0.066, blue: 0.15, alpha: 1),
        ending: NSColor(srgbRed: 0.055, green: 0.23, blue: 0.32, alpha: 1))!.draw(in: face, angle: 70)
    NSColor(white: 1, alpha: 0.12).setStroke()
    face.lineWidth = 7
    face.stroke()
    let glyph = NSBezierPath()
    glyph.move(to: NSPoint(x: 218, y: 724))
    glyph.curve(
        to: NSPoint(x: 512, y: 461), controlPoint1: NSPoint(x: 350, y: 716), controlPoint2: NSPoint(x: 450, y: 603))
    glyph.curve(
        to: NSPoint(x: 806, y: 724), controlPoint1: NSPoint(x: 574, y: 603), controlPoint2: NSPoint(x: 674, y: 716))
    glyph.curve(
        to: NSPoint(x: 512, y: 211), controlPoint1: NSPoint(x: 650, y: 512), controlPoint2: NSPoint(x: 572, y: 311))
    glyph.curve(
        to: NSPoint(x: 218, y: 724), controlPoint1: NSPoint(x: 452, y: 311), controlPoint2: NSPoint(x: 374, y: 512))
    glyph.close()
    glyph.appendOval(in: NSRect(x: 451, y: 650, width: 122, height: 122))
    NSGradient(starting: NSColor(srgbRed: 0.19, green: 0.94, blue: 0.78, alpha: 1), ending: .white)!.draw(
        in: glyph, angle: 90)
    return rep.representation(using: .png, properties: [:])!
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for base in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let file = "icon_\(base)x\(base)" + (factor == 2 ? "@2x" : "") + ".png"
        try draw(size: base * factor).write(to: directory.appendingPathComponent(file))
    }
}
