import Foundation

/// One spring step, solved exactly, so the motion does not change with the frame rate.
struct DialSpring: Equatable, Sendable {
    var value: Double
    var velocity: Double = 0
    var target: Double

    init(_ value: Double, target: Double? = nil) {
        self.value = value
        self.target = target ?? value
    }

    /// The decay of one critically damped step. Compute it once and share it across many springs.
    struct Step: Sendable {
        let omega: Double
        let dt: Double
        let decay: Double

        init(omega: Double, dt: Double) {
            self.omega = omega
            self.dt = dt
            decay = exp(-omega * dt)
        }
    }

    /// Chases the target without overshoot from rest, and keeps its velocity when the target moves.
    mutating func advance(_ step: Step) {
        let offset = value - target
        let carry = velocity + step.omega * offset
        value = target + (offset + carry * step.dt) * step.decay
        velocity = (velocity - step.omega * carry * step.dt) * step.decay
    }

    /// Springs back past the target once or twice. `damping` is below 1.
    mutating func advanceUnderdamped(omega: Double, damping: Double, dt: Double) {
        let damped = omega * (1 - damping * damping).squareRoot()
        let offset = value - target
        let sine = (velocity + damping * omega * offset) / damped
        let decay = exp(-damping * omega * dt)
        let c = cos(damped * dt)
        let s = sin(damped * dt)
        let next = decay * (offset * c + sine * s)
        velocity = decay * ((sine * damped - damping * omega * offset) * c
            - (offset * damped + damping * omega * sine) * s)
        value = target + next
    }

    mutating func snap() {
        value = target
        velocity = 0
    }

    /// Lands on the target when it is close and slow enough. Returns true once at rest.
    @discardableResult
    mutating func settle(within epsilon: Double) -> Bool {
        guard abs(value - target) < epsilon, abs(velocity) < epsilon * 6 else { return false }
        snap()
        return true
    }
}
