import CoreGraphics
import Foundation

enum RingsChartMotion {
    static let minDuration: Double = 0.24
    static let maxDuration: Double = 0.72
    static let hoverLiftDuration: Double = 0.16
    static let hoverLiftPoints: CGFloat = 4.0
    static let centerHoverLiftPoints: CGFloat = 2.0
    static let inertiaStopThreshold: Double = 0.035

    struct AnimatedSegment: Equatable {
        let segment: RingsChartLayout.Segment
        let opacity: Double
        let labelOpacity: Double
    }

    /// Maps byte size logarithmically from 1 MB (0.0) to 100 GB (1.0) for mass-weighted inertia.
    static func massFactor(forBytes bytes: Int64) -> Double {
        let megabytes = max(Double(bytes) / 1_000_000.0, 1.0)
        return clamp(log10(megabytes) / 5.0)
    }

    /// How heavy a folder feels: mostly its size, partly how much of the dial it takes.
    static func weight(bytes: Int64, share: Double) -> Double {
        clamp(massFactor(forBytes: bytes) * 0.78 + clamp(share) * 0.22)
    }

    /// Scales transition duration from ~240ms for small MB items up to ~720ms for heavy multi-GB wedges.
    static func weightedDuration(forBytes bytes: Int64, share: Double = 1.0) -> Double {
        minDuration + (maxDuration - minDuration) * weight(bytes: bytes, share: share)
    }

    /// Critically-damped response normalized to [0, 1] with zero overshoot or bounce.
    /// Higher mass adds palpable static-friction breakaway before sweeping decisively into dead-stop lock-in.
    static func criticallyDamped(_ t: Double, mass: Double) -> Double {
        let x = clamp(t)
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let m = clamp(mass)
        // Heavy folders break static friction more deliberately (exponent 1.0 -> 1.42) before sweeping home.
        let warped = pow(x, 1.0 + 0.42 * m)
        let omega = 7.8 - 2.6 * m
        func envelope(_ u: Double) -> Double {
            1.0 - (1.0 + omega * u) * exp(-omega * u)
        }
        return clamp(envelope(warped) / envelope(1.0))
    }

    /// Computes the shortest target dial rotation to bring a segment's midpoint directly to 12 o'clock.
    static func rotationToAlignTop(
        for segment: RingsChartLayout.Segment,
        from currentRotation: Double
    ) -> Double {
        let segmentMid = segment.startAngle + segment.sweep / 2.0
        let desired = RingsChartLayout.topIndexAngle - segmentMid
        let delta = shortestAngleDelta(from: currentRotation, to: desired)
        return currentRotation + delta
    }

    static func shortestAngleDelta(from start: Double, to end: Double) -> Double {
        let twoPi = 2.0 * .pi
        var diff = (end - start).truncatingRemainder(dividingBy: twoPi)
        if diff > .pi { diff -= twoPi }
        if diff < -.pi { diff += twoPi }
        return diff
    }

    /// Computes exact rotation at `elapsed` seconds into an exponentially damped inertial coast.
    static func analyticCoast(
        startRotation: Double,
        initialVelocity: Double,
        elapsed: TimeInterval,
        mass: Double
    ) -> Double {
        let t = max(elapsed, 0)
        guard abs(initialVelocity) >= inertiaStopThreshold, t > 0 else { return startRotation }
        let damping = 7.0 - 2.4 * clamp(mass)
        return startRotation + (initialVelocity / damping) * (1.0 - exp(-damping * t))
    }

    /// Exact time until inertial velocity decays below `inertiaStopThreshold` (capped cleanly).
    static func coastDuration(initialVelocity: Double, mass: Double) -> Double {
        let speed = abs(initialVelocity)
        guard speed > inertiaStopThreshold else { return 0 }
        let damping = 7.0 - 2.4 * clamp(mass)
        return min(log(speed / inertiaStopThreshold) / damping, 0.95)
    }

    /// Advances inertial dial coasting by `dt` seconds with mass-weighted damping.
    static func stepInertia(
        rotation: Double,
        velocity: Double,
        dt: TimeInterval,
        mass: Double
    ) -> (rotation: Double, velocity: Double) {
        let clampedDt = clamp(dt, min: 0, max: 0.05)
        guard clampedDt > 0, abs(velocity) >= inertiaStopThreshold else {
            return (rotation, 0)
        }
        let damping = 7.0 - 2.4 * clamp(mass)
        let decay = exp(-damping * clampedDt)
        let nextRotation = rotation + velocity * (1.0 - decay) / damping
        let nextVelocity = velocity * decay
        if abs(nextVelocity) < inertiaStopThreshold {
            return (nextRotation, 0)
        }
        return (nextRotation, nextVelocity)
    }

    static func easeOutCubic(_ t: Double) -> Double {
        let x = clamp(t)
        let inv = 1.0 - x
        return 1.0 - inv * inv * inv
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

    /// Interpolates a segment blooming radially outward from the center hub with mass-weighted damping.
    static func bloomFromCenter(
        _ segment: RingsChartLayout.Segment,
        progress: Double,
        mass: Double = 0.5
    ) -> AnimatedSegment {
        let t = clamp(progress)
        if t >= 0.9999 {
            return AnimatedSegment(segment: segment, opacity: 1, labelOpacity: 1)
        }

        let stagger = min(Double(segment.depth) * 0.08, 0.30)
        let localT = clamp((t - stagger) / max(1.0 - stagger, 0.001))
        let segMass = segment.depth == 0 ? mass : max(massFactor(forBytes: segment.size), mass * 0.6)
        let radial = criticallyDamped(localT, mass: segMass)
        let angular = criticallyDamped(localT, mass: segMass * 0.85)

        if segment.depth == 0 {
            let scaledOuter = segment.outerRadius * CGFloat(0.24 + 0.76 * radial)
            let morphed = segment.placed(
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
        let currentSweep = segment.sweep * (0.62 + 0.38 * angular)
        let morphed = segment.placed(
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

    /// Expands a hovered or focused segment gently outward like a machined dial detent.
    static func hoveredGeometry(
        _ segment: RingsChartLayout.Segment,
        liftProgress: Double
    ) -> RingsChartLayout.Segment {
        let lift = CGFloat(easeOutCubic(clamp(liftProgress)))
        let expansion = segment.depth == 0 ? centerHoverLiftPoints * lift : hoverLiftPoints * lift
        return segment.placed(
                startAngle: segment.startAngle,
            sweep: segment.sweep,
            innerRadius: segment.innerRadius,
            outerRadius: segment.outerRadius + expansion
        )
    }

    static func rotated(_ segment: RingsChartLayout.Segment, by angle: Double) -> RingsChartLayout.Segment {
        guard abs(angle) > 0.00001, segment.depth > 0 else { return segment }
        return segment.placed(
                startAngle: segment.startAngle + angle,
            sweep: segment.sweep,
            innerRadius: segment.innerRadius,
            outerRadius: segment.outerRadius
        )
    }
}
