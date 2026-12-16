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
    /// Number of rings from the hub to the rim.
    private var rings: DialSpring
    private var bytes: DialSpring

    init(root item: ChartItem, freeBytes: Int64? = nil, isLive: Bool = false) {
        root = Node(item)
        self.freeBytes = freeBytes
        self.isLive = isLive
        used = DialSpring(Self.usedFraction(item, freeBytes: freeBytes))
        rings = DialSpring(Self.ringCount(item))
        bytes = DialSpring(Double(item.size))
    }

    private static func usedFraction(_ item: ChartItem, freeBytes: Int64?) -> Double {
        let free = Double(max(freeBytes ?? 0, 0))
        let total = Double(item.size) + free
        return free > 0 && total > 0 ? Double(item.size) / total : 1
    }

    private static func ringCount(_ item: ChartItem) -> Double {
        Double(max(RingsChartLayout.visibleDepth(item), 1) + 1)
    }

    mutating func retarget(_ item: ChartItem, freeBytes: Int64?, isLive: Bool, snapsNew: Bool = false) {
        root.merge(item, keepsOrder: isLive, snapsNew: snapsNew)
        self.freeBytes = freeBytes
        self.isLive = isLive
        used.target = Self.usedFraction(item, freeBytes: freeBytes)
        rings.target = Self.ringCount(item)
        bytes.target = Double(item.size)
        isMoving = true
    }

    mutating func advance(dt: Double) {
        guard isMoving, dt > 0 else { return }
        let step = DialSpring.Step(omega: isLive ? Self.liveOmega : Self.settledOmega, dt: dt)
        var moving = root.advance(step)
        used.advance(step)
        rings.advance(step)
        bytes.advance(step)
        if !used.settle(within: 0.00005) { moving = true }
        if !rings.settle(within: 0.0005) { moving = true }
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
        let ringCount = settled ? rings.target : max(rings.value, 1)
        let thickness = maxRadius / CGFloat(ringCount)
        let usedSweep = 2 * .pi * min(max(settled ? used.target : used.value, 0), 1)
        let hubBytes = settled ? root.size : Int64(max(bytes.value, 0))

        var segments: [RingsChartLayout.Segment] = []
        segments.reserveCapacity(256)
        Self.emit(
            root, size: hubBytes, depth: 0, start: 0, sweep: usedSweep,
            thickness: thickness, settled: settled, into: &segments
        )
        let free = max(freeBytes ?? 0, 0)
        if free > 0 {
            segments.append(RingsChartLayout.Segment(
                path: FreeSpaceInfo.sentinelPath, name: FreeSpaceInfo.name,
                size: free, kind: .synthetic, depth: 1,
                fractionOfRoot: Double(free) / (Double(root.size) + Double(free)),
                hasHiddenChildren: false,
                startAngle: usedSweep, sweep: 2 * .pi - usedSweep,
                innerRadius: thickness, outerRadius: thickness * 2,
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
        thickness: CGFloat, settled: Bool, into segments: inout [RingsChartLayout.Segment]
    ) {
        guard depth == 0 || sweep >= RingsChartLayout.itemMinAngle else { return }
        let inner = CGFloat(depth) * thickness
        segments.append(RingsChartLayout.Segment(
            path: node.path, name: node.name, size: size, kind: node.kind, depth: depth,
            fractionOfRoot: node.fractionOfRoot, hasHiddenChildren: node.hasHiddenChildren,
            startAngle: start, sweep: sweep,
            innerRadius: inner, outerRadius: inner + thickness,
            colorPosition: (start + sweep / 2) / (2 * .pi) * 200
        ))
        func share(_ child: Node) -> Double {
            max(settled ? child.share.target : child.share.value, 0)
        }
        let total = node.children.reduce(0) { $0 + share($1) }
        let unit = sweep / max(total, 100)
        var cursor = 0.0
        for child in node.children {
            let width = share(child)
            let shift = settled ? 0 : child.shift.value
            emit(
                child, size: child.size, depth: depth + 1,
                start: start + (cursor + shift) * unit, sweep: width * unit,
                thickness: thickness, settled: settled, into: &segments
            )
            cursor += width
        }
    }
}
