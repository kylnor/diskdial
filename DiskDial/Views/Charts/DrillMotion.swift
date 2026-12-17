import Foundation

/// Drives a `DrillCamera` between 0 and 1 with the weight of the folder.
///
/// The target is first passed through a short lag, so a heavy folder has to be broken loose before
/// it sweeps. Before that it can be held for a moment, like a tumbler that has not given yet.
/// Turning back halfway keeps the current speed and bends it the other way.
struct DrillMotion: Equatable, Sendable {
    private(set) var progress: Double
    private(set) var speed: Double = 0
    private(set) var target: Double
    private var pull: Double
    let mass: Double
    /// Seconds left before the folder breaks loose.
    private var hold: Double
    var isHurried = false {
        didSet { if isHurried { hold = 0 } }
    }

    /// `mass` runs from 0 for a megabyte to 1 for a hundred gigabytes.
    init(opening: Bool, mass: Double, hold: Double = 0) {
        self.mass = RingsChartMotion.clamp(mass)
        self.hold = max(hold, 0)
        progress = opening ? 0 : 1
        pull = progress
        target = opening ? 1 : 0
    }

    var omega: Double { (15 - 6.2 * mass) * (isHurried ? 2.2 : 1) }
    private var lag: Double { (0.022 + 0.075 * mass) / (isHurried ? 2.2 : 1) }

    var isHeld: Bool { hold > 0 }
    var isDone: Bool { progress == target && speed == 0 }

    /// How far along the current direction is, from 0 to 1.
    var completion: Double { target > 0.5 ? progress : 1 - progress }

    /// Speed compared with the fastest this folder moves from rest. The sign follows `progress`.
    var relativeSpeed: Double { speed / (omega / M_E) }

    mutating func reverse() {
        target = 1 - target
        hold = 0
    }

    mutating func advance(dt: Double) {
        guard !isDone else { return }
        var remaining = dt
        if hold > 0 {
            remaining = dt - hold
            hold = remaining > -1e-9 ? 0 : -remaining
        }
        while remaining > 1e-9 {
            let h = min(remaining, 1.0 / 240.0)
            remaining -= h
            pull += (target - pull) * (1 - exp(-h / lag))
            var spring = DialSpring(progress, target: pull)
            spring.velocity = speed
            spring.advance(DialSpring.Step(omega: omega, dt: h))
            progress = spring.value
            speed = spring.velocity
        }
        if progress <= 0 || progress >= 1 {
            progress = RingsChartMotion.clamp(progress)
            speed = 0
        }
        if abs(progress - target) < 4e-4, abs(speed) < 0.02 {
            progress = target
            pull = target
            speed = 0
        }
    }
}

/// The whole dial hanging on its axle. A moving folder pulls its side down and the dial rocks back.
struct DialSway: Equatable, Sendable {
    /// Largest tilt for the heaviest folder, in radians.
    static let reach = 0.115
    static let pressReach = 0.04

    private var spring = DialSpring(0)
    private(set) var mass = 0.0

    var angle: Double { spring.value }
    var isMoving: Bool { spring.value != 0 || spring.velocity != 0 || spring.target != 0 }
    private var omega: Double { 14 - 5 * mass }

    /// The side a wedge pulls on: positive turns the dial clockwise.
    static func pull(screenAngle: Double, turning: Double) -> Double {
        let side = cos(screenAngle)
        guard abs(side) < 0.35 else { return side }
        return abs(side) < 0.05 ? (turning < 0 ? -0.35 : 0.35) : (side < 0 ? -0.35 : 0.35)
    }

    /// Leans under a pressed wedge. `amount` is 0 to 1.
    mutating func lean(pull: Double, mass: Double, amount: Double) {
        if amount > 0 { self.mass = mass }
        spring.target = pull * mass * amount * Self.pressReach
    }

    /// Pushes while a folder travels. `relativeSpeed` is the speed of the drill, 1 at its fastest.
    mutating func push(pull: Double, mass: Double, relativeSpeed: Double, dt: Double) {
        self.mass = mass
        spring.velocity += pull * mass * Self.reach * relativeSpeed * omega * omega * dt
    }

    mutating func advance(dt: Double) {
        guard isMoving else { return }
        spring.advanceUnderdamped(omega: omega, damping: 0.52, dt: dt)
        if spring.target == 0 { spring.settle(within: 0.00012) }
    }

    mutating func reset() {
        spring = DialSpring(0)
    }
}
