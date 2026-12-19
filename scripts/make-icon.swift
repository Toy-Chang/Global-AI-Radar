// Renders the 1024px app icon with AppKit (no design tools needed).
// Usage: swift scripts/make-icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let shape = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.addPath(shape); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [CGColor(red: 0.05, green: 0.10, blue: 0.22, alpha: 1), CGColor(red: 0.04, green: 0.32, blue: 0.45, alpha: 1)] as CFArray,
                      locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])

let c = CGPoint(x: size / 2, y: size / 2)
ctx.setLineWidth(14)
for (i, r) in [110.0, 210.0, 310.0].enumerated() {
    ctx.setStrokeColor(CGColor(red: 0.45, green: 0.95, blue: 0.85, alpha: 0.55 - Double(i) * 0.12))
    ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}
// Sweep
ctx.saveGState()
ctx.move(to: c)
ctx.addArc(center: c, radius: 330, startAngle: .pi * 0.22, endAngle: .pi * 0.48, clockwise: false)
ctx.closePath()
ctx.setFillColor(CGColor(red: 0.45, green: 0.95, blue: 0.85, alpha: 0.35))
ctx.fillPath()
ctx.restoreGState()
ctx.setStrokeColor(CGColor(red: 0.6, green: 1, blue: 0.9, alpha: 0.95))
ctx.setLineWidth(18); ctx.setLineCap(.round)
ctx.move(to: c); ctx.addLine(to: CGPoint(x: c.x + 330 * cos(.pi * 0.48), y: c.y + 330 * sin(.pi * 0.48))); ctx.strokePath()
// Blips
for (x, y, r) in [(c.x + 150, c.y + 190, 26.0), (c.x - 230, c.y + 90, 20.0), (c.x + 60, c.y - 250, 22.0), (c.x + 245, c.y - 70, 16.0)] {
    ctx.setFillColor(CGColor(red: 1, green: 0.78, blue: 0.3, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
}
ctx.setFillColor(CGColor(red: 0.6, green: 1, blue: 0.9, alpha: 1))
ctx.fillEllipse(in: CGRect(x: c.x - 22, y: c.y - 22, width: 44, height: 44))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
