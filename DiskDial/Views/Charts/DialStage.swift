import CoreGraphics
import Foundation

/// Everything on the dial that moves, stepped once per display frame by a single clock.
@MainActor
final class DialStage {
    enum Event {
        case crossings([DialFlywheel.SeamCrossing])
        /// A clicked folder gave way and starts to move.
        case brokeLoose(mass: Double, direction: Double)
        case landed(mass: Double, direction: Double)
        case changedFolder
    }

    struct Frame {
        var items: [DialItem]
        /// Wedges as they are shown, without the turn of the dial.
        var layout: RingsChartLayout.Layout
        var rotation: Double
        var pawlAngle: Double
        var hoverLift: Double
        var isDrilling: Bool
        /// Clicked, and not moving yet.
        var isHeld: Bool
    }

    private struct Drill {
        /// The end being left. `dial` is the end being entered.
        var other: LiveDial
        var opening: Bool
        var anchorPath: String
        var lastAnchor: DrillCamera.Anchor
        /// Dial rotation at the end being left.
        var otherRotation: Double
        var motion: DrillMotion
        var pull: Double
        var hasBrokenLoose = false
        var hasLanded = false
    }

    private struct Press {
        /// How long a click waits for its folder to arrive before it lets go again.
        static let patience = 0.4

        var path: String
        var isHub: Bool
        var mass: Double
        var pull: Double
        var depth = DialSpring(0)
        /// Seconds since the click, until the folder starts to open.
        var sinceClick: Double?
    }

    private struct Spin {
        var from: Double
        var to: Double
        var elapsed = 0.0
        var duration: Double
        var mass: Double
    }

    private struct Bloom {
        var elapsed = 0.0
        var duration: Double
        var mass: Double
    }

    private struct Destination {
        var root: ChartItem
        var freeBytes: Int64?
        var isLive: Bool
    }

    var flywheel = DialFlywheel()
    var pawl = DialPawl()
    private(set) var settledLayout: RingsChartLayout.Layout?
    private(set) var events: [Event] = []

    private var side: CGFloat = 0
    private var dial: LiveDial?
    private var drill: Drill?
    private var queued: Destination?
    private var press: Press?
    private var sway = DialSway()
    private var spin: Spin?
    private var bloom: Bloom?
    private var hoverElapsed = RingsChartMotion.hoverLiftDuration
    /// Where each folder on the way here was left turned to.
    private var restRotations: [String: Double] = [:]
    private var shownLayout: RingsChartLayout.Layout?
    private var lastTick: Date?
    private var hasFollowUp = false
    private var awakeUntil: TimeInterval = 0

    private var size: CGSize { CGSize(width: side, height: side) }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - State the view asks about

    var isDrilling: Bool { drill != nil }
    var isHeld: Bool { drill?.motion.isHeld == true }
    var isSpinning: Bool { spin != nil }
    var isRearranging: Bool { dial?.isMoving == true || flywheel.isMoving || spin != nil }
    var folderPath: String? { dial?.root.path }

    var needsFrames: Bool {
        drill != nil || bloom != nil || spin != nil || dial?.isMoving == true
            || flywheel.isMoving || pawl.isActive || sway.isMoving || press != nil
            || hoverElapsed < RingsChartMotion.hoverLiftDuration || now < awakeUntil
    }

    func stayAwake() {
        awakeUntil = now + 0.25
    }

    /// True once per frame, for the one caller that then reports back with `finishFollowUp()`.
    func claimFollowUp() -> Bool {
        defer { hasFollowUp = true }
        return !hasFollowUp
    }

    func finishFollowUp() {
        hasFollowUp = false
    }

    func takeEvents() -> [Event] {
        defer { events.removeAll() }
        return events
    }

    // MARK: - Folders

    /// Shows `root`. The same folder chases its new sizes, a related one opens or unwinds.
    func show(_ root: ChartItem, freeBytes: Int64?, isLive: Bool, animated: Bool) {
        guard animated, let dial else {
            let isFirst = dial == nil
            let keepsFolder = dial?.root.path == root.path
            replaceDial(LiveDial(root: root, freeBytes: freeBytes, isLive: isLive))
            drill = nil
            queued = nil
            sway.reset()
            press = nil
            if !keepsFolder { turnHome() }
            if isFirst, animated { startBloom(root) }
            return
        }
        let destination = Destination(root: root, freeBytes: freeBytes, isLive: isLive)

        if dial.root.path == root.path {
            queued = nil
            drill?.motion.isHurried = false
            self.dial?.retarget(root, freeBytes: freeBytes, isLive: isLive)
            refreshSettledLayout()
            return
        }
        if let drill {
            if drill.other.root.path == root.path {
                queued = nil
                turnBack()
                self.dial?.retarget(root, freeBytes: freeBytes, isLive: isLive, snapsNew: true)
                refreshSettledLayout()
            } else {
                // Finish this move quickly, by the shorter way, then carry on.
                if drill.opening, !Self.isInside(root.path, of: dial.root.path),
                   Self.isInside(root.path, of: drill.other.root.path) {
                    turnBack()
                }
                queued = destination
                self.drill?.motion.isHurried = true
            }
            return
        }
        travel(to: destination, from: dial)
    }

    func resize(to side: CGFloat) {
        guard side > 0, side != self.side else { return }
        self.side = side
        shownLayout = nil
        if dial != nil { refreshSettledLayout() }
    }

    private static func isInside(_ path: String, of folder: String) -> Bool {
        path != folder && path.hasPrefix(folder.directoryPrefix)
    }

    /// `holds` is false for a folder that was already waiting its turn.
    private func travel(to destination: Destination, from dial: LiveDial, holds: Bool = true) {
        spin = nil
        flywheel.cancelCoast()
        let root = destination.root
        let leaving = flywheel.visualRotation
        let opening = Self.isInside(root.path, of: dial.root.path)
        let closing = Self.isInside(dial.root.path, of: root.path)

        let next: LiveDial
        if opening {
            next = dial.opening(root, freeBytes: destination.freeBytes, isLive: destination.isLive)
        } else if closing {
            next = dial.closing(into: root, freeBytes: destination.freeBytes, isLive: destination.isLive)
        } else {
            next = LiveDial(root: root, freeBytes: destination.freeBytes, isLive: destination.isLive)
        }
        let outer = opening ? dial : next
        let innerPath = opening ? root.path : dial.root.path
        guard opening || closing,
              let anchor = DrillCamera.anchor(for: innerPath, in: outer.layout(in: size)) else {
            restRotations.removeAll()
            letGo()
            replaceDial(next)
            turnHome()
            startBloom(root)
            return
        }

        // The wedge travels the short way round to the far side of its own dial.
        let full = 2.0 * Double.pi
        let outerRotation: Double
        let innerRotation: Double
        if opening {
            restRotations[dial.root.path] = leaving
            outerRotation = leaving
            innerRotation = ((anchor.middle + leaving - .pi) / full).rounded() * full
        } else {
            let rest = restRotations[root.path] ?? 0
            innerRotation = leaving
            outerRotation = rest + ((.pi + leaving - anchor.middle - rest) / full).rounded() * full
        }
        bloom = nil
        let inner = opening ? next : dial
        let mass = RingsChartMotion.weight(
            bytes: inner.root.size, share: anchor.sweep / full
        )
        let pull = DialSway.pull(
            screenAngle: anchor.middle + outerRotation,
            turning: .pi + innerRotation - anchor.middle - outerRotation
        )
        // The beat counts from the click, however long the folder took to arrive.
        let hold = RingsChartMotion.catchDuration(mass: mass) - (press?.sinceClick ?? 0)
        drill = Drill(
            other: dial, opening: opening, anchorPath: innerPath, lastAnchor: anchor,
            otherRotation: leaving,
            motion: DrillMotion(opening: opening, mass: mass, hold: holds ? hold : 0),
            pull: pull
        )
        if holds, hold > 0 {
            var held = Press(path: innerPath, isHub: closing, mass: mass, pull: pull)
            if let press, press.path == held.path { held.depth = press.depth }
            held.depth.target = 1
            press = held
            sway.lean(pull: pull, mass: mass, amount: 1)
        }
        replaceDial(next)
        flywheel.setRotation(opening ? innerRotation : outerRotation)
        pawl.reset()
    }

    private func turnBack() {
        guard var drill, let current = dial else { return }
        spin = nil
        let rotation = flywheel.visualRotation
        replaceDial(drill.other)
        flywheel.setRotation(drill.otherRotation)
        drill.other = current
        drill.otherRotation = rotation
        drill.opening.toggle()
        drill.motion.reverse()
        drill.motion.isHurried = false
        // A folder that never moved has nothing to land.
        drill.hasLanded = !drill.hasBrokenLoose
        if drill.hasBrokenLoose {
            events.append(.brokeLoose(mass: drill.motion.mass, direction: drill.opening ? 1 : -1))
        }
        drill.hasBrokenLoose = true
        self.drill = drill
        letGo()
    }

    private func replaceDial(_ next: LiveDial) {
        dial = next
        refreshSettledLayout()
    }

    private func refreshSettledLayout() {
        shownLayout = nil
        guard let dial, side > 0 else { return }
        let layout = dial.layout(in: size, settled: true)
        settledLayout = layout
        flywheel.configure(inertia: layout.rotationalInertia)
    }

    private func turnHome() {
        spin = nil
        flywheel.resetToCanonical(inertia: settledLayout?.rotationalInertia)
        pawl.reset()
    }

    private func startBloom(_ root: ChartItem) {
        bloom = Bloom(
            duration: RingsChartMotion.weightedDuration(forBytes: root.size, share: 0.85),
            mass: RingsChartMotion.massFactor(forBytes: root.size)
        )
    }

    // MARK: - Touch

    /// A folder gives under the pointer, more the heavier it is, and the dial leans toward it.
    /// The hub gives too, straight down. Returns the weight of what was pressed.
    @discardableResult
    func pressFolder(at point: CGPoint) -> Double? {
        guard drill == nil, let layout = shown(),
              let touched = layout.segment(at: point, rotation: flywheel.visualRotation) else { return nil }
        // Small items have no wedge of their own to press, so the folder they are in gives.
        let path = touched.depth == 0 ? touched.path : touched.folderToOpen
        guard let segment = layout.segments.first(where: { $0.path == path }) else { return nil }
        let isHub = segment.depth == 0
        let middle = segment.startAngle + segment.sweep / 2 + flywheel.visualRotation
        var next = Press(
            path: segment.path, isHub: isHub,
            mass: RingsChartMotion.weight(bytes: segment.size, share: segment.sweep / (2 * .pi)),
            pull: isHub ? 0 : DialSway.pull(screenAngle: middle, turning: 1)
        )
        if let press, press.path == next.path { next.depth = press.depth }
        next.depth.target = 1
        press = next
        sway.lean(pull: next.pull, mass: next.mass, amount: 1)
        return next.mass
    }

    /// The pointer came up. A clicked folder stays down until it breaks loose.
    func releasePress() {
        guard press?.sinceClick == nil, !isHeld else { return }
        letGo()
    }

    /// The press became a click, so what is pressed stays down while its folder gets ready.
    func clickPress() {
        guard drill == nil, var press else { return }
        press.sinceClick = 0
        press.depth.target = 1
        self.press = press
        sway.lean(pull: press.pull, mass: press.mass, amount: 1)
    }

    private func letGo() {
        guard press != nil else { return }
        press?.sinceClick = nil
        press?.depth.target = 0
        sway.lean(pull: 0, mass: 0, amount: 0)
    }

    func startHoverLift(animated: Bool) {
        hoverElapsed = animated ? 0 : RingsChartMotion.hoverLiftDuration
    }

    /// Turns the dial until `path` sits under the pawl.
    func spin(to path: String, animated: Bool) -> Bool {
        guard let segment = settledLayout?.segments.first(where: { $0.path == path && $0.depth >= 1 }) else {
            return false
        }
        let current = flywheel.visualRotation
        let target = RingsChartMotion.rotationToAlignTop(for: segment, from: current)
        guard abs(target - current) > 0.02 else { return false }
        flywheel.cancelCoast()
        guard animated else {
            flywheel.setRotation(target)
            return true
        }
        spin = Spin(
            from: current, to: target,
            duration: RingsChartMotion.weightedDuration(
                forBytes: segment.size, share: segment.fractionOfRoot
            ),
            mass: RingsChartMotion.massFactor(forBytes: segment.size)
        )
        return true
    }

    func cancelSpin() {
        spin = nil
    }

    /// What is under `point` as drawn, in the middle of a move as well.
    func segment(at point: CGPoint) -> RingsChartLayout.Segment? {
        guard let layout = shown() else { return nil }
        guard drill != nil else {
            return layout.segment(at: point, rotation: flywheel.visualRotation)
        }
        let dx = point.x - layout.center.x
        let dy = point.y - layout.center.y
        let distance = hypot(dx, dy)
        let angle = RingsChartLayout.normalizedAngle(atan2(dy, dx) - shownRotation)
        return drillItems(in: layout).last { item in
            let segment = item.segment
            guard distance > segment.innerRadius, distance <= segment.outerRadius else {
                return segment.innerRadius == 0 && segment.outerRadius > 0 && distance == 0
            }
            return angle >= segment.startAngle && angle < segment.startAngle + segment.sweep
        }?.segment
    }

    func reset() {
        drill = nil
        queued = nil
        press = nil
        spin = nil
        bloom = nil
        sway.reset()
        pawl.reset()
        flywheel.cancelCoast()
        lastTick = nil
        events.removeAll()
    }

    // MARK: - Clock

    /// Moves everything to `date`. Calling it twice with the same date changes nothing.
    func advance(to date: Date) {
        guard let last = lastTick else {
            lastTick = date
            return
        }
        let elapsed = date.timeIntervalSince(last)
        guard elapsed > 0 else { return }
        lastTick = date
        // After a pause or a stall the motion picks up where it was instead of leaping ahead.
        step(dt: min(elapsed, 1.0 / 30.0))
    }

    func step(dt: Double) {
        hoverElapsed = min(hoverElapsed + dt, RingsChartMotion.hoverLiftDuration)
        if dial?.isMoving == true {
            dial?.advance(dt: dt)
            shownLayout = nil
        }
        stepSpin(dt: dt)
        let crossings = flywheel.step(dt: dt, detents: settledLayout?.seamDetents ?? [])
        if !crossings.isEmpty { events.append(.crossings(crossings)) }
        pawl.step(dt: dt)
        stepPress(dt: dt)
        stepDrill(dt: dt)
        sway.advance(dt: dt)
        if var bloom {
            bloom.elapsed += dt
            self.bloom = bloom.elapsed >= bloom.duration ? nil : bloom
        }
    }

    private func stepSpin(dt: Double) {
        guard var spin else { return }
        spin.elapsed += dt
        let progress = RingsChartMotion.progress(elapsed: spin.elapsed, duration: spin.duration)
        let previous = flywheel.visualRotation
        let next = progress >= 1 ? spin.to
            : spin.from + (spin.to - spin.from) * RingsChartMotion.criticallyDamped(progress, mass: spin.mass)
        let crossings = DialFlywheel.detectCrossings(
            from: previous, to: next, speed: abs(next - previous) / max(dt, 0.001),
            detents: settledLayout?.seamDetents ?? []
        )
        flywheel.setRotation(next)
        if !crossings.isEmpty { events.append(.crossings(crossings)) }
        self.spin = progress >= 1 ? nil : spin
    }

    private func stepPress(dt: Double) {
        if let waited = press?.sinceClick {
            press?.sinceClick = waited + dt
            if waited + dt > Press.patience { letGo() }
        }
        guard var press else { return }
        press.depth.advance(DialSpring.Step(omega: 34 - 14 * press.mass, dt: dt))
        if press.depth.settle(within: 0.002), press.depth.target == 0 {
            self.press = nil
        } else {
            self.press = press
        }
    }

    private func stepDrill(dt: Double) {
        guard var drill else { return }
        if drill.other.isMoving { drill.other.advance(dt: dt) }
        drill.motion.advance(dt: dt)
        if !drill.hasBrokenLoose, !drill.motion.isHeld {
            drill.hasBrokenLoose = true
            events.append(.brokeLoose(mass: drill.motion.mass, direction: drill.opening ? 1 : -1))
            letGo()
        }
        sway.push(
            pull: drill.pull, mass: drill.motion.mass,
            relativeSpeed: drill.motion.relativeSpeed, dt: dt
        )
        if !drill.hasLanded, drill.motion.completion > 0.93 {
            drill.hasLanded = true
            events.append(.landed(mass: drill.motion.mass, direction: drill.opening ? 1 : -1))
        }
        guard drill.motion.isDone else {
            self.drill = drill
            return
        }
        self.drill = nil
        if let queued, let dial {
            self.queued = nil
            if queued.root.path == dial.root.path {
                self.dial?.retarget(queued.root, freeBytes: queued.freeBytes, isLive: queued.isLive)
                refreshSettledLayout()
            } else {
                travel(to: queued, from: dial, holds: false)
            }
        }
        events.append(.changedFolder)
    }

    // MARK: - Drawing

    private func shown() -> RingsChartLayout.Layout? {
        if let shownLayout { return shownLayout }
        guard let dial, side > 0 else { return nil }
        let layout = dial.layout(in: size)
        shownLayout = layout
        return layout
    }

    private var shownRotation: Double {
        guard let drill else { return flywheel.visualRotation + sway.angle }
        let here = flywheel.visualRotation
        let amount = drill.motion.completion
        return drill.otherRotation + (here - drill.otherRotation) * amount + sway.angle
    }

    private func drillItems(in layout: RingsChartLayout.Layout) -> [DialItem] {
        guard let drill else { return [] }
        let other = drill.other.layout(in: size)
        let outer = drill.opening ? other : layout
        let inner = drill.opening ? layout : other
        let anchor = DrillCamera.anchor(for: drill.anchorPath, in: outer) ?? drill.lastAnchor
        var items = DrillCamera(outer: outer, inner: inner, anchor: anchor)
            .items(at: drill.motion.progress)
        for index in items.indices where items[index].hub == .disc {
            let isHere = items[index].segment.path == layout.segments.first?.path
            items[index].readout = (isHere ? layout : other).centerReadout(
                rotation: isHere ? flywheel.visualRotation : drill.otherRotation,
                isInteracting: false, isTransitioning: false
            )
        }
        return items
    }

    func frame(isInteracting: Bool) -> Frame? {
        guard let layout = shown() else { return nil }
        var items: [DialItem]
        if drill != nil {
            items = drillItems(in: layout)
        } else if let bloom {
            let progress = RingsChartMotion.progress(elapsed: bloom.elapsed, duration: bloom.duration)
            items = layout.segments.map { segment in
                let shown = RingsChartMotion.bloom(segment, progress: progress, mass: bloom.mass)
                var item = DialItem(shown.segment)
                item.opacity = DialItem(segment).opacity * shown.opacity
                item.labelOpacity *= shown.labelOpacity
                return item
            }
        } else {
            items = layout.segments.map(DialItem.init)
        }
        if drill == nil, let hub = items.firstIndex(where: { $0.hub == .disc }) {
            items[hub].readout = layout.centerReadout(
                rotation: flywheel.visualRotation,
                isInteracting: isInteracting || flywheel.isMoving || spin != nil,
                isTransitioning: bloom != nil
            )
        }
        if let press { Self.sink(&items, under: press) }

        return Frame(
            items: items,
            layout: layout,
            rotation: shownRotation,
            pawlAngle: pawl.angle,
            hoverLift: RingsChartMotion.progress(
                elapsed: hoverElapsed, duration: RingsChartMotion.hoverLiftDuration
            ) * (1 - (press?.depth.value ?? 0)),
            isDrilling: drill != nil,
            isHeld: isHeld
        )
    }

    /// Darkens the pressed folder with everything inside it, or the hub. Nothing changes size.
    private static func sink(_ items: inout [DialItem], under press: Press) {
        let amount = RingsChartMotion.clamp(press.depth.value)
        let shade = (0.08 + 0.20 * press.mass) * amount
        let prefix = press.path.directoryPrefix
        for index in items.indices where (items[index].hub == .disc) == press.isHub {
            let path = items[index].segment.path
            guard press.isHub || path == press.path || path.hasPrefix(prefix) else { continue }
            items[index].shade = shade
        }
    }
}
