import AppKit
import SwiftUI

enum ChartPalette {
    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double

        var color: Color { Color(red: red, green: green, blue: blue) }

        var relativeLuminance: Double {
            func linear(_ c: Double) -> Double {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func mixed(with other: RGB, by amount: Double) -> RGB {
            RGB(
                red: red + (other.red - red) * amount,
                green: green + (other.green - green) * amount,
                blue: blue + (other.blue - blue) * amount
            )
        }

        func shaded(by amount: Double) -> RGB {
            RGB(red: red * (1 - amount), green: green * (1 - amount), blue: blue * (1 - amount))
        }

        var prefersDarkLabel: Bool {
            let l = relativeLuminance
            return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05)
        }
    }

    static let hues: [RGB] = [
        RGB(red: 0x29 / 255.0, green: 0x9E / 255.0, blue: 0xBC / 255.0),
        RGB(red: 0x48 / 255.0, green: 0x7D / 255.0, blue: 0xD1 / 255.0),
        RGB(red: 0x9A / 255.0, green: 0x6A / 255.0, blue: 0xAD / 255.0),
        RGB(red: 0xD6 / 255.0, green: 0x8B / 255.0, blue: 0x38 / 255.0),
        RGB(red: 0x5B / 255.0, green: 0xA5 / 255.0, blue: 0x86 / 255.0),
        RGB(red: 0xCC / 255.0, green: 0x6B / 255.0, blue: 0x82 / 255.0),
    ]

    static let level = RGB(red: 0xD3 / 255.0, green: 0xD6 / 255.0, blue: 0xD1 / 255.0)
    static let levelHighlighted = RGB(red: 0xE0 / 255.0, green: 0xE2 / 255.0, blue: 0xDD / 255.0)
    static let freeSpace = RGB(red: 0x5A / 255.0, green: 0x5E / 255.0, blue: 0x62 / 255.0)
    static let freeSpaceHighlighted = RGB(red: 0x7A / 255.0, green: 0x7E / 255.0, blue: 0x82 / 255.0)

    static let smallItems = RGB(red: 0x8C / 255.0, green: 0x90 / 255.0, blue: 0x92 / 255.0)
    static let smallItemsHighlighted = RGB(red: 0xB2 / 255.0, green: 0xB6 / 255.0, blue: 0xB8 / 255.0)

    static func centerColor(highlighted: Bool) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = highlighted ? levelHighlighted : level
            return dark
                ? NSColor(white: highlighted ? 0.34 : 0.27, alpha: 1)
                : NSColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
    }

    static func fill(for segment: RingsChartLayout.Segment, highlighted: Bool = false) -> RGB {
        if segment.path == FreeSpaceInfo.sentinelPath {
            return highlighted ? freeSpaceHighlighted : freeSpace
        }
        if segment.smallItems != nil {
            return (highlighted ? smallItemsHighlighted : smallItems).shaded(by: depthShade(segment.depth))
        }
        return fill(position: segment.colorPosition, depth: segment.depth, highlighted: highlighted)
    }

    private static let bandWidth = 100.0 / 3.0

    /// Rings get darker toward the rim.
    private static func depthShade(_ depth: Int) -> Double { Double(depth - 1) * 0.06 }

    static func fill(position: Double, depth: Int, highlighted: Bool) -> RGB {
        guard depth > 0 else { return highlighted ? levelHighlighted : level }

        let clamped = position.isFinite ? min(max(position, 0), 199.999) : 0
        let band = Int(clamped / bandWidth)
        let t = (clamped - Double(band) * bandWidth) / bandWidth
        let from = hues[band % hues.count]
        let to = hues[(band + 1) % hues.count]
        var rgb = RGB(
            red: from.red + (to.red - from.red) * t,
            green: from.green + (to.green - from.green) * t,
            blue: from.blue + (to.blue - from.blue) * t
        )

        let intensity = 1.0 - depthShade(depth)
        rgb.red *= intensity
        rgb.green *= intensity
        rgb.blue *= intensity

        if highlighted {
            let peak = max(rgb.red, max(rgb.green, rgb.blue))
            if peak > 0 {
                rgb.red /= peak
                rgb.green /= peak
                rgb.blue /= peak
            }
        }
        return rgb
    }
}
