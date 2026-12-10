import CoreGraphics
import Foundation

enum RingsChartMotion {
    static let centerBloomDuration: Double = 0.62
    static let drillInDuration: Double = 0.58
    static let drillOutDuration: Double = 0.50
    static let hoverLiftDuration: Double = 0.16
    static let hoverLiftPoints: CGFloat = 4.0
    static let centerHoverLiftPoints: CGFloat = 2.5

    enum TransitionKind: Equatable {
        case none
        case centerBloom
        case drillIn(previous: RingsChartLayout.Layout, anchor: RingsChartLayout.Segment)
        case drillOut(previous: RingsChartLayout.Layout, targetAnchor: RingsChartLayout.Segment)

        var duration: Double {
            switch self {
            case .none: 0
            case .centerBloom: RingsChartMotion.centerBloomDuration
            case .drillIn: RingsChartMotion.drillInDuration
            case .drillOut: RingsChartMotion.drillOutDuration
            }
        }
    }

    struct AnimatedSegment: Equatable {
        let segment: RingsChartLayout.Segment
        let opacity: Double
        let labelOpacity: Double
    }

    static func classifyTransition(
        from previous: RingsChartLayout.Layout?,
        to next: RingsChartLayout.Layout
    ) -> TransitionKind {
        guard let previous,
              let previousRoot = previous.segments.first,
              let nextRoot = next.segments.first else {
            return .centerBloom
        }
        // Same root path (live scan tick or window resize): update in place without re-blooming.
        if previousRoot.path == nextRoot.path {
            return .none
        }
        // Navigating into a visible child segment: expand smoothly out of that wedge.
        if let anchor = previous.segments.first(where: { $0.depth >= 1 && $0.path == nextRoot.path }) {
            return .drillIn(previous: previous, anchor: anchor)
        }
        // Navigating back up to an ancestor that contains the previous root: fold back into its wedge.
        if let targetAnchor = next.segments.first(where: { $0.depth >= 1 && $0.path == previousRoot.path }) {
            return .drillOut(previous: previous, targetAnchor: targetAnchor)
        }
        return .centerBloom
    }

    static func easeOutCubic(_ t: Double) -> Double {
        let x = clamp(t)
        let inv = 1.0 - x
        return 1.0 - inv * inv * inv
    }

    static func easeOutQuart(_ t: Double) -> Double {
        let x = clamp(t)
        let inv = 1.0 - x
        return 1.0 - inv * inv * inv * inv
    }

    static func easeInCubic(_ t: Double) -> Double {
        let x = clamp(t)
        return x * x * x
    }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = clamp((x - edge0) / (edge1 - edge0))
        return t * t * (3.0 - 2.0 * t)
    }

    static func clamp(_ value: Double, min lower: Double = 0, max upper: Double = 1) -> Double {
        Swift.min(Swift.max(value, lower), upper)
    }

    static func progress(elapsed: TimeInterval, duration: Double) -> Double {
        guard duration > 0 else { return 1 }
        return clamp(elapsed / duration)
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat {
        a + (b - a) * CGFloat(t)
    }

    /// Interpolates a segment blooming radially outward from the center hub.
    static func bloomFromCenter(
        _ segment: RingsChartLayout.Segment,
        progress: Double
    ) -> AnimatedSegment {
        let t = clamp(progress)
        if t >= 0.9999 {
            return AnimatedSegment(segment: segment, opacity: 1, labelOpacity: 1)
        }

        let stagger = min(Double(segment.depth) * 0.085, 0.34)
        let localT = clamp((t - stagger) / max(1.0 - stagger, 0.001))
        let radial = easeOutQuart(localT)
        let angular = easeOutCubic(localT)

        if segment.depth == 0 {
            let scaledOuter = segment.outerRadius * CGFloat(0.22 + 0.78 * radial)
            let morphed = withGeometry(
                segment,
                startAngle: segment.startAngle,
                sweep: segment.sweep,
                innerRadius: 0,
                outerRadius: scaledOuter
            )
            return AnimatedSegment(
                segment: morphed,
                opacity: clamp(localT * 1.9),
                labelOpacity: smoothstep(0.45, 0.92, localT)
            )
        }

        let midAngle = segment.startAngle + segment.sweep / 2
        let currentSweep = segment.sweep * (0.58 + 0.42 * angular)
        let morphed = withGeometry(
            segment,
            startAngle: midAngle - currentSweep / 2,
            sweep: currentSweep,
            innerRadius: segment.innerRadius * CGFloat(radial),
            outerRadius: segment.outerRadius * CGFloat(radial)
        )
        return AnimatedSegment(
            segment: morphed,
            opacity: clamp(localT * 2.2),
            labelOpacity: smoothstep(0.65, 1.0, localT)
        )
    }

    /// Interpolates an incoming segment growing smoothly out of the clicked `anchor` wedge.
    static func drillInIncoming(
        _ segment: RingsChartLayout.Segment,
        from anchor: RingsChartLayout.Segment,
        progress: Double
    ) -> AnimatedSegment {
        let t = clamp(progress)
        if t >= 0.9999 {
            return AnimatedSegment(segment: segment, opacity: 1, labelOpacity: 1)
        }

        let angularEased = easeOutCubic(t)
        let targetOrigin = anchor.startAngle > .pi ? 2.0 * .pi : 0.0
        let currentOrigin = lerp(anchor.startAngle, targetOrigin, angularEased)
        let currentSpan = lerp(anchor.sweep, 2.0 * .pi, angularEased)

        if segment.depth == 0 {
            let hubT = easeOutQuart(clamp((t - 0.05) / 0.95))
            let outer = lerp(segment.outerRadius * 0.35, segment.outerRadius, hubT)
            let morphed = withGeometry(
                segment,
                startAngle: 0,
                sweep: 2.0 * .pi,
                innerRadius: 0,
                outerRadius: outer
            )
            return AnimatedSegment(
                segment: morphed,
                opacity: smoothstep(0.05, 0.48, t),
                labelOpacity: smoothstep(0.55, 0.95, t)
            )
        }

        let startFraction = segment.startAngle / (2.0 * .pi)
        let sweepFraction = segment.sweep / (2.0 * .pi)
        let startAngle = currentOrigin + currentSpan * startFraction
        let sweep = currentSpan * sweepFraction

        let depthDelay = min(Double(segment.depth - 1) * 0.075, 0.30)
        let depthLocal = clamp((t - depthDelay) / max(1.0 - depthDelay, 0.001))
        let radialEased = easeOutQuart(depthLocal)

        let fromInner: CGFloat = segment.depth == 1 ? anchor.innerRadius : anchor.outerRadius
        let fromOuter: CGFloat = anchor.outerRadius
        let inner = lerp(fromInner, segment.innerRadius, radialEased)
        let outer = max(inner, lerp(fromOuter, segment.outerRadius, radialEased))

        let opacity = segment.depth == 1
            ? 1.0
            : smoothstep(0.0, 0.35, depthLocal)

        let morphed = withGeometry(
            segment,
            startAngle: startAngle,
            sweep: sweep,
            innerRadius: inner,
            outerRadius: outer
        )
        return AnimatedSegment(
            segment: morphed,
            opacity: opacity,
            labelOpacity: smoothstep(0.68, 1.0, depthLocal)
        )
    }

    /// Outgoing sibling segments receding softly as the clicked wedge takes over.
    static func drillInOutgoing(
        _ segment: RingsChartLayout.Segment,
        anchorPath: String,
        progress: Double
    ) -> AnimatedSegment? {
        guard segment.path != anchorPath else { return nil }
        let t = clamp(progress)
        let fadeWindow = clamp(t / 0.48)
        let opacity = 1.0 - easeInCubic(fadeWindow)
        guard opacity > 0.01 else { return nil }

        let drift: CGFloat = segment.depth == 0 ? 0 : CGFloat(easeOutCubic(t)) * 12.0
        let morphed = withGeometry(
            segment,
            startAngle: segment.startAngle,
            sweep: segment.sweep,
            innerRadius: segment.innerRadius + drift,
            outerRadius: segment.outerRadius + drift
        )
        return AnimatedSegment(
            segment: morphed,
            opacity: opacity,
            labelOpacity: opacity * 0.6
        )
    }

    /// Previous child chart folding smoothly back down into its wedge inside the parent layout.
    static func drillOutOutgoing(
        _ segment: RingsChartLayout.Segment,
        into targetAnchor: RingsChartLayout.Segment,
        progress: Double
    ) -> AnimatedSegment? {
        let t = clamp(progress)
        let opacity = 1.0 - smoothstep(0.55, 1.0, t)
        guard opacity > 0.01 else { return nil }

        let eased = easeOutCubic(t)
        let startOrigin = targetAnchor.startAngle > .pi ? 2.0 * .pi : 0.0
        let currentOrigin = lerp(startOrigin, targetAnchor.startAngle, eased)
        let currentSpan = lerp(2.0 * .pi, targetAnchor.sweep, eased)

        if segment.depth == 0 {
            let outer = lerp(segment.outerRadius, targetAnchor.innerRadius * 0.5, eased)
            let morphed = withGeometry(
                segment,
                startAngle: 0,
                sweep: 2.0 * .pi,
                innerRadius: 0,
                outerRadius: max(1, outer)
            )
            return AnimatedSegment(
                segment: morphed,
                opacity: 1.0 - smoothstep(0.0, 0.45, t),
                labelOpacity: 0
            )
        }

        let startFraction = segment.startAngle / (2.0 * .pi)
        let sweepFraction = segment.sweep / (2.0 * .pi)
        let startAngle = currentOrigin + currentSpan * startFraction
        let sweep = currentSpan * sweepFraction
        let inner = lerp(segment.innerRadius, targetAnchor.innerRadius, eased)
        let outer = max(inner, lerp(segment.outerRadius, targetAnchor.outerRadius, eased))

        let morphed = withGeometry(
            segment,
            startAngle: startAngle,
            sweep: sweep,
            innerRadius: inner,
            outerRadius: outer
        )
        return AnimatedSegment(
            segment: morphed,
            opacity: opacity,
            labelOpacity: 1.0 - smoothstep(0.0, 0.35, t)
        )
    }

    /// Parent layout settling back in during a drill-out navigation.
    static func drillOutIncoming(
        _ segment: RingsChartLayout.Segment,
        progress: Double
    ) -> AnimatedSegment {
        let t = clamp(progress)
        if t >= 0.9999 {
            return AnimatedSegment(segment: segment, opacity: 1, labelOpacity: 1)
        }
        let scale = 0.92 + 0.08 * easeOutCubic(t)
        let morphed = withGeometry(
            segment,
            startAngle: segment.startAngle,
            sweep: segment.sweep,
            innerRadius: segment.innerRadius * CGFloat(scale),
            outerRadius: segment.outerRadius * CGFloat(scale)
        )
        return AnimatedSegment(
            segment: morphed,
            opacity: smoothstep(0.05, 0.72, t),
            labelOpacity: smoothstep(0.60, 1.0, t)
        )
    }

    /// Expands a hovered segment gently outward like a breathing petal.
    static func hoveredGeometry(
        _ segment: RingsChartLayout.Segment,
        liftProgress: Double
    ) -> RingsChartLayout.Segment {
        let lift = CGFloat(easeOutCubic(clamp(liftProgress)))
        let expansion = segment.depth == 0 ? centerHoverLiftPoints * lift : hoverLiftPoints * lift
        return withGeometry(
            segment,
            startAngle: segment.startAngle,
            sweep: segment.sweep,
            innerRadius: segment.innerRadius,
            outerRadius: segment.outerRadius + expansion
        )
    }

    private static func withGeometry(
        _ segment: RingsChartLayout.Segment,
        startAngle: Double,
        sweep: Double,
        innerRadius: CGFloat,
        outerRadius: CGFloat
    ) -> RingsChartLayout.Segment {
        RingsChartLayout.Segment(
            path: segment.path,
            name: segment.name,
            size: segment.size,
            kind: segment.kind,
            depth: segment.depth,
            fractionOfRoot: segment.fractionOfRoot,
            hasHiddenChildren: segment.hasHiddenChildren,
            startAngle: startAngle,
            sweep: sweep,
            innerRadius: innerRadius,
            outerRadius: outerRadius,
            colorPosition: segment.colorPosition
        )
    }
}
