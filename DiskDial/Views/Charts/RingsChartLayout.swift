import CoreGraphics
import Foundation

enum RingsChartLayout {
    static let itemMinAngle = 0.03
    static let continuedEdgeWidth: CGFloat = 2.5
    static let continuedEdgeGap: CGFloat = 3.5
    static let borderWidth: CGFloat = 0.85
    static let padding: CGFloat = 24
    static let topIndexAngle: Double = 1.5 * .pi

    struct Segment: Equatable {
        let path: String
        let name: String
        let size: Int64
        let kind: ChartItem.Kind
        let depth: Int
        let fractionOfRoot: Double
        let hasHiddenChildren: Bool
        let startAngle: Double
        let sweep: Double
        let innerRadius: CGFloat
        let outerRadius: CGFloat
        let colorPosition: Double
    }

    struct Layout: Equatable {
        let center: CGPoint
        let ringThickness: CGFloat
        let maxRadius: CGFloat
        let freeBytes: Int64?
        let segments: [Segment]

        func segment(at point: CGPoint, rotation: Double = 0) -> Segment? {
            let dx = point.x - center.x
            let dy = point.y - center.y
            let radius = (dx * dx + dy * dy).squareRoot()
            guard let root = segments.first else { return nil }
            if radius <= root.outerRadius { return root }
            let rawAngle = atan2(dy, dx)
            let angle = RingsChartLayout.normalizedAngle(rawAngle - rotation)
            return segments.first { segment in
                segment.depth > 0
                    && radius > segment.innerRadius && radius <= segment.outerRadius
                    && angle >= segment.startAngle
                    && angle < segment.startAngle + segment.sweep
            }
        }

        /// Returns the depth-1 wedge currently aligned beneath the 12 o'clock index pointer.
        func topSegment(forRotation rotation: Double) -> Segment? {
            let unrotatedTop = RingsChartLayout.normalizedAngle(RingsChartLayout.topIndexAngle - rotation)
            return segments.first { segment in
                segment.depth == 1
                    && unrotatedTop >= segment.startAngle
                    && unrotatedTop < segment.startAngle + segment.sweep
            }
        }
    }

    static func normalizedAngle(_ angle: Double) -> Double {
        let twoPi = 2.0 * .pi
        let mod = angle.truncatingRemainder(dividingBy: twoPi)
        return mod < 0 ? mod + twoPi : mod
    }

    static func layout(root: ChartItem, in size: CGSize, freeBytes: Int64? = nil) -> Layout {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let maxRadius = max(min(size.width, size.height) / 2 - padding, 1)
        func visibleDepth(_ item: ChartItem) -> Int {
            max(item.depth, item.children.map(visibleDepth).max() ?? item.depth)
        }
        let thickness = maxRadius / CGFloat(max(visibleDepth(root), 1) + 1)

        let free = max(freeBytes ?? 0, 0)
        let total = Double(root.size) + Double(free)
        let usedSweep = free > 0 && total > 0
            ? 2 * .pi * Double(root.size) / total
            : 2 * .pi

        var segments: [Segment] = []
        appendSegments(
            of: root, startAngle: 0, sweep: usedSweep,
            thickness: thickness, into: &segments
        )
        if free > 0 {
            segments.append(Segment(
                path: FreeSpaceInfo.sentinelPath, name: FreeSpaceInfo.name,
                size: free, kind: .synthetic, depth: 1,
                fractionOfRoot: Double(free) / total,
                hasHiddenChildren: false,
                startAngle: usedSweep, sweep: 2 * .pi - usedSweep,
                innerRadius: thickness, outerRadius: thickness * 2,
                colorPosition: 0
            ))
        }
        return Layout(
            center: center, ringThickness: thickness, maxRadius: maxRadius,
            freeBytes: free > 0 ? free : nil, segments: segments
        )
    }

    private static func appendSegments(
        of item: ChartItem,
        startAngle: Double,
        sweep: Double,
        thickness: CGFloat,
        into segments: inout [Segment]
    ) {
        guard item.depth == 0 || sweep >= itemMinAngle else { return }

        let innerRadius = CGFloat(item.depth) * thickness
        segments.append(Segment(
            path: item.path, name: item.name, size: item.size,
            kind: item.kind, depth: item.depth,
            fractionOfRoot: item.fractionOfRoot,
            hasHiddenChildren: item.hasHiddenChildren,
            startAngle: startAngle, sweep: sweep,
            innerRadius: innerRadius, outerRadius: innerRadius + thickness,
            colorPosition: (startAngle + sweep / 2) / (2 * .pi) * 200
        ))

        for child in item.children {
            appendSegments(
                of: child,
                startAngle: startAngle + sweep * child.relStart / 100,
                sweep: sweep * child.relSize / 100,
                thickness: thickness,
                into: &segments
            )
        }
    }
}
