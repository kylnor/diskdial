import CoreGraphics
import Foundation

/// The dial as it is shown right now, which chases the newest scan result instead of jumping to it.
///
/// Every wedge keeps its share and its speed between snapshots, so a new snapshot bends the motion
/// already under way. Wedges keep their places while a scan runs and sort by size once, at the end.
struct LiveDial: Sendable {
    /// Chase rate while a scan feeds new sizes about three times a second.
    static let liveOmega = 3.4
    /// Chase rate for the last sort and for changes outside a scan.
    static let settledOmega = 5.6

    struct Node: Sendable {
        var name: String
        var path: String
        var size: Int64
        var kind: ChartItem.Kind
        var fractionOfRoot: Double
        var hasHiddenChildren: Bool
        var childCount: Int
        /// Percent of the parent wedge.
        var share: DialSpring
        /// Offset from the tiled position, in percent of the parent wedge. Only the final sort uses it.
        var shift: DialSpring
        var isLeaving = false
        var children: [Node]

        init(_ item: ChartItem, share: Double? = nil) {
            name = item.name
            path = item.path
            size = item.size
            kind = item.kind
            fractionOfRoot = item.fractionOfRoot
            hasHiddenChildren = item.hasHiddenChildren
            childCount = item.childCount
            self.share = DialSpring(share ?? item.relSize, target: item.relSize)
            shift = DialSpring(0)
            children = item.children.map { Node($0) }
        }

        fileprivate mutating func merge(_ item: ChartItem, keepsOrder: Bool, snapsNew: Bool) {
            name = item.name
            size = item.size
            kind = item.kind
            fractionOfRoot = item.fractionOfRoot
            hasHiddenChildren = item.hasHiddenChildren
            childCount = item.childCount
            share.target = item.relSize
            isLeaving = false

            var starts: [String: Double] = [:]
            var known: [String: Node] = [:]
            var cursor = 0.0
            for child in children {
                starts[child.path] = cursor + child.shift.value
                known[child.path] = child
                cursor += max(child.share.value, 0)
            }
            let wanted = Dictionary(item.children.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            func merged(_ child: ChartItem) -> Node {
                guard var node = known[child.path] else {
                    return Node(child, share: snapsNew ? nil : 0)
                }
                node.merge(child, keepsOrder: keepsOrder, snapsNew: snapsNew)
                return node
            }
            func retired(_ node: Node) -> Node {
                var node = node
                node.isLeaving = true
                node.share.target = 0
                return node
            }

            if keepsOrder {
                children = children.map { child in
                    wanted[child.path].map(merged) ?? retired(child)
                } + item.children.filter { known[$0.path] == nil }.map(merged)
            } else {
                children = item.children.map(merged)
                    + children.filter { wanted[$0.path] == nil }.map(retired)
                var next = 0.0
                for index in children.indices {
                    if let start = starts[children[index].path] {
                        children[index].shift.value = start - next
                    }
                    children[index].shift.target = 0
                    next += max(children[index].share.value, 0)
                }
            }
        }

        /// Returns true while anything in this branch still moves.
        fileprivate mutating func advance(_ step: DialSpring.Step) -> Bool {
            share.advance(step)
            shift.advance(step)
            var moving = !share.settle(within: 0.004)
            if !shift.settle(within: 0.004) { moving = true }
            var dropped = false
            for index in children.indices {
                if children[index].advance(step) { moving = true }
                if children[index].isLeaving, children[index].share.value <= 0.004 { dropped = true }
            }
            if dropped {
                children.removeAll { $0.isLeaving && $0.share.value <= 0.004 }
            }
            return moving
        }

        fileprivate func find(_ path: String) -> Node? {
            if self.path == path { return self }
            for child in children {
                if let found = child.find(path) { return found }
            }
            return nil
        }

        fileprivate mutating func replaceChildren(at path: String, with contents: [Node]) -> Bool {
            if self.path == path {
                children = contents
                return true
            }
            for index in children.indices
            where children[index].replaceChildren(at: path, with: contents) {
                return true
            }
            return false
        }
    }

    private(set) var root: Node
    private(set) var freeBytes: Int64?
    private(set) var isLive: Bool
    private(set) var isMoving = false
    /// Part of the circle taken by the folder. The rest is free space.
    private var used: DialSpring
    private var bytes: DialSpring
    /// Names on the gray wedges wait until a scan stops moving them.
    private var smallNames: DialSpring

    init(root item: ChartItem, freeBytes: Int64? = nil, isLive: Bool = false) {
        root = Node(item)
        self.freeBytes = freeBytes
        self.isLive = isLive
        used = DialSpring(Self.usedFraction(item, freeBytes: freeBytes))
        bytes = DialSpring(Double(item.size))
        smallNames = DialSpring(isLive ? 0 : 1)
    }

    private static func usedFraction(_ item: ChartItem, freeBytes: Int64?) -> Double {
        let free = Double(max(freeBytes ?? 0, 0))
        let total = Double(item.size) + free
        return free > 0 && total > 0 ? Double(item.size) / total : 1
    }

    mutating func retarget(_ item: ChartItem, freeBytes: Int64?, isLive: Bool, snapsNew: Bool = false) {
        root.merge(item, keepsOrder: isLive, snapsNew: snapsNew)
        self.freeBytes = freeBytes
        self.isLive = isLive
        used.target = Self.usedFraction(item, freeBytes: freeBytes)
        bytes.target = Double(item.size)
        smallNames.target = isLive ? 0 : 1
        isMoving = true
    }

    mutating func advance(dt: Double) {
        guard isMoving, dt > 0 else { return }
        let step = DialSpring.Step(omega: isLive ? Self.liveOmega : Self.settledOmega, dt: dt)
        var moving = root.advance(step)
        used.advance(step)
        bytes.advance(step)
        smallNames.advance(step)
        if !smallNames.settle(within: 0.004) { moving = true }
        if !used.settle(within: 0.00005) { moving = true }
        if !bytes.settle(within: max(bytes.target * 0.0002, 1)) { moving = true }
        isMoving = moving
    }

    /// The dial for a folder inside this one, with its wedges exactly as they are shown here.
    func opening(_ item: ChartItem, freeBytes: Int64?, isLive: Bool) -> LiveDial {
        var dial = LiveDial(root: item, freeBytes: freeBytes, isLive: isLive)
        if let shown = root.find(item.path) {
            dial.root.children = shown.children
            dial.retarget(item, freeBytes: freeBytes, isLive: isLive, snapsNew: true)
        }
        return dial
    }

    /// The dial for a folder around this one, with this dial's wedges in their place inside it.
    func closing(into item: ChartItem, freeBytes: Int64?, isLive: Bool) -> LiveDial {
        var dial = LiveDial(root: item, freeBytes: freeBytes, isLive: isLive)
        if dial.root.replaceChildren(at: root.path, with: root.children) {
            dial.retarget(item, freeBytes: freeBytes, isLive: isLive, snapsNew: true)
        }
        return dial
    }

    func contains(_ path: String) -> Bool {
        root.find(path) != nil
    }

    /// Where the wedges are now, or where they come to rest when `settled` is true.
    func layout(in size: CGSize, settled: Bool = false) -> RingsChartLayout.Layout {
        let maxRadius = RingsChartLayout.maxRadius(in: size)
        let thickness = RingsChartLayout.ringThickness(maxRadius: maxRadius)
        let usedSweep = 2 * .pi * min(max(settled ? used.target : used.value, 0), 1)
        let hubBytes = settled ? root.size : Int64(max(bytes.value, 0))

        var segments: [RingsChartLayout.Segment] = []
        segments.reserveCapacity(256)
        Self.emit(
            root, size: hubBytes, depth: 0, start: 0, sweep: usedSweep,
            thickness: thickness, settled: settled,
            smallNames: RingsChartMotion.clamp(settled ? smallNames.target : smallNames.value),
            into: &segments
        )
        let free = max(freeBytes ?? 0, 0)
        if free > 0 {
            let firstRing = RingsChartLayout.radii(depth: 1, thickness: thickness)
            segments.append(RingsChartLayout.Segment(
                path: FreeSpaceInfo.sentinelPath, name: FreeSpaceInfo.name,
                size: free, kind: .synthetic, depth: 1,
                fractionOfRoot: Double(free) / (Double(root.size) + Double(free)),
                hasHiddenChildren: false,
                startAngle: usedSweep, sweep: 2 * .pi - usedSweep,
                innerRadius: firstRing.inner, outerRadius: firstRing.outer,
                colorPosition: 0
            ))
        }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        if settled {
            return RingsChartLayout.assemble(
                segments: segments, rootSize: root.size, freeBytes: free > 0 ? free : nil,
                center: center, thickness: thickness, maxRadius: maxRadius
            )
        }
        return RingsChartLayout.Layout(
            center: center, ringThickness: thickness, maxRadius: maxRadius,
            freeBytes: free > 0 ? free : nil, segments: segments,
            seamDetents: [], rotationalInertia: 1
        )
    }

    private static func emit(
        _ node: Node, size: Int64, depth: Int, start: Double, sweep: Double,
        thickness: CGFloat, settled: Bool, smallNames: Double,
        into segments: inout [RingsChartLayout.Segment]
    ) {
        guard depth == 0 || sweep >= RingsChartLayout.itemMinAngle else { return }
        let disc = RingsChartLayout.radii(depth: depth, thickness: thickness)
        segments.append(RingsChartLayout.Segment(
            path: node.path, name: node.name, size: size, kind: node.kind, depth: depth,
            fractionOfRoot: node.fractionOfRoot, hasHiddenChildren: node.hasHiddenChildren,
            startAngle: start, sweep: sweep,
            innerRadius: disc.inner, outerRadius: disc.outer,
            colorPosition: (start + sweep / 2) / (2 * .pi) * 200
        ))
        func share(_ child: Node) -> Double {
            max(settled ? child.share.target : child.share.value, 0)
        }
        let total = node.children.reduce(0) { $0 + share($1) }
        let unit = sweep / max(total, 100)
        if depth < ChartItem.maxDepth, node.kind != .file, node.childCount > 0 || !node.children.isEmpty {
            // Everything too thin to draw shares one gray wedge. It lies under the others, so a wedge
            // that gets too thin fades into it, and only the open part of it counts as shown.
            var cursor = 0.0
            var from = Double.infinity
            var loose = 0.0
            var count = node.childCount
            var rest = node.size
            for child in node.children {
                let width = share(child)
                let visible = DialItem.visibility(width * unit, depth: depth + 1)
                if width * unit >= RingsChartLayout.itemMinAngle, !child.isLeaving {
                    count -= 1
                    rest -= child.size
                }
                if visible < 1, width > 0 {
                    from = min(from, cursor + (settled ? 0 : child.shift.value))
                    loose += width * (1 - visible)
                }
                cursor += width
            }
            let end = max(total, 100)
            loose += end - cursor
            from = min(max(min(from, cursor), 0), end)
            if loose * unit >= RingsChartLayout.smallItemsMinAngle {
                let ring = RingsChartLayout.radii(depth: depth + 1, thickness: thickness)
                let first = start + from * unit
                let span = (end - from) * unit
                let opacity = RingsChartMotion.smoothstep(
                    RingsChartLayout.smallItemsMinAngle, RingsChartLayout.smallItemsFullAngle, loose * unit
                )
                let open = loose / max(end - from, loose)
                segments.append(RingsChartLayout.Segment(
                    path: SmallItemsInfo.path(in: node.path), name: SmallItemsInfo.name,
                    size: max(rest, 0), kind: .synthetic, depth: depth + 1,
                    fractionOfRoot: node.fractionOfRoot * Double(max(rest, 0)) / Double(max(node.size, 1)),
                    hasHiddenChildren: false,
                    startAngle: first, sweep: span,
                    innerRadius: ring.inner, outerRadius: ring.outer,
                    colorPosition: (first + span / 2) / (2 * .pi) * 200,
                    smallItems: RingsChartLayout.SmallItems(
                        owner: node.path, count: max(count, 0),
                        opacity: opacity * DialItem.visibility(sweep, depth: depth),
                        nameOpacity: smallNames * RingsChartMotion.smoothstep(0.6, 0.9, open)
                    )
                ))
            }
        }
        var cursor = 0.0
        for child in node.children {
            let width = share(child)
            let shift = settled ? 0 : child.shift.value
            emit(
                child, size: child.size, depth: depth + 1,
                start: start + (cursor + shift) * unit, sweep: width * unit,
                thickness: thickness, settled: settled, smallNames: smallNames, into: &segments
            )
            cursor += width
        }
    }
}
