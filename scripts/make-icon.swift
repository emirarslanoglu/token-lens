// Redraws the app icon: swift scripts/make-icon.swift Shared/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

// Render each catalog size with native vector drawing.
let root = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        let k = CGFloat(n) / 100
        context.cgContext.scaleBy(x: k, y: k)
        let tile = NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: 88, height: 88), xRadius: 20, yRadius: 20)
        let dark = NSColor(srgbRed: 0.045, green: 0.09, blue: 0.18, alpha: 1)
        let teal = NSColor(srgbRed: 0.06, green: 0.34, blue: 0.40, alpha: 1)
        NSGradient(starting: dark, ending: teal)!.draw(in: tile, angle: 65)
        NSColor(srgbRed: 0.42, green: 1, blue: 0.84, alpha: 1).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 22, y: 32, width: 46, height: 46))
        ring.lineWidth = 6
        ring.stroke()
        func line(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat, _ width: CGFloat) {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x, y: y))
            path.line(to: NSPoint(x: u, y: v))
            path.lineCapStyle = .round
            path.lineWidth = width
            path.stroke()
        }
        line(62, 38, 77, 23, 8)
        NSColor.white.setStroke()
        line(36, 49, 36, 54, 4.8)
        line(45, 49, 45, 64, 4.8)
        line(54, 49, 54, 59, 4.8)
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(filename))
    }
}
