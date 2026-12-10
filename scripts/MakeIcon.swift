import AppKit
import Foundation

let directory = CommandLine.arguments[1]
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()

NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: 1024, height: 1024).fill()

// Dark machined anodized squircle tile
let tileRect = NSRect(x: 64, y: 64, width: 896, height: 896)
let tile = NSBezierPath(roundedRect: tileRect, xRadius: 202, yRadius: 202)
NSGradient(
    starting: NSColor(srgbRed: 0.18, green: 0.19, blue: 0.22, alpha: 1),
    ending: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
)!.draw(in: tile, angle: -90)

NSColor(white: 1.0, alpha: 0.11).setStroke()
tile.lineWidth = 4
tile.stroke()

let center = NSPoint(x: 512, y: 512)

// Precision outer bezel ring and 60 machined degree ticks
let bezel = NSBezierPath(ovalIn: NSRect(x: 512 - 348, y: 512 - 348, width: 696, height: 696))
NSColor(white: 1.0, alpha: 0.14).setStroke()
bezel.lineWidth = 4
bezel.stroke()

for i in 0..<60 {
    let angle = Double(i) * (2.0 * .pi / 60.0) + (.pi / 2.0)
    let isCardinal = i % 15 == 0
    let isMajor = i % 5 == 0
    let outerR: CGFloat = 342
    let innerR: CGFloat = isCardinal ? 314 : (isMajor ? 322 : 330)
    let tick = NSBezierPath()
    tick.move(to: NSPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR))
    tick.line(to: NSPoint(x: center.x + cos(angle) * outerR, y: center.y + sin(angle) * outerR))
    tick.lineCapStyle = .round
    if i == 0 {
        // 12 o'clock vermilion precision index marker
        NSColor(srgbRed: 0.90, green: 0.28, blue: 0.18, alpha: 1.0).setStroke()
        tick.lineWidth = 14
    } else {
        NSColor(white: 1.0, alpha: isCardinal ? 0.55 : (isMajor ? 0.30 : 0.14)).setStroke()
        tick.lineWidth = isCardinal ? 8 : (isMajor ? 5 : 3)
    }
    tick.stroke()
}

// Chromatic sunburst dial wedges (clockwise from 12 o'clock)
let arcs: [(Double, Double, NSColor)] = [
    (86, 12, NSColor(srgbRed: 0.18, green: 0.67, blue: 0.78, alpha: 1)),     // cyan
    (6, -64, NSColor(srgbRed: 0.31, green: 0.53, blue: 0.85, alpha: 1)),     // blue
    (-70, -148, NSColor(srgbRed: 0.87, green: 0.57, blue: 0.24, alpha: 1)),  // amber
    (-154, -220, NSColor(srgbRed: 0.38, green: 0.68, blue: 0.55, alpha: 1)), // green
    (-226, -268, NSColor(srgbRed: 0.83, green: 0.44, blue: 0.53, alpha: 1)), // rose
]
for (startDeg, endDeg, color) in arcs {
    let path = NSBezierPath()
    path.appendArc(withCenter: center, radius: 222, startAngle: CGFloat(startDeg), endAngle: CGFloat(endDeg), clockwise: true)
    path.lineWidth = 112
    path.lineCapStyle = .butt
    color.setStroke()
    path.stroke()
}

// Recessed machined center hub
let hubRect = NSRect(x: 512 - 126, y: 512 - 126, width: 252, height: 252)
let hub = NSBezierPath(ovalIn: hubRect)
NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1).setFill()
hub.fill()
NSColor(white: 1.0, alpha: 0.22).setStroke()
hub.lineWidth = 6
hub.stroke()

// Center dial spindle
let spindle = NSBezierPath(ovalIn: NSRect(x: 512 - 44, y: 512 - 44, width: 88, height: 88))
NSColor(srgbRed: 0.95, green: 0.95, blue: 0.94, alpha: 0.94).setFill()
spindle.fill()
let pin = NSBezierPath(ovalIn: NSRect(x: 512 - 16, y: 512 - 16, width: 32, height: 32))
NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1).setFill()
pin.fill()

image.unlockFocus()

for side in [16, 32, 64, 128, 256, 512, 1024] {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: directory + "/icon_\(side).png"))
}
