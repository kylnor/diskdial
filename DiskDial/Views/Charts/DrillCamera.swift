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
    /// Darkening under a pressed finger.
    var shade: Double = 0
    var opacity: Double = 1
    var labelOpacity: Double = 1
    var edgeOpacity: Double
    var hub: Hub = .none
    /// What a hub says. A hub without one names its own folder.
    var readout: RingsChartLayout.CenterReadout?

    init(_ segment: RingsChartLayout.Segment) {
        self.segment = segment
        fill = ChartPalette.fill(for: segment)
        opacity = segment.smallItems?.opacity ?? Self.visibility(segment.sweep, depth: segment.depth)
        labelOpacity = segment.smallItems?.nameOpacity ?? 1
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
/// runs it backward, so the way out is the way in. The hub and every ring keep their exact size and
/// place. Only angles move: the clicked wedge widens until it is the whole circle, its neighbors are
/// pushed around the dial, and in each ring a folder splits into its contents. Going back they close
/// up into the folder again.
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
        // Names step aside while the dial turns.
        let outerLabels = 1 - RingsChartMotion.smoothstep(0, 0.16, u)
        let innerLabels = RingsChartMotion.smoothstep(0.78, 1, u)
        // The contents are solid before the folder around them lets go, so no ring ever goes thin.
        let contents = RingsChartMotion.smoothstep(0.06, 0.6, u)
        let container = 1 - RingsChartMotion.smoothstep(0.6, 0.94, u)

        // The hub is one disc the whole way. Only what it says changes, while it says nothing.
        if let hub = (u < 0.5 ? outer : inner).segments.first {
            var item = DialItem(hub.placed(
                startAngle: 0, sweep: 2 * .pi, innerRadius: 0, outerRadius: hub.outerRadius
            ))
            item.labelOpacity = u < 0.5
                ? 1 - RingsChartMotion.smoothstep(0, 0.4, u) : RingsChartMotion.smoothstep(0.6, 1, u)
            items.append(item)
        }

        let anchorPrefix = anchor.path.directoryPrefix
        for segment in outer.segments where segment.depth > 0 {
            let isInside = segment.path == anchor.path || segment.path.hasPrefix(anchorPrefix)
            let isAround = !isInside && anchor.path.hasPrefix(segment.path.directoryPrefix)
            var item = DialItem(swept(segment, from: segment.startAngle, sweep: segment.sweep, u: u))
            item.opacity = DialItem(segment).opacity * Self.sliver(item.segment.sweep)
                * (isInside || isAround ? container : 1)
            if !isInside, segment.smallItems != nil {
                // A folder that lies over this gray wedge, or is part of it, takes it along.
                item.opacity *= 1 - (1 - container) * overlap(segment)
            }
            item.labelOpacity *= outerLabels
            item.edgeOpacity *= 1 - RingsChartMotion.smoothstep(0, 0.4, u)
            items.append(item)
        }

        guard contents > 0 else { return items }
        for segment in inner.segments where segment.depth > 0 {
            let start = anchor.start + anchor.sweep * segment.startAngle / (2 * .pi)
            let sweep = anchor.sweep * segment.sweep / (2 * .pi)
            var item = DialItem(swept(segment, from: start, sweep: sweep, u: u))
            if segment.kind != .synthetic {
                // Color follows the place on the dial, so it travels round the palette with the wedge.
                let position = (start + sweep / 2) / (2 * .pi) * 200
                item.fill = ChartPalette.fill(
                    position: position + (segment.colorPosition - position) * u,
                    depth: segment.depth, highlighted: false
                )
            }
            item.opacity = DialItem(segment).opacity * Self.sliver(item.segment.sweep) * contents
            item.labelOpacity *= innerLabels
            item.edgeOpacity *= RingsChartMotion.smoothstep(0.6, 1, u)
            items.append(item)
        }
        return items
    }

    /// How much of the folder lies within `segment`, from 0 to 1.
    private func overlap(_ segment: RingsChartLayout.Segment) -> Double {
        let from = max(segment.startAngle, anchor.start)
        let to = min(segment.startAngle + segment.sweep, anchor.start + anchor.sweep)
        return RingsChartMotion.clamp((to - from) / max(anchor.sweep, 1e-9))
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

    /// Turns a wedge to where it is now. It never leaves its ring.
    private func swept(
        _ segment: RingsChartLayout.Segment, from start: Double, sweep: Double, u: Double
    ) -> RingsChartLayout.Segment {
        let from = angle(start, u: u)
        return segment.placed(
            startAngle: from, sweep: max(angle(start + sweep, u: u) - from, 0),
            innerRadius: segment.innerRadius, outerRadius: segment.outerRadius
        )
    }
}
