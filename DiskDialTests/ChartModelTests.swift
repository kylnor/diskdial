import CoreGraphics
import Foundation
import Testing
@testable import DiskDial

@Suite("Chart model and layouts")
struct ChartModelTests {
    private func makeTree() -> FileTree {
        var tree = FileTree(rootName: "/Volumes/T")
        let big = tree.addNode(name: "big", parent: FileTree.rootID, size: 0, isDirectory: true)
        tree.addNode(name: "a.bin", parent: big, size: 400, isDirectory: false)
        tree.addNode(name: "b.bin", parent: big, size: 200, isDirectory: false)
        let small = tree.addNode(name: "small", parent: FileTree.rootID, size: 0, isDirectory: true)
        tree.addNode(name: "c.bin", parent: small, size: 300, isDirectory: false)
        tree.addNode(name: "file.dat", parent: FileTree.rootID, size: 100, isDirectory: false)
        tree.rollUpDirectorySizes()
        return tree
    }

    @Test("builds proportional rel sizes, largest first")
    func chartTreeProportions() {
        let tree = makeTree()
        let root = ChartItem.build(
            from: tree, at: FileTree.rootID, name: "/Volumes/T", path: "/Volumes/T"
        )

        #expect(root.size == 1_000)
        #expect(root.children.map(\.name) == ["big", "small", "file.dat"])
        let big = root.children[0]
        #expect(abs(big.relSize - 60) < 0.001)
        #expect(abs(big.relStart - 0) < 0.001)
        let small = root.children[1]
        #expect(abs(small.relSize - 30) < 0.001)
        #expect(abs(small.relStart - 60) < 0.001)
        #expect(big.children.map(\.name) == ["a.bin", "b.bin"])
        #expect(abs(big.children[0].relSize - (400.0 / 600.0 * 100)) < 0.001)
        #expect(abs(big.children[0].fractionOfRoot - 0.4) < 0.001)
        #expect(big.children[0].path == "/Volumes/T/big/a.bin")
    }

    @Test("drops items below the minimum visible fraction")
    func chartTreeDropsNoise() {
        var tree = FileTree(rootName: "/r")
        tree.addNode(name: "huge.bin", parent: FileTree.rootID, size: 1_000_000, isDirectory: false)
        tree.addNode(name: "dust.bin", parent: FileTree.rootID, size: 100, isDirectory: false)
        tree.rollUpDirectorySizes()

        let root = ChartItem.build(from: tree, at: FileTree.rootID, name: "/r", path: "/r")
        #expect(root.children.map(\.name) == ["huge.bin"])
    }

    @Test("rings layout: free space wedge shrinks used arc")
    func ringsFreeSpace() {
        let tree = makeTree()
        let root = ChartItem.build(
            from: tree, at: FileTree.rootID, name: "/Volumes/T", path: "/Volumes/T"
        )
        let layout = RingsChartLayout.layout(
            root: root, in: CGSize(width: 400, height: 400), freeBytes: 1_000
        )

        #expect(layout.freeBytes == 1_000)
        let big = layout.segments.first { $0.name == "big" }
        #expect(big != nil)
        if let big {
            #expect(abs(big.sweep - 0.3 * 2 * .pi) < 0.001)
        }
        let free = layout.segments.first { $0.path == FreeSpaceInfo.sentinelPath }
        #expect(free != nil)
        if let free {
            #expect(free.depth == 1)
            #expect(free.kind == .synthetic)
            #expect(abs(free.startAngle - .pi) < 0.001)
            #expect(abs(free.sweep - .pi) < 0.001)
            #expect(abs(free.fractionOfRoot - 0.5) < 0.001)
        }

        let plain = RingsChartLayout.layout(root: root, in: CGSize(width: 400, height: 400))
        #expect(plain.freeBytes == nil)
        #expect(!plain.segments.contains { $0.path == FreeSpaceInfo.sentinelPath })
    }

    @Test("rings layout: angles proportional and nested within parents")
    func ringsGeometry() {
        let tree = makeTree()
        let root = ChartItem.build(
            from: tree, at: FileTree.rootID, name: "/Volumes/T", path: "/Volumes/T"
        )
        let layout = RingsChartLayout.layout(root: root, in: CGSize(width: 400, height: 400))

        let rootSegment = layout.segments[0]
        #expect(rootSegment.depth == 0)
        #expect(abs(rootSegment.sweep - 2 * .pi) < 0.001)

        let big = layout.segments.first { $0.name == "big" }
        #expect(big != nil)
        if let big {
            #expect(abs(big.sweep - 0.6 * 2 * .pi) < 0.001)
            #expect(big.innerRadius == layout.ringThickness)
            let a = layout.segments.first { $0.name == "a.bin" }
            #expect(a != nil)
            if let a {
                #expect(a.startAngle >= big.startAngle - 0.001)
                #expect(a.startAngle + a.sweep <= big.startAngle + big.sweep + 0.001)
                #expect(a.innerRadius == big.outerRadius)
            }
        }

        #expect(layout.segment(at: layout.center)?.depth == 0)
        if let big {
            let angle = big.startAngle + big.sweep / 2
            let radius = (big.innerRadius + big.outerRadius) / 2
            let point = CGPoint(
                x: layout.center.x + cos(angle) * radius,
                y: layout.center.y + sin(angle) * radius
            )
            #expect(layout.segment(at: point)?.name == "big")
        }
    }

    @Test("palette: depth dims, highlight restores full brightness")
    func paletteBehavior() {
        let base = ChartPalette.fill(position: 50, depth: 1, highlighted: false)
        let deep = ChartPalette.fill(position: 50, depth: 5, highlighted: false)
        #expect(deep.red < base.red || deep.green < base.green || deep.blue < base.blue)

        let highlighted = ChartPalette.fill(position: 50, depth: 5, highlighted: true)
        #expect(max(highlighted.red, max(highlighted.green, highlighted.blue)) > 0.999)

        let root = ChartPalette.fill(position: 0, depth: 0, highlighted: false)
        #expect(root == ChartPalette.level)
    }

    @Test("motion: classifies initial bloom, drill-in, drill-out, and in-place scan updates")
    func motionClassification() {
        let tree = makeTree()
        let root = ChartItem.build(from: tree, at: FileTree.rootID, name: "/Volumes/T", path: "/Volumes/T")
        let rootLayout = RingsChartLayout.layout(root: root, in: CGSize(width: 400, height: 400))

        #expect(RingsChartMotion.classifyTransition(from: nil, to: rootLayout) == .centerBloom(
            mass: RingsChartMotion.massFactor(forBytes: root.size),
            duration: RingsChartMotion.weightedDuration(forBytes: root.size, share: 0.85)
        ))
        #expect(RingsChartMotion.classifyTransition(from: rootLayout, to: rootLayout) == .none)

        let bigNodeID = tree.children(of: FileTree.rootID).first { tree.name(of: $0) == "big" }!
        let bigRoot = ChartItem.build(from: tree, at: bigNodeID, name: "big", path: "/Volumes/T/big")
        let bigLayout = RingsChartLayout.layout(root: bigRoot, in: CGSize(width: 400, height: 400))

        let intoBig = RingsChartMotion.classifyTransition(from: rootLayout, to: bigLayout)
        if case .drillIn(_, let anchor, _, _, _) = intoBig {
            #expect(anchor.path == "/Volumes/T/big")
        } else {
            Issue.record("Expected .drillIn when navigating into a visible child segment")
        }

        let backToRoot = RingsChartMotion.classifyTransition(from: bigLayout, to: rootLayout)
        if case .drillOut(_, let targetAnchor, _, _, _) = backToRoot {
            #expect(targetAnchor.path == "/Volumes/T/big")
        } else {
            Issue.record("Expected .drillOut when navigating back up to parent")
        }

        // Drilling in from a volume root where freeBytes drops from non-nil to nil still classifies as .drillIn.
        let volumeRootLayout = RingsChartLayout.layout(
            root: root, in: CGSize(width: 400, height: 400), freeBytes: 1_000
        )
        let fromVolumeIntoBig = RingsChartMotion.classifyTransition(from: volumeRootLayout, to: bigLayout)
        if case .drillIn(_, let anchor, _, _, _) = fromVolumeIntoBig {
            #expect(anchor.path == "/Volumes/T/big")
            #expect(abs(anchor.sweep - 0.3 * 2 * .pi) < 0.001)
        } else {
            Issue.record("Expected .drillIn when drilling from a volume root with freeBytes into a child folder")
        }
    }

    @Test("motion: mass-weighted durations, critically-damped curve, rotation hit-testing, and 12 o'clock alignment")
    func massWeightedPhysicsAndDialRotation() {
        // Small MB slice flicks briskly (~240ms), heavy multi-GB wedge glides slower (<= 550ms).
        let smallDuration = RingsChartMotion.weightedDuration(forBytes: 2_000_000, share: 0.05)
        let heavyDuration = RingsChartMotion.weightedDuration(forBytes: 80_000_000_000, share: 0.85)
        #expect(smallDuration >= RingsChartMotion.minDuration)
        #expect(smallDuration < 0.30)
        #expect(heavyDuration > 0.48)
        #expect(heavyDuration <= RingsChartMotion.maxDuration)

        // Critically-damped response starts at 0, ends at 1, and never overshoots.
        #expect(RingsChartMotion.criticallyDamped(0, mass: 0.8) == 0)
        #expect(RingsChartMotion.criticallyDamped(1, mass: 0.8) == 1)
        var prev = 0.0
        for step in 1...20 {
            let value = RingsChartMotion.criticallyDamped(Double(step) / 20.0, mass: 0.8)
            #expect(value >= prev - 1e-9)
            #expect(value <= 1.0 + 1e-9)
            prev = value
        }

        // Rotated hit-testing and 12 o'clock alignment work accurately.
        let tree = makeTree()
        let root = ChartItem.build(from: tree, at: FileTree.rootID, name: "/Volumes/T", path: "/Volumes/T")
        let layout = RingsChartLayout.layout(root: root, in: CGSize(width: 400, height: 400))
        let small = layout.segments.first { $0.name == "small" }!

        let targetRotation = RingsChartMotion.rotationToAlignTop(for: small, from: 0)
        #expect(layout.topSegment(forRotation: targetRotation)?.path == small.path)

        let topPoint = CGPoint(
            x: layout.center.x,
            y: layout.center.y - (small.innerRadius + small.outerRadius) / 2
        )
        #expect(layout.segment(at: topPoint, rotation: targetRotation)?.path == small.path)

        // Analytic inertial coasting advances smoothly and stops cleanly.
        let coastDur = RingsChartMotion.coastDuration(initialVelocity: 2.0, mass: 0.5)
        #expect(coastDur > 0.1 && coastDur <= 0.95)
        let coasted = RingsChartMotion.analyticCoast(startRotation: 0, initialVelocity: 2.0, elapsed: coastDur, mass: 0.5)
        #expect(coasted > 0)
    }

    @Test("motion: center bloom and drill-in land on exact target geometry at progress 1")
    func motionEndpoints() {
        let tree = makeTree()
        let root = ChartItem.build(from: tree, at: FileTree.rootID, name: "/Volumes/T", path: "/Volumes/T")
        let rootLayout = RingsChartLayout.layout(root: root, in: CGSize(width: 400, height: 400))
        let bigAnchor = rootLayout.segments.first { $0.name == "big" }!

        let bloomStart = RingsChartMotion.bloomFromCenter(bigAnchor, progress: 0)
        #expect(bloomStart.segment.outerRadius == 0)
        #expect(bloomStart.opacity == 0)

        let bloomEnd = RingsChartMotion.bloomFromCenter(bigAnchor, progress: 1)
        #expect(bloomEnd.segment == bigAnchor)
        #expect(bloomEnd.opacity == 1)
        #expect(bloomEnd.labelOpacity == 1)

        let bigNodeID = tree.children(of: FileTree.rootID).first { tree.name(of: $0) == "big" }!
        let bigRoot = ChartItem.build(from: tree, at: bigNodeID, name: "big", path: "/Volumes/T/big")
        let bigLayout = RingsChartLayout.layout(root: bigRoot, in: CGSize(width: 400, height: 400))
        let childA = bigLayout.segments.first { $0.name == "a.bin" }!

        let drillStart = RingsChartMotion.drillInIncoming(childA, from: bigAnchor, progress: 0)
        #expect(drillStart.segment.startAngle >= bigAnchor.startAngle - 0.001)
        #expect(drillStart.segment.startAngle + drillStart.segment.sweep <= bigAnchor.startAngle + bigAnchor.sweep + 0.001)
        #expect(abs(drillStart.segment.innerRadius - bigAnchor.innerRadius) < 0.001)
        #expect(abs(drillStart.segment.outerRadius - bigAnchor.outerRadius) < 0.001)

        let drillEnd = RingsChartMotion.drillInIncoming(childA, from: bigAnchor, progress: 1)
        #expect(drillEnd.segment == childA)
        #expect(drillEnd.opacity == 1)

        let hovered = RingsChartMotion.hoveredGeometry(bigAnchor, liftProgress: 1)
        #expect(abs(hovered.outerRadius - (bigAnchor.outerRadius + RingsChartMotion.hoverLiftPoints)) < 0.001)
        #expect(hovered.innerRadius == bigAnchor.innerRadius)

        #expect(RingsChartMotion.progress(elapsed: -0.1, duration: 0.5) == 0)
        #expect(abs(RingsChartMotion.progress(elapsed: 0.25, duration: 0.5) - 0.5) < 0.001)
        #expect(RingsChartMotion.progress(elapsed: 0.8, duration: 0.5) == 1)
        #expect(RingsChartMotion.progress(elapsed: 0.1, duration: 0) == 1)
    }
}
