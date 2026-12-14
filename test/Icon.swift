import AppKit
let sizes = [16,32,128,256,512]
for size in sizes {
    for scale in [1, 2] {
        let side = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(side)/1024, y: CGFloat(side)/1024)
        let tile = NSBezierPath(roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 197, yRadius: 197)
        NSGradient(starting: NSColor(srgbRed: 0.72, green: 0.26, blue: 0.12, alpha: 1), ending: NSColor(srgbRed: 0.22, green: 0.11, blue: 0.18, alpha: 1))!.draw(in: tile, angle: -75)
        NSColor(srgbRed: 1.0, green: 0.84, blue: 0.58, alpha: 1).setStroke()
        ctx.translateBy(x: 512, y: 512)
        for _ in 0..<4 {
            let p = NSBezierPath()
            p.lineWidth = 58
            p.lineCapStyle = .round
            p.move(to: CGPoint(x: 95, y: 245))
            p.line(to: CGPoint(x: 165, y: 245))
            p.curve(to: CGPoint(x: 245, y: 165), controlPoint1: CGPoint(x: 220, y: 245), controlPoint2: CGPoint(x: 245, y: 220))
            p.line(to: CGPoint(x: 245, y: 95))
            p.stroke()
            ctx.rotate(by: .pi/2)
        }
        let ring = NSBezierPath(ovalIn: NSRect(x: -113, y: -113, width: 226, height: 226))
        ring.lineWidth = 56
        ring.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/AppIcon.iconset/icon_\(size)x\(size)\(suffix).png"))
    }
}
