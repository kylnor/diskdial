import CoreGraphics
import Foundation

/// One thing to draw: a wedge or hub with the look it has in this frame.
struct DialItem: Equatable {
    enum Hub: Equatable {
        case none
        /// A folder's center disc.
        case disc
    }

    var segment: RingsChartLayout.Segment
    var fill: ChartPalette.RGB
    /// How far the fill has turned into the hub's own color.
    var hubBlend: Double = 0
    /// Darkening under a pressed finger.
    var shade: Double = 0
    var opacity: Double = 1
    var labelOpacity: Double = 1
    var edgeOpacity: Double
    var hub: Hub = .none
    /// What a hub says. A hub without one names its own folder.
    var readout: RingsChartLayout.CenterReadout?
    /// Size of the hub when its folder rests. Its text scales with it.
    var restingHubRadius: CGFloat?

    init(_ segment: RingsChartLayout.Segment) {
        self.segment = segment
        fill = ChartPalette.fill(for: segment)
        opacity = Self.visibility(segment.sweep, depth: segment.depth)
        edgeOpacity = segment.hasHiddenChildren ? 1 : 0
        hub = segment.depth == 0 ? .disc : .none
    }

    /// Slivers fade in as they widen, so a wedge never appears at full strength.
    static func visibility(_ sweep: Double, depth: Int) -> Double {
        guard depth > 0 else { return 1 }
        return RingsChartMotion.smoothstep(
            RingsChartLayout.itemMinAngle, RingsChartLayout.itemFullAngle, sweep
        )
    }
}

/// The single path between a folder and one of its contents.
///
/// `progress` 0 is the outer folder and 1 is the inner one. Opening runs it forward and unwinding
/// runs it backward, so the way out is the way in. The clicked wedge widens until it is the whole
/// circle, its neighbors are pushed around the dial, and the rings inside it slide into the hub.
struct DrillCamera {
    let outer: RingsChartLayout.Layout
    let inner: RingsChartLayout.Layout
    let anchor: Anchor

    struct Anchor: Equatable {
        var path: String
        var start: Double
        var sweep: Double
        var depth: Int
        /// False when the folder is too small to have its own wedge.
        var isShown: Bool

        var middle: Double { start + sweep / 2 }
    }

    /// Finds the folder's wedge, or the tail of the closest wedge around it when it has none.
    static func anchor(for path: String, in layout: RingsChartLayout.Layout) -> Anchor? {
        if let segment = layout.segments.first(where: { $0.path == path && $0.depth > 0 }) {
            return Anchor(
                path: path, start: segment.startAngle, sweep: max(segment.sweep, 1e-4),
                depth: segment.depth, isShown: true
            )
        }
        let around = layout.segments
            .filter { $0.kind == .directory && path.hasPrefix($0.path.directoryPrefix) }
            .max { $0.depth < $1.depth }
        guard let around, around.path != path else { return nil }
        let sweep = min(0.006, around.sweep / 2)
        return Anchor(
            path: path, start: around.startAngle + around.sweep - sweep, sweep: sweep,
            depth: around.depth + 1, isShown: false
        )
    }

    /// Items in drawing order.
    func items(at progress: Double) -> [DialItem] {
        let u = RingsChartMotion.clamp(progress)
        var items: [DialItem] = []
        items.reserveCapacity(outer.segments.count + inner.segments.count)
        // Names ride along at both ends and step aside while the dial turns.
        let outerLabels = 1 - RingsChartMotion.smoothstep(0, 0.16, u)
        let innerLabels = outerLabels + RingsChartMotion.smoothstep(0.78, 1, u)

        let anchorPrefix = anchor.path.directoryPrefix

        for segment in outer.segments {
            if segment.path == anchor.path { continue }
            if segment.depth > anchor.depth, segment.path.hasPrefix(anchorPrefix) { continue }
            var item = DialItem(placed(segment, depthOffset: 0, u: u, embedded: false))
            if segment.depth == 0 {
                item.segment = segment.placed(
                    startAngle: 0, sweep: 2 * .pi,
                    innerRadius: 0, outerRadius: radius(boundary: 1, u: u)
                )
                item.restingHubRadius = segment.outerRadius
                item.opacity = Double(RingsChartMotion.smoothstep(
                    5, 22, Double(item.segment.outerRadius)
                ))
            } else {
                item.opacity = DialItem(segment).opacity * Self.sliver(item.segment.sweep)
            }
            item.labelOpacity = outerLabels
            items.append(item)
        }

        for segment in inner.segments {
            let isFolder = segment.depth == 0
            var item = DialItem(placed(segment, depthOffset: anchor.depth, u: u, embedded: true))
            let outerPosition = (anchor.start + anchor.sweep * middle(segment) / (2 * .pi)) / (2 * .pi) * 200
            let outerDepth = segment.depth + anchor.depth
            let outerFill = ChartPalette.fill(position: outerPosition, depth: outerDepth, highlighted: false)
            if isFolder {
                item.hub = .none
                item.fill = outerFill
                item.hubBlend = RingsChartMotion.smoothstep(0.25, 0.92, u)
                item.opacity = anchor.isShown
                    ? DialItem.visibility(anchor.sweep, depth: 1) * (1 - u) + u
                    : RingsChartMotion.smoothstep(0, 0.1, u)
                item.labelOpacity = outerLabels
                item.edgeOpacity = 0
            } else {
                // Color follows the place on the dial, so it travels round the palette with the wedge.
                let position = outerPosition + (segment.colorPosition - outerPosition) * u
                item.fill = ChartPalette.fill(position: position, depth: outerDepth, highlighted: false)
                    .mixed(
                        with: ChartPalette.fill(position: position, depth: segment.depth, highlighted: false),
                        by: u
                    )
                // Contents too thin for the outer dial come in over the first half of the move.
                let outside = DialItem.visibility(anchor.sweep * segment.sweep / (2 * .pi), depth: outerDepth)
                let inside = DialItem(segment).opacity
                item.opacity = (outside + (inside - outside) * RingsChartMotion.smoothstep(0, 0.55, u))
                    * max(outside, Self.sliver(item.segment.sweep))
                item.labelOpacity = innerLabels
                let outerEdge = segment.depth + anchor.depth == ChartItem.maxDepth
                    && segment.kind == .directory ? 1.0 : 0.0
                item.edgeOpacity = outerEdge * (1 - RingsChartMotion.smoothstep(0, 0.4, u))
                    + (segment.hasHiddenChildren ? RingsChartMotion.smoothstep(0.6, 1, u) : 0)
            }
            items.append(item)
        }

        if let folder = inner.segments.first {
            let seated = RingsChartMotion.smoothstep(0.8, 1, u)
            if seated > 0 {
                var hub = DialItem(folder.placed(
                    startAngle: 0, sweep: 2 * .pi,
                    innerRadius: 0, outerRadius: radius(boundary: anchor.depth + 1, u: u)
                ))
                hub.opacity = seated
                hub.restingHubRadius = folder.outerRadius
                hub.labelOpacity = RingsChartMotion.smoothstep(0.86, 1, u)
                items.append(hub)
            }
        }
        return items
    }

    /// Keeps the outline of a wedge from showing once it is only a line.
    private static func sliver(_ sweep: Double) -> Double {
        RingsChartMotion.smoothstep(0, 0.012, sweep)
    }

    /// Maps an angle on the outer dial to where it is now.
    func angle(_ x: Double, u: Double) -> Double {
        let full = 2.0 * .pi
        let start = anchor.start * (1 - u)
        let sweep = anchor.sweep + (full - anchor.sweep) * u
        let end = anchor.start + anchor.sweep
        if x <= anchor.start {
            return anchor.start > 1e-9 ? x / anchor.start * start : start
        }
        if x <= end { return start + (x - anchor.start) / anchor.sweep * sweep }
        let rest = full - end
        return rest > 1e-9 ? start + sweep + (x - end) / rest * (full - start - sweep) : start + sweep
    }

    /// Distance from the center of the line between ring `boundary - 1` and ring `boundary`.
    func radius(boundary: Int, u: Double) -> CGFloat {
        let rim = outer.maxRadius
        let from = min(CGFloat(boundary) * outer.ringThickness, rim)
        let to = min(max(CGFloat(boundary - anchor.depth) * inner.ringThickness, 0), rim)
        // The wedge starts to widen a moment before it drops toward the hub.
        return from + (to - from) * CGFloat(pow(u, 1.22))
    }

    private func middle(_ segment: RingsChartLayout.Segment) -> Double {
        segment.startAngle + segment.sweep / 2
    }

    private func placed(
        _ segment: RingsChartLayout.Segment, depthOffset: Int, u: Double, embedded: Bool
    ) -> RingsChartLayout.Segment {
        var start = segment.startAngle
        var end = segment.startAngle + segment.sweep
        if embedded {
            start = anchor.start + anchor.sweep * start / (2 * .pi)
            end = anchor.start + anchor.sweep * end / (2 * .pi)
        }
        let from = angle(start, u: u)
        let to = angle(end, u: u)
        let depth = segment.depth + depthOffset
        return segment.placed(
            startAngle: from, sweep: max(to - from, 0),
            innerRadius: radius(boundary: depth, u: u), outerRadius: radius(boundary: depth + 1, u: u)
        )
    }
}
