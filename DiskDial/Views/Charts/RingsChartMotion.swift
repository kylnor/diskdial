import CoreGraphics
import Foundation

enum RingsChartMotion {
    static let minDuration: Double = 0.24
    static let maxDuration: Double = 0.72
    static let morphDuration: Double = 0.36
    static let hoverLiftDuration: Double = 0.16
    static let hoverLiftPoints: CGFloat = 4.0
    static let centerHoverLiftPoints: CGFloat = 2.0
    static let inertiaStopThreshold: Double = 0.035

    enum TransitionKind: Equatable {
        case none
        case centerBloom(mass: Double, duration: Double)
        case morph(previous: RingsChartLayout.Layout, duration: Double)
        case drillIn(previous: RingsChartLayout.Layout, anchor: RingsChartLayout.Segment, previousRotation: Double, mass: Double, duration: Double)
        case drillOut(previous: RingsChartLayout.Layout, targetAnchor: RingsChartLayout.Segment, previousRotation: Double, mass: Double, duration: Double)

        var duration: Double {
            switch self {
            case .none: 0
            case .centerBloom(_, let duration): duration
            case .morph(_, let duration): duration
            case .drillIn(_, _, _, _, let duration): duration
            case .drillOut(_, _, _, _, let duration): duration
            }
        }

        var mass: Double {
            switch self {
            case .none: 0
            case .centerBloom(let mass, _): mass
            case .morph: 0.45
            case .drillIn(_, _, _, let mass, _): mass
            case .drillOut(_, _, _, let mass, _): mass
            }
        }
    }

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

    /// Scales transition duration from ~240ms for small MB items up to ~720ms for heavy multi-GB wedges.
    static func weightedDuration(forBytes bytes: Int64, share: Double = 1.0) -> Double {
        let weight = clamp(massFactor(forBytes: bytes) * 0.78 + clamp(share) * 0.22)
        return minDuration + (maxDuration - minDuration) * weight
    }

    /// Rotational safe-tumbler wind/unwind torque excursion (6° for light MB folders up to 24° for heavy GB folders).
    static func tumblerWindAngle(mass: Double) -> Double {
        let degrees = 6.0 + 18.0 * clamp(mass)
        return degrees * (.pi / 180.0)
    }

    /// Zero-at-endpoints rotational torque wave for bezel and wedges during drill-in (+1) and drill-out (-1).
    static func transitionTwist(progress: Double, mass: Double, direction: Double) -> Double {
        let t = clamp(progress)
        if t <= 0 || t >= 1 { return 0 }
        let eased = criticallyDamped(t, mass: mass)
        return direction * tumblerWindAngle(mass: mass) * sin(.pi * eased) * (1.0 - 0.35 * eased)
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

    static func classifyTransition(
        from previous: RingsChartLayout.Layout?,
        to next: RingsChartLayout.Layout,
        previousRotation: Double = 0
    ) -> TransitionKind {
        let nextRootBytes = next.segments.first?.size ?? 0
        guard let previous,
              let previousRoot = previous.segments.first,
              let nextRoot = next.segments.first else {
            let mass = massFactor(forBytes: nextRootBytes)
            let duration = weightedDuration(forBytes: nextRootBytes, share: 0.85)
            return .centerBloom(mass: mass, duration: duration)
        }
        if previousRoot.path == nextRoot.path {
            if previous.segments == next.segments && previous.freeBytes == next.freeBytes {
                return .none
            }
            return .morph(previous: previous, duration: morphDuration)
        }
        if let anchor = previous.segments.first(where: { $0.depth >= 1 && $0.path == nextRoot.path }) {
            let mass = massFactor(forBytes: anchor.size)
            let duration = weightedDuration(forBytes: anchor.size, share: anchor.fractionOfRoot)
            let visualAnchor = withGeometry(
                anchor,
                startAngle: RingsChartLayout.normalizedAngle(anchor.startAngle + previousRotation),
                sweep: anchor.sweep,
                innerRadius: anchor.innerRadius,
                outerRadius: anchor.outerRadius
            )
            return .drillIn(previous: previous, anchor: visualAnchor, previousRotation: previousRotation, mass: mass, duration: duration)
        }
        if let targetAnchor = next.segments.first(where: { $0.depth >= 1 && $0.path == previousRoot.path }) {
            let mass = massFactor(forBytes: targetAnchor.size)
            let duration = weightedDuration(forBytes: targetAnchor.size, share: targetAnchor.fractionOfRoot)
            return .drillOut(previous: previous, targetAnchor: targetAnchor, previousRotation: previousRotation, mass: mass, duration: duration)
        }
        let mass = massFactor(forBytes: nextRootBytes)
        let duration = weightedDuration(forBytes: nextRootBytes, share: 0.85)
        return .centerBloom(mass: mass, duration: duration)
    }

    /// Smoothly morphs matching segments between two layouts of the same root (eliminates jerky live-scan jumps).
    static func morphFrames(
        from previous: RingsChartLayout.Layout,
        to next: RingsChartLayout.Layout,
        progress: Double
    ) -> [AnimatedSegment] {
        let t = clamp(progress)
        if t >= 0.9999 {
            return next.segments.map { AnimatedSegment(segment: $0, opacity: 1, labelOpacity: 1) }
        }
        let eased = criticallyDamped(t, mass: 0.42)
        let prevByPath = Dictionary(
            previous.segments.map { ($0.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let nextPaths = Set(next.segments.map(\.path))

        var frames: [AnimatedSegment] = []
        frames.reserveCapacity(next.segments.count + 4)

        // Smoothly retire displaced wedges instead of popping them off screen.
        let fadeOut = 1.0 - smoothstep(0.0, 0.58, t)
        if fadeOut > 0.01 {
            for old in previous.segments where old.depth > 0 && !nextPaths.contains(old.path) {
                let shrunkSweep = old.sweep * (1.0 - 0.55 * eased)
                let mid = old.startAngle + old.sweep / 2
                let morphed = withGeometry(
                    old,
                    startAngle: mid - shrunkSweep / 2,
                    sweep: shrunkSweep,
                    innerRadius: old.innerRadius,
                    outerRadius: old.outerRadius
                )
                frames.append(AnimatedSegment(
                    segment: morphed,
                    opacity: fadeOut,
                    labelOpacity: fadeOut * 0.5
                ))
            }
        }

        // Smoothly glide existing wedges and gently grow newly discovered ones.
        for seg in next.segments {
            if let old = prevByPath[seg.path] {
                if seg.depth == 0 {
                    let interpSize = Int64((Double(old.size) + Double(seg.size - old.size) * eased).rounded())
                    let morphed = RingsChartLayout.Segment(
                        path: seg.path, name: seg.name, size: interpSize,
                        kind: seg.kind, depth: seg.depth,
                        fractionOfRoot: seg.fractionOfRoot,
                        hasHiddenChildren: seg.hasHiddenChildren,
                        startAngle: seg.startAngle, sweep: seg.sweep,
                        innerRadius: 0, outerRadius: lerp(old.outerRadius, seg.outerRadius, eased),
                        colorPosition: seg.colorPosition
                    )
                    frames.append(AnimatedSegment(segment: morphed, opacity: 1, labelOpacity: 1))
                } else {
                    let startDelta = shortestAngleDelta(from: old.startAngle, to: seg.startAngle)
                    let startAngle = old.startAngle + startDelta * eased
                    let sweep = lerp(old.sweep, seg.sweep, eased)
                    let inner = lerp(old.innerRadius, seg.innerRadius, eased)
                    let outer = max(inner, lerp(old.outerRadius, seg.outerRadius, eased))
                    let morphed = withGeometry(
                        seg,
                        startAngle: startAngle,
                        sweep: sweep,
                        innerRadius: inner,
                        outerRadius: outer
                    )
                    frames.append(AnimatedSegment(segment: morphed, opacity: 1, labelOpacity: 1))
                }
            } else if seg.depth == 0 {
                frames.append(AnimatedSegment(segment: seg, opacity: 1, labelOpacity: 1))
            } else {
                let mid = seg.startAngle + seg.sweep / 2
                let grownSweep = seg.sweep * (0.25 + 0.75 * eased)
                let morphed = withGeometry(
                    seg,
                    startAngle: mid - grownSweep / 2,
                    sweep: grownSweep,
                    innerRadius: seg.innerRadius,
                    outerRadius: lerp(seg.innerRadius, seg.outerRadius, eased)
                )
                frames.append(AnimatedSegment(
                    segment: morphed,
                    opacity: smoothstep(0.05, 0.75, t),
                    labelOpacity: smoothstep(0.55, 1.0, t)
                ))
            }
        }
        return frames
    }

    /// Captures the currently displayed interpolated geometry mid-morph so back-to-back scan snapshots
    /// retarget smoothly without ever snapping backward.
    static func morphSnapshotLayout(
        from previous: RingsChartLayout.Layout,
        to next: RingsChartLayout.Layout,
        progress: Double
    ) -> RingsChartLayout.Layout {
        let frames = morphFrames(from: previous, to: next, progress: progress)
        let snapshotSegments = frames.filter { $0.opacity > 0.15 }.map(\.segment)
        return RingsChartLayout.Layout(
            center: next.center,
            ringThickness: next.ringThickness,
            maxRadius: next.maxRadius,
            freeBytes: next.freeBytes,
            segments: snapshotSegments.isEmpty ? next.segments : snapshotSegments,
            seamDetents: next.seamDetents,
            rotationalInertia: next.rotationalInertia
        )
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

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat {
        a + (b - a) * CGFloat(t)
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
        let currentSweep = segment.sweep * (0.62 + 0.38 * angular)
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

    /// Interpolates an incoming segment winding smoothly open out of the clicked `anchor` wedge
    /// with mass-weighted rotational gravitas.
    static func drillInIncoming(
        _ segment: RingsChartLayout.Segment,
        from anchor: RingsChartLayout.Segment,
        progress: Double,
        mass: Double = 0.5
    ) -> AnimatedSegment {
        let t = clamp(progress)
        if t >= 0.9999 {
            return AnimatedSegment(segment: segment, opacity: 1, labelOpacity: 1)
        }

        let angularEased = criticallyDamped(t, mass: mass)
        let targetOrigin = anchor.startAngle > .pi ? 2.0 * .pi : 0.0
        let twist = transitionTwist(progress: t, mass: mass, direction: 1.0)
        let currentOrigin = lerp(anchor.startAngle, targetOrigin, angularEased) + twist
        let currentSpan = lerp(anchor.sweep, 2.0 * .pi, angularEased)

        if segment.depth == 0 {
            let hubT = criticallyDamped(clamp((t - 0.05) / 0.95), mass: mass)
            let outer = lerp(segment.outerRadius * 0.36, segment.outerRadius, hubT)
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

        let depthDelay = min(Double(segment.depth - 1) * 0.07, 0.28)
        let depthLocal = clamp((t - depthDelay) / max(1.0 - depthDelay, 0.001))
        let radialEased = criticallyDamped(depthLocal, mass: mass)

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

    /// Outgoing parent siblings sweeping radially outward as the clicked wedge commands the full dial.
    static func drillInOutgoing(
        _ segment: RingsChartLayout.Segment,
        anchorPath: String,
        progress: Double,
        mass: Double = 0.5
    ) -> AnimatedSegment? {
        guard segment.path != anchorPath else { return nil }
        let t = clamp(progress)
        let fadeWindow = clamp(t / 0.52)
        let opacity = 1.0 - easeInCubic(fadeWindow)
        guard opacity > 0.01 else { return nil }

        let eased = criticallyDamped(t, mass: mass)
        let drift: CGFloat = segment.depth == 0 ? 0 : CGFloat(eased) * 16.0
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
            labelOpacity: opacity * 0.55
        )
    }

    /// Previous child chart unwinding symmetrically in reverse back into its exact `targetAnchor` wedge.
    /// Stays crisp and opaque until physically seated inside the slot, then cross-dissolves seamlessly.
    static func drillOutOutgoing(
        _ segment: RingsChartLayout.Segment,
        into targetAnchor: RingsChartLayout.Segment,
        progress: Double,
        mass: Double = 0.5
    ) -> AnimatedSegment? {
        let t = clamp(progress)
        // Stay solid through the entire physical unwind; cross-fade only in the final seating window.
        let opacity = segment.depth == 1
            ? (1.0 - smoothstep(0.84, 1.0, t))
            : (1.0 - smoothstep(0.42, 0.80, t))
        guard opacity > 0.01 else { return nil }

        let eased = criticallyDamped(t, mass: mass)
        let startOrigin = targetAnchor.startAngle > .pi ? 2.0 * .pi : 0.0
        let reverseTwist = transitionTwist(progress: t, mass: mass, direction: -1.0)
        let currentOrigin = lerp(startOrigin, targetAnchor.startAngle, eased) + reverseTwist
        let currentSpan = lerp(2.0 * .pi, targetAnchor.sweep, eased)

        if segment.depth == 0 {
            let outer = lerp(segment.outerRadius, targetAnchor.innerRadius * 0.42, eased)
            let morphed = withGeometry(
                segment,
                startAngle: 0,
                sweep: 2.0 * .pi,
                innerRadius: 0,
                outerRadius: max(1, outer)
            )
            return AnimatedSegment(
                segment: morphed,
                opacity: 1.0 - smoothstep(0.0, 0.42, t),
                labelOpacity: 0
            )
        }

        // Outer depth rings retract slightly earlier (exact mirror of drillIn's staggered bloom).
        let depthLead = min(Double(segment.depth - 1) * 0.06, 0.24)
        let radialT = clamp(t / max(1.0 - depthLead, 0.35))
        let radialEased = criticallyDamped(radialT, mass: mass)

        let startFraction = segment.startAngle / (2.0 * .pi)
        let sweepFraction = segment.sweep / (2.0 * .pi)
        let startAngle = currentOrigin + currentSpan * startFraction
        let sweep = currentSpan * sweepFraction
        let toInner: CGFloat = segment.depth == 1 ? targetAnchor.innerRadius : targetAnchor.outerRadius
        let toOuter: CGFloat = targetAnchor.outerRadius
        let inner = lerp(segment.innerRadius, toInner, radialEased)
        let outer = max(inner, lerp(segment.outerRadius, toOuter, radialEased))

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
            labelOpacity: 1.0 - smoothstep(0.0, 0.32, t)
        )
    }

    /// Parent layout gliding symmetrically inward from outer orbit as the child dial unwinds into `targetAnchor`.
    static func drillOutIncoming(
        _ segment: RingsChartLayout.Segment,
        progress: Double,
        mass: Double = 0.5,
        targetAnchorPath: String? = nil
    ) -> AnimatedSegment {
        let t = clamp(progress)
        if t >= 0.9999 {
            return AnimatedSegment(segment: segment, opacity: 1, labelOpacity: 1)
        }
        let eased = criticallyDamped(t, mass: mass)

        if segment.depth == 0 {
            let hubScale = 0.72 + 0.28 * eased
            let morphed = withGeometry(
                segment,
                startAngle: segment.startAngle,
                sweep: segment.sweep,
                innerRadius: 0,
                outerRadius: segment.outerRadius * CGFloat(hubScale)
            )
            return AnimatedSegment(
                segment: morphed,
                opacity: smoothstep(0.18, 0.72, t),
                labelOpacity: smoothstep(0.58, 0.96, t)
            )
        }

        // Hold back the destination anchor wedge until the unwinding child seats into it (no ghost overlap).
        if let targetAnchorPath, segment.path == targetAnchorPath {
            return AnimatedSegment(
                segment: segment,
                opacity: smoothstep(0.76, 0.96, t),
                labelOpacity: smoothstep(0.82, 1.0, t)
            )
        }

        // Siblings glide smoothly inward from their outer orbit (exact physical mirror of drillInOutgoing).
        let drift: CGFloat = CGFloat(1.0 - eased) * 16.0
        let morphed = withGeometry(
            segment,
            startAngle: segment.startAngle,
            sweep: segment.sweep,
            innerRadius: segment.innerRadius + drift,
            outerRadius: segment.outerRadius + drift
        )
        return AnimatedSegment(
            segment: morphed,
            opacity: smoothstep(0.12, 0.76, t),
            labelOpacity: smoothstep(0.62, 1.0, t)
        )
    }

    /// Expands a hovered or focused segment gently outward like a machined dial detent.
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

    static func rotated(_ segment: RingsChartLayout.Segment, by angle: Double) -> RingsChartLayout.Segment {
        guard abs(angle) > 0.00001, segment.depth > 0 else { return segment }
        return withGeometry(
            segment,
            startAngle: segment.startAngle + angle,
            sweep: segment.sweep,
            innerRadius: segment.innerRadius,
            outerRadius: segment.outerRadius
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
