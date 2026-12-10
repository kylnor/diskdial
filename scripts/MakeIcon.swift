import AppKit
import Foundation

let directory = CommandLine.arguments[1]
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: 1024, height: 1024).fill()
let tile = NSBezierPath(roundedRect: NSRect(x: 48, y: 48, width: 928, height: 928), xRadius: 208, yRadius: 208)
NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.53, blue: 0.58, alpha: 1),
           ending: NSColor(srgbRed: 0.04, green: 0.29, blue: 0.40, alpha: 1))!.draw(in: tile, angle: -65)
let center = NSPoint(x: 512, y: 512)
for (radius, width, start, end, alpha) in [(286.0, 72.0, 38.0, 326.0, 0.96), (183.0, 65.0, 38.0, 300.0, 0.75), (90.0, 56.0, 38.0, 270.0, 0.52)] {
    let path = NSBezierPath()
    path.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: end)
    path.lineWidth = width
    path.lineCapStyle = .round
    NSColor(srgbRed: 0.92, green: 0.99, blue: 1.0, alpha: alpha).setStroke()
    path.stroke()
}
image.unlockFocus()
for side in [16, 32, 64, 128, 256, 512, 1024] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: directory + "/icon_\(side).png"))
}
