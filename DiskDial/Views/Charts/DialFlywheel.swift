import CoreGraphics
import Foundation

/// Pure, deterministic safe-tumbler flywheel physics, seam detent wells, crossing sweep,
/// mechanical 12 o'clock pawl deflection, and gesture release velocity tracking.
struct DialFlywheel: Equatable, Sendable {
    static let fixedStep: Double = 1.0 / 120.0
    static let maxFrameDt: Double = 0.05
    static let maxAngularVelocity: Double = 12.0
    static let stopVelocityThreshold: Double = RingsChartMotion.inertiaStopThreshold
    static let captureVelocityThreshold: Double = 0.22
    static let captureStiffness: Double = 24.0
    static let maxCaptureDuration: Double = 0.35
    static let captureStopEpsilon: Double = 0.0005
    /// Tiny offset past a seam boundary so settled capture never balances on a floating-point knife-edge.
    static let seamSettleEpsilon: Double = 0.0008
    static let maxDetentLag: Double = 0.6 * .pi / 180.0
    static let wheelImpulseGain: Double = 0.55

    struct SeamCrossing: Equatable, Sendable {
        let seam: RingsChartLayout.SeamDetent
        /// `+1` when rotation increases (clockwise), `-1` when rotation decreases (counter-clockwise).
        let direction: Double
        /// Mass factor (`0...1`) of the wedge entering beneath the 12 o'clock pawl.
        let enteringMass: Double
        /// Angular speed magnitude (rad/s) at crossing time.
        let speed: Double
    }

    struct CaptureState: Equatable, Sendable {
        let targetRotation: Double
        let initialOffset: Double
        let initialVelocity: Double
        var elapsed: Double
    }

    private(set) var rotation: Double = 0
    private(set) var angularMomentum: Double = 0
    private(set) var inertia: Double = 1.0
    private(set) var detentLag: Double = 0
    private(set) var capture: CaptureState?
    private var stepAccumulator: Double = 0
    private var lastMotionDirection: Double = 1

    var angularVelocity: Double {
        guard inertia > 0 else { return 0 }
        return angularMomentum / inertia
    }

    /// Authoritative angle rendered and hit-tested on screen (includes subtle bounded lag during hand drag).
    var visualRotation: Double {
        rotation + detentLag
    }

    var isCoasting: Bool {
        capture != nil || abs(angularVelocity) >= Self.stopVelocityThreshold
    }

    var isMoving: Bool {
        isCoasting || abs(detentLag) > 0.0001
    }

    mutating func configure(inertia: Double) {
        self.inertia = max(inertia, 0.65)
        clampMomentum()
    }

    mutating func resetToCanonical(inertia: Double? = nil) {
        if let inertia {
            self.inertia = max(inertia, 0.65)
        }
        rotation = 0
        angularMomentum = 0
        detentLag = 0
        capture = nil
        stepAccumulator = 0
    }

    /// Sets an exact rotation (e.g. during programmatic `spinToHighlight` or Reduce Motion snap)
    /// without engaging detent capture.
    mutating func setRotation(_ angle: Double) {
        rotation = angle
        angularMomentum = 0
        detentLag = 0
        capture = nil
        stepAccumulator = 0
    }

    /// Interrupts any coast or capture and commits the visible angle so hand input starts cleanly.
    mutating func cancelCoast() {
        rotation = visualRotation
        angularMomentum = 0
        detentLag = 0
        capture = nil
        stepAccumulator = 0
    }

    /// Applies direct hand rotation (bezel drag, two-finger twist, or precise trackpad scrub)
    /// with subtle, bounded mechanical resistance near heavy seams (`<= 0.6°`).
    @discardableResult
    mutating func applyDirectDelta(
        _ deltaRadians: Double,
        dt: Double,
        detents: [RingsChartLayout.SeamDetent],
        reduceMotion: Bool = false
    ) -> [SeamCrossing] {
        guard deltaRadians.isFinite, abs(deltaRadians) > 0 else { return [] }
        let prevVisual = visualRotation
        capture = nil
        angularMomentum = 0
        stepAccumulator = 0
        rotation += deltaRadians
        lastMotionDirection = deltaRadians >= 0 ? 1 : -1

        if reduceMotion || detents.isEmpty {
            detentLag = 0
        } else {
            let torque = detentTorque(at: rotation, detents: detents)
            // Bounded tactile compliance: climbing out of a heavy seam slightly lags visual rotation
            // by at most 0.6° so the dial stays firmly attached to the hand.
            let targetLag = RingsChartMotion.clamp(torque * 0.0022, min: -Self.maxDetentLag, max: Self.maxDetentLag)
            let blend = RingsChartMotion.clamp(max(dt, 0.008) * 28.0)
            detentLag += (targetLag - detentLag) * blend
        }

        let nextVisual = visualRotation
        let speed = min(abs(deltaRadians) / max(dt, 0.008), Self.maxAngularVelocity)
        return Self.detectCrossings(from: prevVisual, to: nextVisual, speed: speed, detents: detents)
    }

    /// Releases a direct gesture into a real mass-weighted flywheel coast.
    mutating func releaseCoast(velocity: Double, detents: [RingsChartLayout.SeamDetent], reduceMotion: Bool = false) {
        rotation = visualRotation
        detentLag = 0
        stepAccumulator = 0
        capture = nil

        guard !reduceMotion, velocity.isFinite else {
            angularMomentum = 0
            return
        }
        let clamped = RingsChartMotion.clamp(velocity, min: -Self.maxAngularVelocity, max: Self.maxAngularVelocity)
        if abs(clamped) >= Self.stopVelocityThreshold {
            lastMotionDirection = clamped >= 0 ? 1 : -1
            angularMomentum = clamped * inertia
        } else {
            angularMomentum = 0
            // If released nearly stationary inside a seam detent well, latch cleanly instead of straddling a crack.
            tryBeginCapture(detents: detents)
        }
    }

    /// Adds a signed impulse from a stepped mouse wheel click onto existing angular momentum,
    /// allowing repeated clicks to spin up the flywheel smoothly.
    mutating func applyWheelImpulse(deltaY: Double, reduceMotion: Bool = false) {
        guard deltaY.isFinite, abs(deltaY) > 0.0001 else { return }
        if capture != nil {
            rotation = visualRotation
            capture = nil
        }
        detentLag = 0
        if reduceMotion {
            let step = deltaY * (0.12 / max(inertia, 0.65))
            rotation += step
            angularMomentum = 0
            return
        }
        let impulse = deltaY * Self.wheelImpulseGain
        angularMomentum += impulse
        clampMomentum()
        if abs(angularVelocity) >= Self.stopVelocityThreshold {
            lastMotionDirection = angularVelocity >= 0 ? 1 : -1
        }
    }

    /// Advances flywheel inertia, detent wells, and dead-stop capture using fixed 120 Hz substeps.
    @discardableResult
    mutating func step(dt: TimeInterval, detents: [RingsChartLayout.SeamDetent]) -> [SeamCrossing] {
        let clampedDt = RingsChartMotion.clamp(dt, min: 0, max: Self.maxFrameDt)
        guard clampedDt > 0 else { return [] }

        var crossings: [SeamCrossing] = []

        if !isCoasting {
            if abs(detentLag) > 0.0001 {
                detentLag *= exp(-35.0 * clampedDt)
                if abs(detentLag) <= 0.0001 { detentLag = 0 }
            }
            return crossings
        }

        stepAccumulator += clampedDt
        while stepAccumulator >= Self.fixedStep {
            stepAccumulator -= Self.fixedStep
            let stepCrossings = integrateSubstep(dt: Self.fixedStep, detents: detents)
            crossings.append(contentsOf: stepCrossings)
            if !isCoasting {
                stepAccumulator = 0
                break
            }
        }
        return crossings
    }

    private mutating func integrateSubstep(
        dt: Double,
        detents: [RingsChartLayout.SeamDetent]
    ) -> [SeamCrossing] {
        let prevVisual = visualRotation

        if var cap = capture {
            cap.elapsed += dt
            let t = cap.elapsed
            let k = Self.captureStiffness
            let x = (cap.initialOffset + (cap.initialVelocity + k * cap.initialOffset) * t) * exp(-k * t)
            let v = (cap.initialVelocity - k * (cap.initialVelocity + k * cap.initialOffset) * t) * exp(-k * t)

            if abs(x) < Self.captureStopEpsilon || t >= Self.maxCaptureDuration {
                rotation = cap.targetRotation
                angularMomentum = 0
                detentLag = 0
                capture = nil
            } else {
                rotation = cap.targetRotation + x
                angularMomentum = v * inertia
                capture = cap
            }
            return Self.detectCrossings(
                from: prevVisual,
                to: visualRotation,
                speed: max(abs(angularVelocity), 0.15),
                detents: detents
            )
        }

        let omega = angularVelocity
        let dragTorque = -3.8 * omega - 0.12 * tanh(omega / 0.08)
        let wellTorque = detentTorque(at: rotation, detents: detents)
        let totalTorque = dragTorque + wellTorque

        angularMomentum += totalTorque * dt
        clampMomentum()
        let nextOmega = angularVelocity
        if abs(nextOmega) >= Self.stopVelocityThreshold {
            lastMotionDirection = nextOmega >= 0 ? 1 : -1
        }
        rotation += nextOmega * dt

        if abs(detentLag) > 0.0001 {
            detentLag *= exp(-35.0 * dt)
            if abs(detentLag) <= 0.0001 { detentLag = 0 }
        }

        let crossings = Self.detectCrossings(
            from: prevVisual,
            to: visualRotation,
            speed: abs(nextOmega),
            detents: detents
        )

        // Check low-speed detent capture or natural stop outside wells.
        if abs(nextOmega) < Self.captureVelocityThreshold {
            if !tryBeginCapture(detents: detents) && abs(nextOmega) < Self.stopVelocityThreshold {
                angularMomentum = 0
            }
        }

        return crossings
    }

    @discardableResult
    private mutating func tryBeginCapture(detents: [RingsChartLayout.SeamDetent]) -> Bool {
        guard let nearest = nearestDetentWell(at: rotation, detents: detents) else {
            return false
        }
        let seamTarget = nearest.seam.targetRotation
        // Offset target by a hairline inside the entering wedge so `topSegment(forRotation:)`
        // never sits on a floating-point boundary and never flickers.
        let travelSign = abs(angularVelocity) >= 0.005 ? (angularVelocity >= 0 ? 1.0 : -1.0) : lastMotionDirection
        let desiredWrapped = seamTarget + travelSign * Self.seamSettleEpsilon
        let delta = RingsChartMotion.shortestAngleDelta(from: rotation, to: desiredWrapped)
        let targetUnwrapped = rotation + delta
        let initialOffset = rotation - targetUnwrapped
        guard abs(initialOffset) > Self.captureStopEpsilon else {
            rotation = targetUnwrapped
            angularMomentum = 0
            capture = nil
            return true
        }
        // Clamp initial velocity strictly toward target so the critically-damped approach never overshoots.
        var v0 = angularVelocity
        if initialOffset > 0 {
            v0 = min(v0, 0)
        } else {
            v0 = max(v0, 0)
        }
        // Guarantee no crossing in x(t) = (x0 + (v0 + k*x0)*t)e^(-kt): require (v0 + k*x0) has same sign as x0.
        let k = Self.captureStiffness
        if initialOffset > 0 {
            v0 = max(v0, -k * initialOffset)
        } else {
            v0 = min(v0, -k * initialOffset)
        }
        capture = CaptureState(
            targetRotation: targetUnwrapped,
            initialOffset: initialOffset,
            initialVelocity: v0,
            elapsed: 0
        )
        return true
    }

    /// Mechanical detent restoring torque around the nearest depth-1 seam well (`0` outside all wells).
    func detentTorque(at angle: Double, detents: [RingsChartLayout.SeamDetent]) -> Double {
        guard let nearest = nearestDetentWell(at: angle, detents: detents) else { return 0 }
        let m = nearest.seam.maxMass
        let w = nearest.seam.wellRadius
        guard w > 1e-5 else { return 0 }
        return -(1.8 + 4.0 * m) * sin(.pi * nearest.displacement / w)
    }

    private func nearestDetentWell(
        at angle: Double,
        detents: [RingsChartLayout.SeamDetent]
    ) -> (seam: RingsChartLayout.SeamDetent, displacement: Double)? {
        var best: (seam: RingsChartLayout.SeamDetent, displacement: Double)?
        for seam in detents {
            let d = RingsChartMotion.shortestAngleDelta(from: seam.targetRotation, to: angle)
            if abs(d) < seam.wellRadius {
                if let current = best {
                    if abs(d) < abs(current.displacement) {
                        best = (seam, d)
                    }
                } else {
                    best = (seam, d)
                }
            }
        }
        return best
    }

    private mutating func clampMomentum() {
        let maxMomentum = Self.maxAngularVelocity * inertia
        angularMomentum = RingsChartMotion.clamp(angularMomentum, min: -maxMomentum, max: maxMomentum)
    }

    /// Sweeps an unwrapped angular interval `(from, to]` against sorted seam targets,
    /// returning every crossed seam in chronological travel order (handles wraparound and multi-seam frames).
    static func detectCrossings(
        from startAngle: Double,
        to endAngle: Double,
        speed: Double,
        detents: [RingsChartLayout.SeamDetent]
    ) -> [SeamCrossing] {
        let delta = endAngle - startAngle
        guard abs(delta) > 1e-9, !detents.isEmpty else { return [] }
        let twoPi = 2.0 * .pi
        let direction: Double = delta > 0 ? 1.0 : -1.0
        let absSpeed = abs(speed)

        struct Hit {
            let distanceFromStart: Double
            let crossing: SeamCrossing
        }

        var hits: [Hit] = []
        if delta > 0 {
            let kMin = Int(floor(startAngle / twoPi)) - 1
            let kMax = Int(ceil(endAngle / twoPi)) + 1
            for k in kMin...kMax {
                let base = Double(k) * twoPi
                for seam in detents {
                    let seamAngle = base + seam.targetRotation
                    if seamAngle > startAngle && seamAngle <= endAngle {
                        hits.append(Hit(
                            distanceFromStart: seamAngle - startAngle,
                            crossing: SeamCrossing(
                                seam: seam,
                                direction: direction,
                                enteringMass: seam.enteringMass(forDirection: direction),
                                speed: absSpeed
                            )
                        ))
                    }
                }
            }
        } else {
            let kMin = Int(floor(endAngle / twoPi)) - 1
            let kMax = Int(ceil(startAngle / twoPi)) + 1
            for k in kMin...kMax {
                let base = Double(k) * twoPi
                for seam in detents {
                    let seamAngle = base + seam.targetRotation
                    if seamAngle < startAngle && seamAngle >= endAngle {
                        hits.append(Hit(
                            distanceFromStart: startAngle - seamAngle,
                            crossing: SeamCrossing(
                                seam: seam,
                                direction: direction,
                                enteringMass: seam.enteringMass(forDirection: direction),
                                speed: absSpeed
                            )
                        ))
                    }
                }
            }
        }

        hits.sort { $0.distanceFromStart < $1.distanceFromStart }
        return hits.map(\.crossing)
    }
}

/// Critically-damped mechanical 12 o'clock index pawl that deflects `1°...3°` on seam crossings
/// and snaps back dead-stop with zero overshoot within 160 ms.
struct DialPawl: Equatable, Sendable {
    static let recoveryRate: Double = 55.0
    static let maxDuration: Double = 0.16
    static let minDeflectionDegrees: Double = 1.0
    static let maxDeflectionDegrees: Double = 3.0

    private(set) var initialDeflection: Double = 0
    private(set) var elapsed: Double = 0
    private(set) var isActive: Bool = false

    /// Current deflection angle in radians (`0` at rest).
    var angle: Double {
        guard isActive else { return 0 }
        let t = max(elapsed, 0)
        if t >= Self.maxDuration { return 0 }
        let k = Self.recoveryRate
        return initialDeflection * (1.0 + k * t) * exp(-k * t)
    }

    mutating func trigger(direction: Double, mass: Double, speed: Double, reduceMotion: Bool = false) {
        guard !reduceMotion else {
            reset()
            return
        }
        let dir = direction >= 0 ? 1.0 : -1.0
        let intensity = RingsChartMotion.clamp(0.6 * RingsChartMotion.clamp(mass) + 0.4 * RingsChartMotion.clamp(abs(speed) / 6.0))
        let degrees = Self.minDeflectionDegrees + (Self.maxDeflectionDegrees - Self.minDeflectionDegrees) * intensity
        let candidate = dir * degrees * (.pi / 180.0)
        // Coalesce rapid crossings instead of accumulating unboundedly.
        if isActive && abs(angle) > abs(candidate) && (angle * candidate > 0) {
            initialDeflection = angle
            elapsed = 0
        } else {
            initialDeflection = candidate
            elapsed = 0
            isActive = true
        }
    }

    mutating func step(dt: TimeInterval) {
        guard isActive else { return }
        elapsed += max(dt, 0)
        if elapsed >= Self.maxDuration {
            reset()
        }
    }

    mutating func reset() {
        initialDeflection = 0
        elapsed = 0
        isActive = false
    }
}

/// Estimates angular release velocity from recent unwrapped gesture samples (80 ms window, 100 ms staleness guard).
struct AngularVelocityTracker: Equatable, Sendable {
    static let sampleWindow: Double = 0.080
    static let staleThreshold: Double = 0.100

    struct Sample: Equatable, Sendable {
        let time: Double
        let angle: Double
    }

    private(set) var samples: [Sample] = []

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    mutating func record(angle: Double, at time: Double) {
        guard angle.isFinite, time.isFinite else { return }
        if let last = samples.last, time <= last.time {
            samples[samples.count - 1] = Sample(time: time, angle: angle)
        } else {
            samples.append(Sample(time: time, angle: angle))
        }
        let cutoff = time - Self.sampleWindow
        while samples.count > 2, let first = samples.first, first.time < cutoff {
            samples.removeFirst()
        }
    }

    func releaseVelocity(at now: Double) -> Double {
        guard let newest = samples.last, samples.count >= 2 else { return 0 }
        guard now - newest.time <= Self.staleThreshold else { return 0 }
        let cutoff = newest.time - Self.sampleWindow
        let oldest = samples.first(where: { $0.time >= cutoff }) ?? samples[0]
        let dt = newest.time - oldest.time
        guard dt > 0.002 else { return 0 }
        let raw = (newest.angle - oldest.angle) / dt
        return RingsChartMotion.clamp(raw, min: -DialFlywheel.maxAngularVelocity, max: DialFlywheel.maxAngularVelocity)
    }
}
