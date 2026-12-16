import CoreGraphics
import Foundation
import Testing
@testable import DiskDial

@Suite("Safe-tumbler dial flywheel, detents, pawl, and hub readout")
struct DialFlywheelTests {
    private func makeWeightedLayout(scaleBytes: Int64, freeBytes: Int64? = nil) -> RingsChartLayout.Layout {
        var tree = FileTree(rootName: "/Volumes/Test")
        let heavy = tree.addNode(name: "Heavy", parent: FileTree.rootID, size: 0, isDirectory: true)
        tree.addNode(name: "video.mov", parent: heavy, size: 60 * scaleBytes, isDirectory: false)
        let medium = tree.addNode(name: "Medium", parent: FileTree.rootID, size: 0, isDirectory: true)
        tree.addNode(name: "assets.pak", parent: medium, size: 30 * scaleBytes, isDirectory: false)
        tree.addNode(name: "Small.bin", parent: FileTree.rootID, size: 10 * scaleBytes, isDirectory: false)
        tree.rollUpDirectorySizes()

        let root = ChartItem.build(from: tree, at: FileTree.rootID, name: "TestDisk", path: "/Volumes/Test")
        return RingsChartLayout.layout(root: root, in: CGSize(width: 400, height: 400), freeBytes: freeBytes)
    }

    @Test("heavier disks have higher rotational inertia and coast farther at equal release velocity")
    func heavyDiskCarriesMoreMomentum() {
        let lightLayout = makeWeightedLayout(scaleBytes: 100_000)          // ~10 MB total
        let heavyLayout = makeWeightedLayout(scaleBytes: 1_000_000_000)    // ~100 GB total

        #expect(heavyLayout.rotationalInertia > lightLayout.rotationalInertia)

        var lightWheel = DialFlywheel()
        lightWheel.configure(inertia: lightLayout.rotationalInertia)
        lightWheel.releaseCoast(velocity: 4.0, detents: [])

        var heavyWheel = DialFlywheel()
        heavyWheel.configure(inertia: heavyLayout.rotationalInertia)
        heavyWheel.releaseCoast(velocity: 4.0, detents: [])

        for _ in 0..<240 {
            lightWheel.step(dt: 1.0 / 60.0, detents: [])
            heavyWheel.step(dt: 1.0 / 60.0, detents: [])
        }

        #expect(!lightWheel.isCoasting)
        #expect(!heavyWheel.isCoasting)
        #expect(heavyWheel.rotation > lightWheel.rotation * 1.4)
    }

    @Test("fixed-timestep integration is deterministic across 30 Hz, 60 Hz, and 120 Hz frames")
    func frameRateDeterministicCoast() {
        let layout = makeWeightedLayout(scaleBytes: 500_000_000)

        func simulate(fps: Int) -> Double {
            var wheel = DialFlywheel()
            wheel.configure(inertia: layout.rotationalInertia)
            wheel.releaseCoast(velocity: 3.2, detents: layout.seamDetents)
            let dt = 1.0 / Double(fps)
            let frames = fps * 2
            for _ in 0..<frames {
                wheel.step(dt: dt, detents: layout.seamDetents)
            }
            return wheel.rotation
        }

        let r30 = simulate(fps: 30)
        let r60 = simulate(fps: 60)
        let r120 = simulate(fps: 120)

        #expect(abs(r30 - r120) < 1e-6)
        #expect(abs(r60 - r120) < 1e-6)
    }

    @Test("stepped mouse wheel impulses accumulate angular momentum and cap cleanly")
    func accumulatedWheelImpulses() {
        var wheel = DialFlywheel()
        wheel.configure(inertia: 1.4)
        wheel.applyWheelImpulse(deltaY: 1.0)
        let v1 = wheel.angularVelocity
        wheel.applyWheelImpulse(deltaY: 1.0)
        let v2 = wheel.angularVelocity
        #expect(v2 > v1 * 1.8)

        for _ in 0..<100 {
            wheel.applyWheelImpulse(deltaY: 5.0)
        }
        #expect(abs(wheel.angularVelocity) <= DialFlywheel.maxAngularVelocity + 1e-9)
    }

    @Test("detent torque resists climbing out of heavy seams and direct drag lag stays bounded within 0.6°")
    func detentTorqueAndBoundedDirectLag() {
        let heavySeam = RingsChartLayout.SeamDetent(
            targetRotation: 1.0,
            boundaryAngle: RingsChartLayout.normalizedAngle(RingsChartLayout.topIndexAngle - 1.0),
            positiveMass: 0.95,
            negativeMass: 0.95,
            wellRadius: 0.065
        )
        let lightSeam = RingsChartLayout.SeamDetent(
            targetRotation: 1.0,
            boundaryAngle: heavySeam.boundaryAngle,
            positiveMass: 0.05,
            negativeMass: 0.05,
            wellRadius: 0.065
        )

        var wheel = DialFlywheel()
        let tHeavyPos = wheel.detentTorque(at: 1.0 + 0.03, detents: [heavySeam])
        let tHeavyNeg = wheel.detentTorque(at: 1.0 - 0.03, detents: [heavySeam])
        let tLightPos = wheel.detentTorque(at: 1.0 + 0.03, detents: [lightSeam])
        let tOutside = wheel.detentTorque(at: 1.0 + 0.20, detents: [heavySeam])

        #expect(tHeavyPos < 0)
        #expect(tHeavyNeg > 0)
        #expect(abs(tHeavyPos) > abs(tLightPos) * 2.0)
        #expect(tOutside == 0)

        // Direct hand scrub near heavy seam never lags by more than 0.6 degrees.
        wheel.setRotation(1.0)
        for _ in 0..<20 {
            wheel.applyDirectDelta(0.002, dt: 1.0 / 60.0, detents: [heavySeam])
            #expect(abs(wheel.detentLag) <= DialFlywheel.maxDetentLag + 1e-9)
        }
    }

    @Test("low-speed release inside a detent well captures cleanly from both sides with zero overshoot")
    func bidirectionalDeadStopCapture() {
        let seam = RingsChartLayout.SeamDetent(
            targetRotation: 1.2,
            boundaryAngle: RingsChartLayout.normalizedAngle(RingsChartLayout.topIndexAngle - 1.2),
            positiveMass: 0.85,
            negativeMass: 0.85,
            wellRadius: 0.065
        )

        for offset in [-0.04, 0.04] {
            var wheel = DialFlywheel()
            wheel.configure(inertia: 1.5)
            wheel.setRotation(seam.targetRotation + offset)
            wheel.releaseCoast(velocity: offset > 0 ? -0.10 : 0.10, detents: [seam])

            var previousDist = Double.greatestFiniteMagnitude
            for _ in 0..<60 {
                wheel.step(dt: 1.0 / 60.0, detents: [seam])
                if let cap = wheel.capture {
                    let dist = abs(wheel.rotation - cap.targetRotation)
                    #expect(dist <= previousDist + 1e-6)
                    previousDist = dist
                }
            }
            #expect(!wheel.isCoasting)
            #expect(wheel.capture == nil)
            #expect(wheel.angularVelocity == 0)
            let finalErr = abs(RingsChartMotion.shortestAngleDelta(from: seam.targetRotation, to: wheel.rotation))
            #expect(finalErr <= DialFlywheel.seamSettleEpsilon + 0.0002)
        }
    }

    @Test("crossing sweep handles multi-seam frames, reverse direction, and 0/2pi wraparound")
    func crossingSweepOrderAndWraparound() {
        let layout = makeWeightedLayout(scaleBytes: 200_000_000, freeBytes: 200_000_000_000)
        #expect(layout.seamDetents.count >= 3)

        // Full +2π revolution crosses every unique seam exactly once.
        let forward = DialFlywheel.detectCrossings(from: 0.01, to: 0.01 + 2.0 * .pi, speed: 5.0, detents: layout.seamDetents)
        #expect(forward.count == layout.seamDetents.count)
        #expect(forward.allSatisfy { $0.direction == 1.0 })

        // Full -2π revolution crosses every unique seam in reverse.
        let backward = DialFlywheel.detectCrossings(from: 0.01 + 2.0 * .pi, to: 0.01, speed: 5.0, detents: layout.seamDetents)
        #expect(backward.count == layout.seamDetents.count)
        #expect(backward.allSatisfy { $0.direction == -1.0 })

        // Synthetic free space wedge has light mass (~0.08), while Heavy GB wedge is near 1.0.
        let masses = forward.map(\.enteringMass)
        #expect(masses.min()! < 0.2)
        #expect(masses.max()! > 0.7)
    }

    @Test("empty layouts and minimum-angle gaps build safe detents without crashing")
    func emptyAndGappedLayouts() {
        var emptyTree = FileTree(rootName: "/Empty")
        emptyTree.rollUpDirectorySizes()
        let emptyRoot = ChartItem.build(from: emptyTree, at: FileTree.rootID, name: "Empty", path: "/Empty")
        let emptyLayout = RingsChartLayout.layout(root: emptyRoot, in: CGSize(width: 400, height: 400))
        #expect(emptyLayout.seamDetents.isEmpty)
        #expect(emptyLayout.rotationalInertia >= 0.65)
        #expect(DialFlywheel.detectCrossings(from: 0, to: 4.0, speed: 2.0, detents: emptyLayout.seamDetents).isEmpty)

        // One huge item + tiny dropped dust leaves an unrendered gap; both seam boundaries stay valid.
        var gapped = FileTree(rootName: "/Gap")
        gapped.addNode(name: "huge.bin", parent: FileTree.rootID, size: 990_000_000, isDirectory: false)
        gapped.addNode(name: "dust.bin", parent: FileTree.rootID, size: 100_000, isDirectory: false)
        gapped.rollUpDirectorySizes()
        let gapRoot = ChartItem.build(from: gapped, at: FileTree.rootID, name: "Gap", path: "/Gap")
        let gapLayout = RingsChartLayout.layout(root: gapRoot, in: CGSize(width: 400, height: 400))
        #expect(!gapLayout.seamDetents.isEmpty)
        #expect(gapLayout.seamDetents.allSatisfy { $0.wellRadius > 0 && $0.wellRadius <= 0.065 })
    }

    @Test("mechanical pawl deflects in direction of travel within 1..3 deg, recovers monotonically, and respects Reduce Motion")
    func pawlDeflectionAndRecovery() {
        var pawl = DialPawl()
        pawl.trigger(direction: 1.0, mass: 0.95, speed: 6.0, reduceMotion: false)
        #expect(pawl.isActive)
        let peakDeg = pawl.angle * 180.0 / .pi
        #expect(peakDeg >= 1.0 && peakDeg <= 3.01)

        var previous = pawl.angle
        for _ in 0..<20 {
            pawl.step(dt: 0.008)
            let current = pawl.angle
            #expect(current >= 0)
            #expect(current <= previous + 1e-9)
            previous = current
        }
        pawl.step(dt: 0.2)
        #expect(!pawl.isActive)
        #expect(pawl.angle == 0)

        // Counter-clockwise deflection is negative.
        pawl.trigger(direction: -1.0, mass: 0.5, speed: 2.0, reduceMotion: false)
        #expect(pawl.angle < 0)

        // Reduce Motion keeps pawl stationary.
        pawl.trigger(direction: 1.0, mass: 1.0, speed: 6.0, reduceMotion: true)
        #expect(!pawl.isActive)
        #expect(pawl.angle == 0)
    }

    @Test("bezel rim hit-testing is strictly outside chart wedges and velocity tracker rejects stale releases")
    func rimBoundariesAndVelocityTracker() {
        let layout = makeWeightedLayout(scaleBytes: 100_000_000)

        // Interior wedge point is NOT in bezel ring.
        let wedgePoint = CGPoint(x: layout.center.x + layout.maxRadius - 4, y: layout.center.y)
        #expect(!layout.isInBezelRing(wedgePoint))
        #expect(layout.segment(at: wedgePoint) != nil)

        // Bezel grip ring point IS in bezel ring and NOT a wedge.
        let bezelPoint = CGPoint(x: layout.center.x + layout.maxRadius + 10, y: layout.center.y)
        #expect(layout.isInBezelRing(bezelPoint))
        #expect(layout.segment(at: bezelPoint) == nil)

        // Far outside point is neither.
        let farPoint = CGPoint(x: layout.center.x + layout.maxRadius + 30, y: layout.center.y)
        #expect(!layout.isInBezelRing(farPoint))

        // Velocity tracker estimates recent angular rate and drops stale holds (>100ms).
        var tracker = AngularVelocityTracker()
        tracker.record(angle: 0.0, at: 10.00)
        tracker.record(angle: 0.10, at: 10.02)
        tracker.record(angle: 0.20, at: 10.04)
        let freshVelocity = tracker.releaseVelocity(at: 10.05)
        #expect(abs(freshVelocity - 5.0) < 0.05)

        let staleVelocity = tracker.releaseVelocity(at: 10.20)
        #expect(staleVelocity == 0)
    }

    @Test("center hub readout switches cleanly between root summary and live 12 o'clock indexed wedge")
    func centerHubReadoutPrecedence() {
        let layout = makeWeightedLayout(scaleBytes: 500_000_000, freeBytes: 100_000_000_000)

        // Canonical idle shows root summary.
        let canonicalIdle = layout.centerReadout(rotation: 0, isInteracting: false, isTransitioning: false)
        if case .root(let name, _, let free) = canonicalIdle {
            #expect(name == "TestDisk")
            #expect(free == 100_000_000_000)
        } else {
            Issue.record("Expected .root at canonical idle")
        }

        // Full 2π turn is also canonical when idle.
        let fullTurnIdle = layout.centerReadout(rotation: 2.0 * .pi, isInteracting: false, isTransitioning: false)
        if case .root = fullTurnIdle {} else {
            Issue.record("Expected .root at 2π canonical idle")
        }

        // Actively turning or settled off-canonical shows the 12 o'clock indexed wedge.
        let medium = layout.segments.first { $0.name == "Medium" }!
        let mediumRotation = RingsChartMotion.rotationToAlignTop(for: medium, from: 0)
        let settledIndexed = layout.centerReadout(rotation: mediumRotation, isInteracting: false, isTransitioning: false)
        if case .indexed(let name, let size, let share, let isFree) = settledIndexed {
            #expect(name == "Medium")
            #expect(size == medium.size)
            #expect(share > 0 && share < 1)
            #expect(!isFree)
        } else {
            Issue.record("Expected .indexed for settled off-canonical wedge")
        }

        // Navigation transitions always show root summary.
        let transitioning = layout.centerReadout(rotation: mediumRotation, isInteracting: true, isTransitioning: true)
        if case .root = transitioning {} else {
            Issue.record("Expected .root while transitioning")
        }
    }

    @Test("live scan updates classify as smooth .morph and snapshot continuously mid-flight")
    func liveScanMorphAndSnapshotContinuity() {
        let early = makeWeightedLayout(scaleBytes: 100_000_000)
        var grownTree = FileTree(rootName: "/Volumes/Test")
        let heavy = grownTree.addNode(name: "Heavy", parent: FileTree.rootID, size: 0, isDirectory: true)
        grownTree.addNode(name: "video.mov", parent: heavy, size: 90_000_000_000, isDirectory: false)
        let medium = grownTree.addNode(name: "Medium", parent: FileTree.rootID, size: 0, isDirectory: true)
        grownTree.addNode(name: "assets.pak", parent: medium, size: 10_000_000_000, isDirectory: false)
        grownTree.rollUpDirectorySizes()
        let grownRoot = ChartItem.build(from: grownTree, at: FileTree.rootID, name: "TestDisk", path: "/Volumes/Test")
        let later = RingsChartLayout.layout(root: grownRoot, in: CGSize(width: 400, height: 400))

        #expect(RingsChartMotion.classifyTransition(from: early, to: early) == .none)
        let kind = RingsChartMotion.classifyTransition(from: early, to: later)
        if case .morph(_, let duration) = kind {
            #expect(duration == RingsChartMotion.morphDuration)
        } else {
            Issue.record("Expected .morph when same root layout changes during scan")
        }

        let midFrames = RingsChartMotion.morphFrames(from: early, to: later, progress: 0.5)
        let midHeavy = midFrames.first { $0.segment.name == "Heavy" }!
        let earlyHeavy = early.segments.first { $0.name == "Heavy" }!
        let laterHeavy = later.segments.first { $0.name == "Heavy" }!
        #expect(midHeavy.segment.sweep > earlyHeavy.sweep)
        #expect(midHeavy.segment.sweep < laterHeavy.sweep)

        let snap = RingsChartMotion.morphSnapshotLayout(from: early, to: later, progress: 0.5)
        #expect(snap.segments.first(where: { $0.name == "Heavy" })?.sweep == midHeavy.segment.sweep)
    }

    @Test("drill-out unwinds symmetrically: child stays solid until seated, destination wedge masks early, and heavy mass breaks away deliberately")
    func symmetricalDrillOutAndHeavyBreakaway() {
        let parent = makeWeightedLayout(scaleBytes: 500_000_000)
        let targetAnchor = parent.segments.first { $0.name == "Heavy" }!
        let sibling = parent.segments.first { $0.name == "Medium" }!

        // Outgoing depth-1 child wedge stays opaque through t = 0.70 and seats into targetAnchor by t = 0.99.
        let childSolid = RingsChartMotion.drillOutOutgoing(targetAnchor, into: targetAnchor, progress: 0.70, mass: 0.9)
        #expect((childSolid?.opacity ?? 0) > 0.95)

        // Incoming parent hides destination targetAnchor early (no ghost overlap), then reveals it cleanly at seating.
        let anchorEarly = RingsChartMotion.drillOutIncoming(targetAnchor, progress: 0.30, mass: 0.9, targetAnchorPath: targetAnchor.path)
        let anchorLate = RingsChartMotion.drillOutIncoming(targetAnchor, progress: 0.95, mass: 0.9, targetAnchorPath: targetAnchor.path)
        #expect(anchorEarly.opacity < 0.01)
        #expect(anchorLate.opacity > 0.95)

        // Parent siblings glide inward from an expanded outer orbit (mirror of drillInOutgoing).
        let siblingEarly = RingsChartMotion.drillOutIncoming(sibling, progress: 0.15, mass: 0.9, targetAnchorPath: targetAnchor.path)
        let siblingEnd = RingsChartMotion.drillOutIncoming(sibling, progress: 1.0, mass: 0.9, targetAnchorPath: targetAnchor.path)
        #expect(siblingEarly.segment.outerRadius > sibling.outerRadius + 5)
        #expect(abs(siblingEnd.segment.outerRadius - sibling.outerRadius) < 0.001)

        // Heavy folders break static friction more deliberately at t = 0.15 than light MB folders, with zero twist at endpoints.
        let lightEarly = RingsChartMotion.criticallyDamped(0.15, mass: 0.05)
        let heavyEarly = RingsChartMotion.criticallyDamped(0.15, mass: 0.95)
        #expect(heavyEarly < lightEarly * 0.75)
        #expect(RingsChartMotion.transitionTwist(progress: 0, mass: 0.9, direction: 1) == 0)
        #expect(RingsChartMotion.transitionTwist(progress: 1, mass: 0.9, direction: 1) == 0)
        #expect(RingsChartMotion.transitionTwist(progress: 0.4, mass: 0.9, direction: 1) > 0)
        #expect(RingsChartMotion.transitionTwist(progress: 0.4, mass: 0.9, direction: -1) < 0)
    }
}
