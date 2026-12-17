import CoreGraphics
import Foundation

enum RingsChartLayout {
    /// Wedges narrower than this are not drawn. They fade in up to `itemFullAngle` so none ever pops.
    static let itemMinAngle = 0.024
    static let itemFullAngle = 0.034
    static let continuedEdgeWidth: CGFloat = 2.5
    static let continuedEdgeGap: CGFloat = 3.5
    static let borderWidth: CGFloat = 0.85
    static let padding: CGFloat = 24
    static let topIndexAngle: Double = 1.5 * .pi
    /// Radius of the hub, in ring thicknesses. Wide enough for a size and the free space under it.
    static let hubRings: CGFloat = 1.5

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

        func placed(
            startAngle: Double, sweep: Double, innerRadius: CGFloat, outerRadius: CGFloat
        ) -> Segment {
            Segment(
                path: path, name: name, size: size, kind: kind, depth: depth,
                fractionOfRoot: fractionOfRoot, hasHiddenChildren: hasHiddenChildren,
                startAngle: startAngle, sweep: sweep,
                innerRadius: innerRadius, outerRadius: outerRadius,
                colorPosition: colorPosition
            )
        }
    }

    struct SeamDetent: Equatable, Sendable {
        /// Dial rotation angle in `[0, 2π)` at which this depth-1 seam sits directly under 12 o'clock.
        let targetRotation: Double
        /// Unrotated layout boundary angle in `[0, 2π)`.
        let boundaryAngle: Double
        /// Mass factor (`0...1`) of the wedge entering 12 o'clock when rotation increases (clockwise).
        let positiveMass: Double
        /// Mass factor (`0...1`) of the wedge entering 12 o'clock when rotation decreases (counter-clockwise).
        let negativeMass: Double
        /// Effective angular radius of the mechanical detent well around `targetRotation`.
        let wellRadius: Double

        var maxMass: Double { max(positiveMass, negativeMass) }

        func enteringMass(forDirection direction: Double) -> Double {
            direction >= 0 ? positiveMass : negativeMass
        }
    }

    enum CenterReadout: Equatable, Sendable {
        case root(name: String, size: Int64, freeBytes: Int64?)
        case indexed(name: String, size: Int64, shareFraction: Double, isFreeSpace: Bool)
    }

    struct Layout: Equatable {
        let center: CGPoint
        let ringThickness: CGFloat
        let maxRadius: CGFloat
        let freeBytes: Int64?
        let segments: [Segment]
        let seamDetents: [SeamDetent]
        let rotationalInertia: Double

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

        /// True when `point` falls inside the outer machined bezel grip ring (outside all wedges).
        func isInBezelRing(_ point: CGPoint) -> Bool {
            let radius = hypot(point.x - center.x, point.y - center.y)
            return radius >= maxRadius + 5 && radius <= maxRadius + 22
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

        /// Resolves what the machined center hub displays: root summary at canonical rest or navigation,
        /// or the live depth-1 wedge indexed under the 12 o'clock pawl while spinning or settled off-canonical.
        func centerReadout(
            rotation: Double,
            isInteracting: Bool,
            isTransitioning: Bool
        ) -> CenterReadout {
            guard let rootSegment = segments.first else {
                return .root(name: "", size: 0, freeBytes: freeBytes)
            }
            if isTransitioning {
                return .root(name: rootSegment.name, size: rootSegment.size, freeBytes: freeBytes)
            }
            let canonicalDistance = abs(RingsChartMotion.shortestAngleDelta(from: 0, to: rotation))
            if !isInteracting && canonicalDistance < 0.015 {
                return .root(name: rootSegment.name, size: rootSegment.size, freeBytes: freeBytes)
            }
            guard let indexed = topSegment(forRotation: rotation) else {
                return .root(name: rootSegment.name, size: rootSegment.size, freeBytes: freeBytes)
            }
            let share = min(max(indexed.sweep / (2.0 * .pi), 0), 1)
            return .indexed(
                name: indexed.name,
                size: indexed.size,
                shareFraction: share,
                isFreeSpace: indexed.path == FreeSpaceInfo.sentinelPath
            )
        }
    }

    static func normalizedAngle(_ angle: Double) -> Double {
        let twoPi = 2.0 * .pi
        let mod = angle.truncatingRemainder(dividingBy: twoPi)
        return mod < 0 ? mod + twoPi : mod
    }

    static func layout(root: ChartItem, in size: CGSize, freeBytes: Int64? = nil) -> Layout {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let maxRadius = maxRadius(in: size)
        let thickness = ringThickness(maxRadius: maxRadius)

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
            let firstRing = radii(depth: 1, thickness: thickness)
            segments.append(Segment(
                path: FreeSpaceInfo.sentinelPath, name: FreeSpaceInfo.name,
                size: free, kind: .synthetic, depth: 1,
                fractionOfRoot: Double(free) / total,
                hasHiddenChildren: false,
                startAngle: usedSweep, sweep: 2 * .pi - usedSweep,
                innerRadius: firstRing.inner, outerRadius: firstRing.outer,
                colorPosition: 0
            ))
        }
        return assemble(
            segments: segments, rootSize: root.size, freeBytes: free > 0 ? free : nil,
            center: center, thickness: thickness, maxRadius: maxRadius
        )
    }

    /// Builds a layout with its seam detents and inertia from segments that are already placed.
    static func assemble(
        segments: [Segment], rootSize: Int64, freeBytes: Int64?,
        center: CGPoint, thickness: CGFloat, maxRadius: CGFloat
    ) -> Layout {
        Layout(
            center: center, ringThickness: thickness, maxRadius: maxRadius,
            freeBytes: freeBytes, segments: segments,
            seamDetents: buildSeamDetents(from: segments),
            rotationalInertia: computeRotationalInertia(rootSize: rootSize, segments: segments)
        )
    }

    static func maxRadius(in size: CGSize) -> CGFloat {
        max(min(size.width, size.height) / 2 - padding, 1)
    }

    static func ringThickness(maxRadius: CGFloat) -> CGFloat {
        maxRadius / (hubRings + CGFloat(ChartItem.maxDepth))
    }

    /// Where the disc for `depth` starts and ends. Every folder uses the same hub and the same five
    /// rings, however deep it is, so no disc changes size when the dial opens, unwinds or loads.
    static func radii(depth: Int, thickness: CGFloat) -> (inner: CGFloat, outer: CGFloat) {
        guard depth > 0 else { return (0, thickness * hubRings) }
        let inner = thickness * (hubRings + CGFloat(depth - 1))
        return (inner, inner + thickness)
    }

    private static func wedgeMass(for segment: Segment) -> Double {
        // Free space feels light as air; occupied data carries real byte mass.
        if segment.path == FreeSpaceInfo.sentinelPath || segment.kind == .synthetic {
            return 0.08
        }
        return RingsChartMotion.massFactor(forBytes: segment.size)
    }

    private static func computeRotationalInertia(rootSize: Int64, segments: [Segment]) -> Double {
        let rootMass = RingsChartMotion.massFactor(forBytes: rootSize)
        let twoPi = 2.0 * .pi
        var weightedSum = 0.0
        for segment in segments where segment.depth == 1 && segment.kind != .synthetic {
            let share = RingsChartMotion.clamp(segment.sweep / twoPi)
            weightedSum += share * wedgeMass(for: segment)
        }
        return 0.65 + 0.85 * rootMass + 0.50 * weightedSum
    }

    private static func buildSeamDetents(from segments: [Segment]) -> [SeamDetent] {
        let depthOne = segments.filter { $0.depth == 1 && $0.sweep > 1e-6 }
        guard !depthOne.isEmpty else { return [] }

        var uniqueBoundaries: [Double] = []
        func insertBoundary(_ raw: Double) {
            let norm = normalizedAngle(raw)
            let exists = uniqueBoundaries.contains {
                abs(RingsChartMotion.shortestAngleDelta(from: $0, to: norm)) < 1e-4
            }
            if !exists {
                uniqueBoundaries.append(norm)
            }
        }

        for segment in depthOne {
            insertBoundary(segment.startAngle)
            insertBoundary(segment.startAngle + segment.sweep)
        }

        func massAt(unrotatedAngle: Double) -> Double {
            let a = normalizedAngle(unrotatedAngle)
            guard let seg = depthOne.first(where: { a >= $0.startAngle && a < $0.startAngle + $0.sweep }) else {
                return 0.0
            }
            return wedgeMass(for: seg)
        }

        struct RawSeam {
            let targetRotation: Double
            let boundaryAngle: Double
            let positiveMass: Double
            let negativeMass: Double
        }

        var rawSeams = uniqueBoundaries.map { boundary -> RawSeam in
            let target = normalizedAngle(topIndexAngle - boundary)
            // Rotation +Δθ moves unrotatedTop downward across `boundary`; -Δθ moves it upward.
            let posMass = massAt(unrotatedAngle: boundary - 1e-4)
            let negMass = massAt(unrotatedAngle: boundary + 1e-4)
            return RawSeam(
                targetRotation: target,
                boundaryAngle: boundary,
                positiveMass: posMass,
                negativeMass: negMass
            )
        }
        rawSeams.sort { $0.targetRotation < $1.targetRotation }

        let twoPi = 2.0 * .pi
        let count = rawSeams.count
        return rawSeams.enumerated().map { index, seam in
            let nearestSpacing: Double
            if count <= 1 {
                nearestSpacing = twoPi
            } else {
                let prev = rawSeams[(index - 1 + count) % count].targetRotation
                let next = rawSeams[(index + 1) % count].targetRotation
                let gapPrev = normalizedAngle(seam.targetRotation - prev)
                let gapNext = normalizedAngle(next - seam.targetRotation)
                nearestSpacing = min(gapPrev, gapNext)
            }
            let wellRadius = min(0.065, 0.45 * nearestSpacing)
            return SeamDetent(
                targetRotation: seam.targetRotation,
                boundaryAngle: seam.boundaryAngle,
                positiveMass: seam.positiveMass,
                negativeMass: seam.negativeMass,
                wellRadius: wellRadius
            )
        }
    }

    private static func appendSegments(
        of item: ChartItem,
        startAngle: Double,
        sweep: Double,
        thickness: CGFloat,
        into segments: inout [Segment]
    ) {
        guard item.depth == 0 || sweep >= itemMinAngle else { return }

        let disc = radii(depth: item.depth, thickness: thickness)
        segments.append(Segment(
            path: item.path, name: item.name, size: item.size,
            kind: item.kind, depth: item.depth,
            fractionOfRoot: item.fractionOfRoot,
            hasHiddenChildren: item.hasHiddenChildren,
            startAngle: startAngle, sweep: sweep,
            innerRadius: disc.inner, outerRadius: disc.outer,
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
