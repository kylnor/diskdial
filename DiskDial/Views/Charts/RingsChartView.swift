import AppKit
import SwiftUI

struct RingsChartView: View {
    let root: ChartItem
    var freeBytes: Int64? = nil
    var allowsLocalFileActions = true
    var highlightedPath: String? = nil
    let onSelectDirectory: (String) -> Void
    let onSelectCenter: () -> Void

    @Environment(Collector.self) private var collector
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TumblerSoundEngine.defaultsKey) private var dialSoundEnabled = TumblerSoundEngine.defaultEnabled

    @State private var layout: RingsChartLayout.Layout?
    @State private var transition: RingsChartMotion.TransitionKind = .none
    @State private var transitionStartDate: Date?
    @State private var isTransitioning = false
    @State private var transitionTask: Task<Void, Never>?

    // Authoritative safe-tumbler flywheel, mechanical pawl, and feedback pipeline.
    @State private var flywheel = DialFlywheel()
    @State private var pawl = DialPawl()
    @State private var velocityTracker = AngularVelocityTracker()
    @State private var feedbackController = TumblerFeedbackController()
    @State private var physicsTask: Task<Void, Never>?
    @State private var lastPhysicsTime: Double = 0

    private enum GestureOwner {
        case none
        case bezelDrag
        case rotate
        case trackpadScroll
    }

    @State private var activeGestureOwner: GestureOwner = .none
    @State private var bezelLastAngle: Double?
    @State private var lastRotateRadians: Double?
    @State private var lastDirectInputTime: Double = 0
    @State private var suppressingNativeMomentum = false
    @State private var suppressNextTap = false
    @State private var trackpadIdleTask: Task<Void, Never>?

    // Programmatic midpoint spin (e.g. aligning a Safe-to-Clear item to 12 o'clock).
    @State private var isSpinning = false
    @State private var spinTask: Task<Void, Never>?

    @State private var isPointerInside = false
    @State private var scrollMonitor: Any?
    @State private var windowNumber: Int?

    @State private var hoveredPath: String?
    @State private var hoverLocation: CGPoint = .zero
    @State private var hoverStartDate: Date?
    @State private var isHoverAnimating = false
    @State private var hoverTask: Task<Void, Never>?

    @State private var layoutSide: CGFloat = 0
    @State private var resizeTask: Task<Void, Never>?

    private struct LayoutInputs: Equatable {
        let root: ChartItem
        let freeBytes: Int64?
    }

    private var isMorphTransition: Bool {
        if case .morph = transition { return true }
        return false
    }

    private var isNavigationTransitioning: Bool {
        isTransitioning && !isMorphTransition
    }

    private var isInteractingWithDial: Bool {
        activeGestureOwner != .none || flywheel.isMoving || isSpinning
    }

    private var isTimelineActive: Bool {
        isTransitioning || isHoverAnimating || isSpinning || flywheel.isMoving || pawl.isActive
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            GeometryReader { geometry in
                let side = min(geometry.size.width, geometry.size.height).rounded(.down)
                let renderSide = layoutSide > 0 ? layoutSide : side
                let scale = renderSide > 0 ? side / renderSide : 1
                chartViewport(side: side, renderSide: renderSide, scale: scale)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }

            dialSoundToggleButton
                .padding(8)
        }
    }

    @ViewBuilder
    private func chartViewport(side: CGFloat, renderSide: CGFloat, scale: CGFloat) -> some View {
        dialTimeline(renderSide: renderSide, scale: scale)
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                handleHoverPhase(phase, scale: scale)
            }
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    handleTap(at: value.location, scale: scale)
                }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        handleBezelDragChanged(value, scale: scale)
                    }
                    .onEnded { _ in
                        handleBezelDragEnded()
                    }
            )
            .simultaneousGesture(
                RotateGesture()
                    .onChanged { value in
                        handleRotateChanged(value.rotation.radians)
                    }
                    .onEnded { _ in
                        handleRotateEnded()
                    }
            )
            .fileDrag { location in
                fileDragPayload(at: location, scale: scale)
            } onBegin: { files in
                collector.flagDraggedProtected(protectedReason(for: files))
            } onEnd: { _ in
                collector.flagDraggedProtected(nil)
            }
            .contextMenu {
                if !isTransitioning, let segment = draggableSegment {
                    FileActionsMenu(file: collectedFile(for: segment), collector: collector)
                }
            }
            .background(WindowNumberReader { windowNumber = $0 })
            .accessibilityLabel(chartAccessibilityLabel)
            .accessibilityChildren {
                accessibilitySegmentList
            }
            .onAppear {
                installScrollMonitorIfNeeded()
            }
            .onChange(of: LayoutInputs(root: root, freeBytes: freeBytes), initial: true) {
                relayout(side: side, animate: true)
            }
            .onChange(of: highlightedPath) { _, newPath in
                guard let newPath else { return }
                spinToHighlight(path: newPath)
            }
            .onChange(of: dialSoundEnabled) { _, enabled in
                feedbackController.onSoundToggleChanged(enabled: enabled)
            }
            .onChange(of: side) { _, newSide in
                handleSideChange(newSide)
            }
            .onDisappear {
                cleanupOnDisappear()
            }
    }

    @ViewBuilder
    private func dialTimeline(renderSide: CGFloat, scale: CGFloat) -> some View {
        TimelineView(.animation(paused: !isTimelineActive)) { timeline in
            let now = timeline.date
            let progress = currentTransitionProgress(at: now)
            let liftProgress = currentHoverLiftProgress(at: now)
            let activeRotation = flywheel.visualRotation
            let pawlAngle = pawl.angle
            let activeHighlight = hoveredPath ?? highlightedPath
            let activeLift = hoveredPath != nil ? liftProgress : (highlightedPath != nil ? 1.0 : 0.0)
            let resolvedReadout = layout?.centerReadout(
                rotation: activeRotation,
                isInteracting: isInteractingWithDial,
                isTransitioning: isNavigationTransitioning
            )
            ZStack {
                if let layout, let resolvedReadout {
                    ChartCanvasLayer(
                        layout: layout,
                        transition: transition,
                        progress: progress,
                        rotation: activeRotation,
                        pawlAngle: pawlAngle,
                        centerReadout: resolvedReadout,
                        highContrast: contrast == .increased,
                        isDark: colorScheme == .dark
                    )
                    .allowsHitTesting(false)
                    HoverCanvasLayer(
                        layout: layout,
                        hoveredPath: activeHighlight,
                        hoverLocation: hoverLocation,
                        showTooltip: hoveredPath != nil && activeGestureOwner == .none,
                        rotation: activeRotation,
                        liftProgress: activeLift,
                        centerReadout: resolvedReadout,
                        highContrast: contrast == .increased,
                        isDark: colorScheme == .dark
                    )
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(width: renderSide, height: renderSide)
        .scaleEffect(scale)
    }

    private func handleHoverPhase(_ phase: HoverPhase, scale: CGFloat) {
        switch phase {
        case .active(let location):
            isPointerInside = true
            guard !isNavigationTransitioning else {
                if hoveredPath != nil { clearHover() }
                return
            }
            let point = CGPoint(x: location.x / scale, y: location.y / scale)
            hoverLocation = point
            let nextHovered = layout?.segment(at: point, rotation: flywheel.visualRotation)?.path
            if nextHovered != hoveredPath {
                hoveredPath = nextHovered
                startHoverLift(active: nextHovered != nil)
            }
        case .ended:
            isPointerInside = false
            clearHover()
        }
    }

    private func handleTap(at location: CGPoint, scale: CGFloat) {
        if suppressNextTap {
            suppressNextTap = false
            return
        }
        guard !isNavigationTransitioning else { return }
        let point = CGPoint(x: location.x / scale, y: location.y / scale)
        guard let segment = layout?.segment(at: point, rotation: flywheel.visualRotation) else { return }
        if segment.depth == 0 {
            onSelectCenter()
        } else if segment.kind == .directory {
            onSelectDirectory(segment.path)
        }
    }

    private func fileDragPayload(at location: CGPoint, scale: CGFloat) -> [CollectedFile] {
        guard !isNavigationTransitioning, activeGestureOwner == .none else { return [] }
        let point = CGPoint(x: location.x / scale, y: location.y / scale)
        if layout?.isInBezelRing(point) == true { return [] }
        return draggableSegment(at: point).map { [collectedFile(for: $0)] } ?? []
    }

    private func handleSideChange(_ newSide: CGFloat) {
        if layout == nil, newSide > 0 {
            relayout(side: newSide, animate: true)
            return
        }
        resizeTask?.cancel()
        resizeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            relayout(side: newSide, animate: false)
        }
    }

    private func cleanupOnDisappear() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        resizeTask?.cancel()
        transitionTask?.cancel()
        hoverTask?.cancel()
        spinTask?.cancel()
        physicsTask?.cancel()
        trackpadIdleTask?.cancel()
        physicsTask = nil
        isTransitioning = false
        isHoverAnimating = false
        isSpinning = false
        activeGestureOwner = .none
        suppressingNativeMomentum = false
        transitionStartDate = nil
        hoverStartDate = nil
        pawl.reset()
        feedbackController.reset()
    }

    private var dialSoundToggleButton: some View {
        let iconName = dialSoundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill"
        let iconColor: Color = dialSoundEnabled ? Color.primary.opacity(0.82) : Color.secondary.opacity(0.75)
        let fillColor: Color = colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
        let strokeColor: Color = colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
        return Button {
            dialSoundEnabled.toggle()
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 26, height: 26)
                .background(Circle().fill(fillColor))
                .overlay(Circle().strokeBorder(strokeColor, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .help(dialSoundEnabled ? "Dial tumbler sound on (click to mute)" : "Dial tumbler sound muted (click to enable)")
        .accessibilityLabel("Dial tumbler sound")
        .accessibilityValue(dialSoundEnabled ? "On" : "Off")
    }

    // MARK: - Safe-Tumbler Input Arbitration

    private var monotonicNow: Double {
        ProcessInfo.processInfo.systemUptime
    }

    private func handleBezelDragChanged(_ value: DragGesture.Value, scale: CGFloat) {
        guard !isNavigationTransitioning, let layout, scale > 0 else { return }
        let startPoint = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
        if activeGestureOwner == .none {
            guard layout.isInBezelRing(startPoint) else { return }
            cancelProgrammaticSpin()
            flywheel.cancelCoast()
            stopPhysicsDriverIfIdle()
            suppressingNativeMomentum = false
            activeGestureOwner = .bezelDrag
            suppressNextTap = true
            let now = monotonicNow
            lastDirectInputTime = now
            velocityTracker.reset()
            velocityTracker.record(angle: flywheel.visualRotation, at: now)
            bezelLastAngle = atan2(startPoint.y - layout.center.y, startPoint.x - layout.center.x)
        }
        guard activeGestureOwner == .bezelDrag, let previousAngle = bezelLastAngle else { return }
        let currentPoint = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
        let currentAngle = atan2(currentPoint.y - layout.center.y, currentPoint.x - layout.center.x)
        let delta = RingsChartMotion.shortestAngleDelta(from: previousAngle, to: currentAngle)
        bezelLastAngle = currentAngle
        applyDirectRotation(delta: delta, at: monotonicNow)
    }

    private func handleBezelDragEnded() {
        guard activeGestureOwner == .bezelDrag else { return }
        let now = monotonicNow
        let velocity = velocityTracker.releaseVelocity(at: now)
        activeGestureOwner = .none
        bezelLastAngle = nil
        releaseFlywheelCoast(velocity: velocity)
        // Clear tap suppression shortly after release in case no tap fires.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            suppressNextTap = false
        }
    }

    private func handleRotateChanged(_ radians: Double) {
        guard !isNavigationTransitioning else { return }
        guard activeGestureOwner == .none || activeGestureOwner == .rotate else { return }
        let now = monotonicNow
        if activeGestureOwner == .none {
            cancelProgrammaticSpin()
            flywheel.cancelCoast()
            suppressingNativeMomentum = false
            activeGestureOwner = .rotate
            lastRotateRadians = radians
            lastDirectInputTime = now
            velocityTracker.reset()
            velocityTracker.record(angle: flywheel.visualRotation, at: now)
            return
        }
        guard let previous = lastRotateRadians else {
            lastRotateRadians = radians
            return
        }
        let delta = radians - previous
        lastRotateRadians = radians
        applyDirectRotation(delta: delta, at: now)
    }

    private func handleRotateEnded() {
        guard activeGestureOwner == .rotate else { return }
        let now = monotonicNow
        let velocity = velocityTracker.releaseVelocity(at: now)
        activeGestureOwner = .none
        lastRotateRadians = nil
        releaseFlywheelCoast(velocity: velocity)
    }

    private func installScrollMonitorIfNeeded() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            handleScrollWheel(event)
        }
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        if let windowNumber, event.windowNumber != windowNumber { return event }

        let now = monotonicNow

        // Always terminate an owned trackpad gesture even if the pointer left the chart before finger lift.
        if event.hasPreciseScrollingDeltas && (event.phase == .ended || event.phase == .cancelled) {
            if activeGestureOwner == .trackpadScroll {
                trackpadIdleTask?.cancel()
                let velocity = velocityTracker.releaseVelocity(at: now)
                activeGestureOwner = .none
                if !isNavigationTransitioning {
                    suppressingNativeMomentum = true
                    releaseFlywheelCoast(velocity: velocity)
                } else {
                    suppressingNativeMomentum = false
                }
                return isPointerInside ? nil : event
            }
            return event
        }

        // Suppress macOS native trackpad momentum on the chart after launching our custom flywheel coast,
        // and always clear the suppression flag when native momentum ends even outside the chart.
        if event.hasPreciseScrollingDeltas && !event.momentumPhase.isEmpty {
            if suppressingNativeMomentum {
                if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                    suppressingNativeMomentum = false
                }
                return isPointerInside ? nil : event
            }
        }

        guard isPointerInside, !isNavigationTransitioning else { return event }

        // Let horizontal two-finger back/forward swipe pass through untouched.
        guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
              abs(event.scrollingDeltaY) > 0.01 else {
            return event
        }

        if event.hasPreciseScrollingDeltas {
            guard activeGestureOwner == .none || activeGestureOwner == .trackpadScroll else { return nil }
            let isBegin = event.phase == .began || activeGestureOwner != .trackpadScroll
            if isBegin {
                cancelProgrammaticSpin()
                flywheel.cancelCoast()
                suppressingNativeMomentum = false
                activeGestureOwner = .trackpadScroll
                lastDirectInputTime = now
                velocityTracker.reset()
                velocityTracker.record(angle: flywheel.visualRotation, at: now)
            }
            let mass = RingsChartMotion.massFactor(forBytes: root.size)
            let sensitivity = 0.0092 - 0.0018 * mass
            let deltaRadians = Double(event.scrollingDeltaY) * sensitivity
            applyDirectRotation(delta: deltaRadians, at: now)

            if event.phase.isEmpty {
                schedulePhaseLessTrackpadRelease()
            } else {
                trackpadIdleTask?.cancel()
            }
            return nil
        } else {
            // Stepped mouse wheel: accumulate signed impulses directly into flywheel momentum.
            guard activeGestureOwner == .none else { return nil }
            cancelProgrammaticSpin()
            suppressingNativeMomentum = false
            let prevVisual = flywheel.visualRotation
            let reduceMotion = A11y.reduceMotion
            flywheel.applyWheelImpulse(deltaY: Double(event.scrollingDeltaY), reduceMotion: reduceMotion)
            if reduceMotion {
                let detents = layout?.seamDetents ?? []
                let crossings = DialFlywheel.detectCrossings(
                    from: prevVisual,
                    to: flywheel.visualRotation,
                    speed: 2.0,
                    detents: detents
                )
                processCrossings(crossings, at: now, reduceMotion: true)
            } else {
                ensurePhysicsDriverRunning()
            }
            return nil
        }
    }

    private func schedulePhaseLessTrackpadRelease() {
        trackpadIdleTask?.cancel()
        trackpadIdleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled, activeGestureOwner == .trackpadScroll else { return }
            let velocity = velocityTracker.releaseVelocity(at: monotonicNow)
            activeGestureOwner = .none
            releaseFlywheelCoast(velocity: velocity)
        }
    }

    private func applyDirectRotation(delta: Double, at now: Double) {
        let dt = max(now - lastDirectInputTime, 0.008)
        lastDirectInputTime = now
        let detents = layout?.seamDetents ?? []
        let reduceMotion = A11y.reduceMotion
        let crossings = flywheel.applyDirectDelta(delta, dt: dt, detents: detents, reduceMotion: reduceMotion)
        velocityTracker.record(angle: flywheel.visualRotation, at: now)
        processCrossings(crossings, at: now, reduceMotion: reduceMotion)
        updateHoverFromCurrentRotation()
    }

    private func releaseFlywheelCoast(velocity: Double) {
        let detents = layout?.seamDetents ?? []
        flywheel.releaseCoast(velocity: velocity, detents: detents, reduceMotion: A11y.reduceMotion)
        if flywheel.isMoving || pawl.isActive {
            ensurePhysicsDriverRunning()
        }
    }

    // MARK: - Single Main-Actor Physics & Feedback Driver

    private func ensurePhysicsDriverRunning() {
        guard physicsTask == nil else { return }
        lastPhysicsTime = monotonicNow
        physicsTask = Task { @MainActor in
            defer { physicsTask = nil }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled else { return }
                let now = monotonicNow
                let dt = max(now - lastPhysicsTime, 0)
                lastPhysicsTime = now
                let detents = self.layout?.seamDetents ?? []
                let crossings = self.flywheel.step(dt: dt, detents: detents)
                self.pawl.step(dt: dt)
                if !crossings.isEmpty {
                    self.processCrossings(crossings, at: now, reduceMotion: A11y.reduceMotion)
                }
                if self.isPointerInside && self.flywheel.isMoving {
                    self.updateHoverFromCurrentRotation()
                }
                if !self.flywheel.isMoving && !self.pawl.isActive {
                    return
                }
            }
        }
    }

    private func stopPhysicsDriverIfIdle() {
        if !flywheel.isMoving && !pawl.isActive {
            physicsTask?.cancel()
            physicsTask = nil
        }
    }

    private func processCrossings(_ crossings: [DialFlywheel.SeamCrossing], at now: Double, reduceMotion: Bool) {
        guard !crossings.isEmpty else { return }
        if !reduceMotion, let strongest = crossings.max(by: { $0.enteringMass < $1.enteringMass }) {
            pawl.trigger(
                direction: strongest.direction,
                mass: strongest.enteringMass,
                speed: strongest.speed,
                reduceMotion: false
            )
            ensurePhysicsDriverRunning()
        }
        feedbackController.handle(crossings: crossings, at: now, soundEnabled: dialSoundEnabled)
    }

    private func updateHoverFromCurrentRotation() {
        guard isPointerInside else { return }
        hoveredPath = layout?.segment(at: hoverLocation, rotation: flywheel.visualRotation)?.path
    }

    private func cancelProgrammaticSpin() {
        spinTask?.cancel()
        spinTask = nil
        isSpinning = false
    }

    private func spinToHighlight(path: String) {
        guard let layout,
              let segment = layout.segments.first(where: { $0.path == path && $0.depth >= 1 }) else {
            return
        }
        let current = flywheel.visualRotation
        let target = RingsChartMotion.rotationToAlignTop(for: segment, from: current)
        guard abs(target - current) > 0.02 else { return }

        cancelProgrammaticSpin()
        flywheel.cancelCoast()
        activeGestureOwner = .none
        suppressingNativeMomentum = false

        if A11y.reduceMotion {
            flywheel.setRotation(target)
            return
        }

        let mass = RingsChartMotion.massFactor(forBytes: segment.size)
        let duration = RingsChartMotion.weightedDuration(forBytes: segment.size, share: segment.fractionOfRoot)
        let startUptime = monotonicNow
        isSpinning = true
        spinTask = Task { @MainActor in
            defer {
                isSpinning = false
                spinTask = nil
            }
            var previousAngle = current
            var lastTick = startUptime
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled else { return }
                let now = monotonicNow
                let dt = max(now - lastTick, 0.008)
                lastTick = now
                let rawT = RingsChartMotion.progress(elapsed: now - startUptime, duration: duration)
                let eased = RingsChartMotion.criticallyDamped(rawT, mass: mass)
                let nextAngle = current + (target - current) * eased
                let detents = self.layout?.seamDetents ?? []
                let speed = abs(nextAngle - previousAngle) / dt
                let crossings = DialFlywheel.detectCrossings(
                    from: previousAngle,
                    to: nextAngle,
                    speed: speed,
                    detents: detents
                )
                self.flywheel.setRotation(nextAngle)
                self.processCrossings(crossings, at: now, reduceMotion: false)
                previousAngle = nextAngle
                if rawT >= 1.0 {
                    self.flywheel.setRotation(target)
                    return
                }
            }
        }
    }

    // MARK: - Transition & Hover Progress

    private func currentTransitionProgress(at date: Date) -> Double {
        guard isTransitioning, let start = transitionStartDate, transition != .none else {
            return 1.0
        }
        return RingsChartMotion.progress(
            elapsed: date.timeIntervalSince(start),
            duration: transition.duration
        )
    }

    private func currentHoverLiftProgress(at date: Date) -> Double {
        guard hoveredPath != nil else { return 0.0 }
        if A11y.reduceMotion || !isHoverAnimating {
            return 1.0
        }
        guard let start = hoverStartDate else { return 1.0 }
        return RingsChartMotion.progress(
            elapsed: date.timeIntervalSince(start),
            duration: RingsChartMotion.hoverLiftDuration
        )
    }

    private func clearHover() {
        hoverTask?.cancel()
        hoveredPath = nil
        hoverStartDate = nil
        isHoverAnimating = false
    }

    private func startHoverLift(active: Bool) {
        hoverTask?.cancel()
        guard active else {
            hoverStartDate = nil
            isHoverAnimating = false
            return
        }
        if A11y.reduceMotion {
            hoverStartDate = nil
            isHoverAnimating = false
            return
        }
        hoverStartDate = Date()
        isHoverAnimating = true
        let duration = RingsChartMotion.hoverLiftDuration
        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.03))
            guard !Task.isCancelled else { return }
            isHoverAnimating = false
            hoverStartDate = nil
        }
    }

    private func relayout(side: CGFloat, animate: Bool) {
        guard side > 0 else { return }
        let previousLayout = layout
        // Capture current live mid-morph geometry so back-to-back scan snapshots never snap backward.
        let effectivePrevious: RingsChartLayout.Layout?
        if case .morph(let morphStart, _) = transition,
           let previousLayout,
           isTransitioning,
           let startDate = transitionStartDate {
            let currentProgress = RingsChartMotion.progress(
                elapsed: Date().timeIntervalSince(startDate),
                duration: transition.duration
            )
            effectivePrevious = RingsChartMotion.morphSnapshotLayout(
                from: morphStart,
                to: previousLayout,
                progress: currentProgress
            )
        } else {
            effectivePrevious = previousLayout
        }

        layoutSide = side
        let nextLayout = RingsChartLayout.layout(
            root: root, in: CGSize(width: side, height: side), freeBytes: freeBytes
        )
        layout = nextLayout

        let startRotation = flywheel.visualRotation
        let rootChanged = previousLayout?.segments.first?.path != nextLayout.segments.first?.path
        if rootChanged {
            cancelProgrammaticSpin()
            trackpadIdleTask?.cancel()
            activeGestureOwner = .none
            suppressingNativeMomentum = false
            flywheel.resetToCanonical(inertia: nextLayout.rotationalInertia)
            pawl.reset()
            stopPhysicsDriverIfIdle()
        } else {
            flywheel.configure(inertia: nextLayout.rotationalInertia)
        }

        guard animate, !A11y.reduceMotion else {
            transitionTask?.cancel()
            isTransitioning = false
            transition = .none
            transitionStartDate = nil
            if rootChanged, let highlightedPath = self.highlightedPath {
                self.spinToHighlight(path: highlightedPath)
            }
            return
        }

        let kind = RingsChartMotion.classifyTransition(
            from: effectivePrevious, to: nextLayout, previousRotation: startRotation
        )
        guard kind != .none else { return }

        transitionTask?.cancel()
        if case .morph = kind {
            // Live scan morph: keep current dial rotation & interaction responsive without resetting.
        } else {
            cancelProgrammaticSpin()
            clearHover()
            flywheel.resetToCanonical(inertia: nextLayout.rotationalInertia)
            pawl.reset()
        }

        // Feel the folder's gravity on drill-in and reverse unwind on drill-out.
        var settleFeedbackMass: Double?
        var settleFeedbackDirection: Double = 1.0
        switch kind {
        case .drillIn(_, let anchor, _, let mass, _):
            triggerFolderGravity(size: anchor.size, mass: mass, direction: 1.0)
            if mass >= 0.45 {
                settleFeedbackMass = mass
                settleFeedbackDirection = 1.0
            }
        case .drillOut(_, let targetAnchor, _, let mass, _):
            triggerFolderGravity(size: targetAnchor.size, mass: mass, direction: -1.0)
            if mass >= 0.45 {
                settleFeedbackMass = mass
                settleFeedbackDirection = -1.0
            }
        case .none, .centerBloom, .morph:
            break
        }

        transition = kind
        transitionStartDate = Date()
        isTransitioning = true
        let duration = kind.duration
        transitionTask = Task { @MainActor in
            if let heavyMass = settleFeedbackMass {
                let lockDelay = duration * 0.90
                try? await Task.sleep(for: .seconds(lockDelay))
                guard !Task.isCancelled else { return }
                self.triggerFolderLockSettle(mass: heavyMass, direction: settleFeedbackDirection)
                let remaining = max(duration + 0.03 - lockDelay, 0.02)
                try? await Task.sleep(for: .seconds(remaining))
            } else {
                try? await Task.sleep(for: .seconds(duration + 0.03))
            }
            guard !Task.isCancelled else { return }
            isTransitioning = false
            transition = .none
            transitionStartDate = nil
            if let highlightedPath = self.highlightedPath {
                self.spinToHighlight(path: highlightedPath)
            }
        }
    }

    /// Fires immediate mass-weighted haptic, brass tumbler sound, and pawl kick when entering or leaving a folder.
    private func triggerFolderGravity(size: Int64, mass: Double, direction: Double) {
        let now = monotonicNow
        let syntheticSeam = RingsChartLayout.SeamDetent(
            targetRotation: 0,
            boundaryAngle: 0,
            positiveMass: mass,
            negativeMass: mass,
            wellRadius: 0.065
        )
        let speed = 2.0 + 4.5 * mass
        let crossing = DialFlywheel.SeamCrossing(
            seam: syntheticSeam,
            direction: direction,
            enteringMass: mass,
            speed: speed
        )
        pawl.trigger(direction: direction, mass: mass, speed: speed, reduceMotion: A11y.reduceMotion)
        if pawl.isActive {
            ensurePhysicsDriverRunning()
        }
        feedbackController.handle(crossings: [crossing], at: now, soundEnabled: dialSoundEnabled)
    }

    /// Subtle dead-stop mechanical lock click when a heavy multi-GB folder finishes winding open or unwinding closed.
    private func triggerFolderLockSettle(mass: Double, direction: Double) {
        let now = monotonicNow
        let syntheticSeam = RingsChartLayout.SeamDetent(
            targetRotation: 0,
            boundaryAngle: 0,
            positiveMass: mass,
            negativeMass: mass,
            wellRadius: 0.065
        )
        let crossing = DialFlywheel.SeamCrossing(
            seam: syntheticSeam,
            direction: direction,
            enteringMass: max(mass * 0.75, 0.35),
            speed: 1.6
        )
        feedbackController.handle(crossings: [crossing], at: now, soundEnabled: dialSoundEnabled)
    }

    private var chartAccessibilityLabel: String {
        let items = String(localized: "\(root.children.count) items")
        return String(localized: "Disk usage dial for \(root.name), \(items), total size \(ByteFormatter.formatFileSize(root.size))")
    }

    private var accessibilitySegmentList: some View {
        let segments = (layout?.segments ?? []).filter { $0.depth == 1 }
        return VStack {
            ForEach(segments, id: \.path) { segment in
                let percent = String(format: "%.1f", segment.fractionOfRoot * 100)
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(segment.name)
                    .accessibilityValue(
                        String(localized: "\(ByteFormatter.formatFileSize(segment.size)), \(percent) percent")
                    )
                    .accessibilityAddTraits(segment.kind == .directory ? .isButton : [])
                    .accessibilityAction {
                        guard segment.kind == .directory else { return }
                        onSelectDirectory(segment.path)
                    }
            }
        }
    }

    private var draggableSegment: RingsChartLayout.Segment? {
        guard isPointerInside else { return nil }
        guard let segment = layout?.segment(at: hoverLocation, rotation: flywheel.visualRotation) else {
            return nil
        }
        return isDraggable(segment) ? segment : nil
    }

    private func draggableSegment(at location: CGPoint) -> RingsChartLayout.Segment? {
        guard let segment = layout?.segment(at: location, rotation: flywheel.visualRotation), isDraggable(segment) else { return nil }
        return segment
    }

    private func isDraggable(_ segment: RingsChartLayout.Segment) -> Bool {
        allowsLocalFileActions && segment.depth >= 1 && (segment.kind == .directory || segment.kind == .file)
    }

    private func collectedFile(for segment: RingsChartLayout.Segment) -> CollectedFile {
        CollectedFile(
            path: segment.path, name: segment.name,
            size: segment.size, isDirectory: segment.kind == .directory
        )
    }

    private func protectedReason(for files: [CollectedFile]) -> String? {
        for file in files {
            if let message = ProtectedPaths.message(for: file.path, name: file.name) {
                return message
            }
        }
        return nil
    }
}

private struct ChartCanvasLayer: View {
    let layout: RingsChartLayout.Layout
    let transition: RingsChartMotion.TransitionKind
    let progress: Double
    let rotation: Double
    let pawlAngle: Double
    let centerReadout: RingsChartLayout.CenterReadout
    let highContrast: Bool
    let isDark: Bool

    private var bezelRotation: Double {
        guard progress < 0.9999 else { return rotation }
        switch transition {
        case .drillIn(_, _, _, let mass, _):
            return rotation + RingsChartMotion.transitionTwist(progress: progress, mass: mass, direction: 1.0)
        case .drillOut(_, _, _, let mass, _):
            return rotation + RingsChartMotion.transitionTwist(progress: progress, mass: mass, direction: -1.0)
        case .none, .centerBloom, .morph:
            return rotation
        }
    }

    var body: some View {
        Canvas { context, _ in
            ChartDrawing.drawMachinedBezel(
                layout: layout,
                rotation: bezelRotation,
                pawlAngle: pawlAngle,
                highContrast: highContrast,
                isDark: isDark,
                in: &context
            )

            if progress >= 0.9999 || transition == .none {
                for segment in layout.segments {
                    let rotated = RingsChartMotion.rotated(segment, by: rotation)
                    ChartDrawing.draw(
                        rotated, layout: layout, highlighted: false,
                        highContrast: highContrast, isDark: isDark,
                        centerReadout: centerReadout,
                        in: &context
                    )
                }
                return
            }

            switch transition {
            case .none:
                for segment in layout.segments {
                    let rotated = RingsChartMotion.rotated(segment, by: rotation)
                    ChartDrawing.draw(
                        rotated, layout: layout, highlighted: false,
                        highContrast: highContrast, isDark: isDark,
                        centerReadout: centerReadout,
                        in: &context
                    )
                }

            case .centerBloom(let mass, _):
                for segment in layout.segments {
                    let frame = RingsChartMotion.bloomFromCenter(segment, progress: progress, mass: mass)
                    drawAnimated(frame, layout: layout, rotation: rotation, in: &context)
                }

            case .morph(let previous, _):
                let frames = RingsChartMotion.morphFrames(from: previous, to: layout, progress: progress)
                for frame in frames {
                    let readout: RingsChartLayout.CenterReadout? = frame.segment.depth == 0
                        ? .root(name: frame.segment.name, size: frame.segment.size, freeBytes: layout.freeBytes)
                        : nil
                    drawAnimated(frame, layout: layout, rotation: rotation, readoutOverride: readout, in: &context)
                }

            case .drillIn(let previous, let anchor, let previousRotation, let mass, _):
                for segment in previous.segments {
                    if let frame = RingsChartMotion.drillInOutgoing(segment, anchorPath: anchor.path, progress: progress, mass: mass) {
                        drawAnimated(frame, layout: previous, rotation: previousRotation, in: &context)
                    }
                }
                for segment in layout.segments {
                    let frame = RingsChartMotion.drillInIncoming(segment, from: anchor, progress: progress, mass: mass)
                    drawAnimated(frame, layout: layout, rotation: rotation, in: &context)
                }

            case .drillOut(let previous, let targetAnchor, let previousRotation, let mass, _):
                for segment in layout.segments {
                    let frame = RingsChartMotion.drillOutIncoming(
                        segment,
                        progress: progress,
                        mass: mass,
                        targetAnchorPath: targetAnchor.path
                    )
                    drawAnimated(frame, layout: layout, rotation: rotation, in: &context)
                }
                for segment in previous.segments {
                    if let frame = RingsChartMotion.drillOutOutgoing(segment, into: targetAnchor, progress: progress, mass: mass) {
                        let startAngleShift = previousRotation * (1.0 - RingsChartMotion.criticallyDamped(progress, mass: mass))
                        drawAnimated(frame, layout: previous, rotation: startAngleShift, in: &context)
                    }
                }
            }
        }
    }

    private func drawAnimated(
        _ frame: RingsChartMotion.AnimatedSegment,
        layout: RingsChartLayout.Layout,
        rotation: Double,
        readoutOverride: RingsChartLayout.CenterReadout? = nil,
        in context: inout GraphicsContext
    ) {
        guard frame.opacity > 0.005 else { return }
        var layer = context
        layer.opacity = frame.opacity
        let rotated = RingsChartMotion.rotated(frame.segment, by: rotation)
        ChartDrawing.draw(
            rotated, layout: layout, highlighted: false,
            highContrast: highContrast, isDark: isDark,
            labelOpacity: frame.labelOpacity,
            centerReadout: readoutOverride ?? centerReadout,
            in: &layer
        )
    }
}

private struct HoverCanvasLayer: View {
    let layout: RingsChartLayout.Layout
    let hoveredPath: String?
    let hoverLocation: CGPoint
    let showTooltip: Bool
    let rotation: Double
    let liftProgress: Double
    let centerReadout: RingsChartLayout.CenterReadout
    let highContrast: Bool
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            guard let hoveredPath,
                  let segment = layout.segments.first(where: { $0.path == hoveredPath }) else {
                return
            }
            let rotated = RingsChartMotion.rotated(segment, by: rotation)
            let lifted = RingsChartMotion.hoveredGeometry(rotated, liftProgress: liftProgress)
            ChartDrawing.draw(
                lifted, layout: layout, highlighted: true,
                highContrast: highContrast, isDark: isDark,
                rimGlow: liftProgress * 0.55,
                centerReadout: centerReadout,
                in: &context
            )
            if showTooltip {
                ChartTipRenderer.draw(
                    name: segment.name, size: segment.size,
                    fractionOfRoot: segment.fractionOfRoot,
                    near: hoverLocation, highContrast: highContrast,
                    in: &context, bounds: size
                )
            }
        }
    }
}

private enum ChartDrawing {
    private static let vermilion = Color(red: 0.90, green: 0.28, blue: 0.18)

    /// Renders a machined precision-instrument bezel with recessed fixed-light depth,
    /// 72 rotating degree ticks, and a hinged mechanical 12 o'clock pawl.
    static func drawMachinedBezel(
        layout: RingsChartLayout.Layout,
        rotation: Double,
        pawlAngle: Double,
        highContrast: Bool,
        isDark: Bool,
        in context: inout GraphicsContext
    ) {
        let bezelRadius = layout.maxRadius + 7
        guard bezelRadius > 16 else { return }

        let baseColor: Color = isDark ? .white : .black
        let rect = CGRect(
            x: layout.center.x - bezelRadius,
            y: layout.center.y - bezelRadius,
            width: bezelRadius * 2,
            height: bezelRadius * 2
        )

        // Recessed machined groove beneath the bezel track (stays stationary under fixed overhead light).
        let channelRadius = bezelRadius + 2.5
        let channelRect = CGRect(
            x: layout.center.x - channelRadius,
            y: layout.center.y - channelRadius,
            width: channelRadius * 2,
            height: channelRadius * 2
        )
        let channelPath = Path(ellipseIn: channelRect)
        let channelColors: [Color] = isDark
            ? [Color.black.opacity(0.45), Color.white.opacity(0.08)]
            : [Color.black.opacity(0.14), Color.white.opacity(0.50)]
        let channelShading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: channelColors),
            startPoint: CGPoint(x: channelRect.minX, y: channelRect.minY),
            endPoint: CGPoint(x: channelRect.maxX, y: channelRect.maxY)
        )
        context.stroke(channelPath, with: channelShading, lineWidth: 5.5)

        // Crisp metallic bevel rim lit from fixed top-left light source.
        let track = Path(ellipseIn: rect)
        let rimColors: [Color] = isDark
            ? [Color.white.opacity(highContrast ? 0.42 : 0.24), Color.white.opacity(0.06), Color.black.opacity(0.42)]
            : [Color.white.opacity(0.75), Color.black.opacity(0.10), Color.black.opacity(highContrast ? 0.36 : 0.22)]
        let rimShading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: rimColors),
            startPoint: CGPoint(x: rect.minX, y: rect.minY),
            endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        context.stroke(track, with: rimShading, lineWidth: 1.1)

        // 72 hairline degree ticks (every 5°), turning cleanly underneath the fixed light.
        let tickCount = 72
        for i in 0..<tickCount {
            let angle = Double(i) * (2.0 * .pi / Double(tickCount)) + rotation
            let isCardinal = i % 18 == 0
            let isMajor = i % 6 == 0
            let length: CGFloat = isCardinal ? 7.5 : (isMajor ? 5.0 : 3.0)
            let innerR = bezelRadius
            let outerR = bezelRadius + length
            var tick = Path()
            tick.move(to: CGPoint(
                x: layout.center.x + cos(angle) * innerR,
                y: layout.center.y + sin(angle) * innerR
            ))
            tick.addLine(to: CGPoint(
                x: layout.center.x + cos(angle) * outerR,
                y: layout.center.y + sin(angle) * outerR
            ))
            let alpha = isCardinal
                ? (highContrast ? 0.78 : 0.46)
                : (isMajor ? (highContrast ? 0.52 : 0.28) : (highContrast ? 0.32 : 0.14))
            context.stroke(tick, with: .color(baseColor.opacity(alpha)), lineWidth: isCardinal ? 1.25 : 0.75)
        }

        // Hinged 12 o'clock mechanical index pawl: pivots at base midpoint; tip kicks with tangential travel.
        let tipY = layout.center.y - bezelRadius - 1.5
        let baseY = tipY - 8.0
        let pivot = CGPoint(x: layout.center.x, y: baseY)
        var pawlContext = context
        pawlContext.translateBy(x: pivot.x, y: pivot.y)
        // Flipped canvas (+x right, +y down): rotating by -pawlAngle deflects the downward tip to +x on clockwise travel.
        if abs(pawlAngle) > 1e-5 {
            pawlContext.rotate(by: .radians(-pawlAngle))
        }
        var pointer = Path()
        pointer.move(to: CGPoint(x: 0, y: tipY - baseY))
        pointer.addLine(to: CGPoint(x: -4.4, y: 0))
        pointer.addLine(to: CGPoint(x: 4.4, y: 0))
        pointer.closeSubpath()
        pawlContext.fill(pointer, with: .color(vermilion))
        pawlContext.stroke(pointer, with: .color(Color.black.opacity(isDark ? 0.40 : 0.22)), lineWidth: 0.6)

        // Subtle machined pivot pin at the pawl hinge.
        let pinRect = CGRect(x: -1.35, y: -1.35, width: 2.7, height: 2.7)
        pawlContext.fill(
            Path(ellipseIn: pinRect),
            with: .color(isDark ? Color.white.opacity(0.65) : Color.black.opacity(0.45))
        )
    }

    static func draw(
        _ segment: RingsChartLayout.Segment,
        layout: RingsChartLayout.Layout,
        highlighted: Bool,
        highContrast: Bool,
        isDark: Bool,
        labelOpacity: Double = 1.0,
        rimGlow: Double = 0.0,
        centerReadout: RingsChartLayout.CenterReadout? = nil,
        in context: inout GraphicsContext
    ) {
        let seamColor: Color = isDark
            ? .black.opacity(highContrast ? 0.75 : 0.45)
            : .black.opacity(highContrast ? 0.65 : 0.26)
        let borderWidth = RingsChartLayout.borderWidth * (highContrast ? 1.4 : 1)
        let isFreeSpace = segment.path == FreeSpaceInfo.sentinelPath
        let rgb = isFreeSpace
            ? (highlighted ? ChartPalette.freeSpaceHighlighted : ChartPalette.freeSpace)
            : ChartPalette.fill(
                position: segment.colorPosition,
                depth: segment.depth,
                highlighted: highlighted
            )

        if segment.depth == 0 {
            guard segment.outerRadius > 0.5 else { return }
            let fill = ChartPalette.centerColor(highlighted: highlighted)
            let hubRect = CGRect(
                x: layout.center.x - segment.outerRadius,
                y: layout.center.y - segment.outerRadius,
                width: segment.outerRadius * 2,
                height: segment.outerRadius * 2
            )
            let disk = Path(ellipseIn: hubRect)
            context.fill(disk, with: .color(fill))

            // Fixed off-center top-left overhead specular dome shading so the hub reads as solid anodized metal.
            let lightCenter = CGPoint(
                x: layout.center.x - segment.outerRadius * 0.30,
                y: layout.center.y - segment.outerRadius * 0.30
            )
            let domeColors: [Color] = isDark
                ? [Color.white.opacity(0.13), Color.white.opacity(0.02), Color.black.opacity(0.24)]
                : [Color.white.opacity(0.48), Color.white.opacity(0.06), Color.black.opacity(0.10)]
            let domeShading = GraphicsContext.Shading.radialGradient(
                Gradient(colors: domeColors),
                center: lightCenter,
                startRadius: 0,
                endRadius: segment.outerRadius * 1.45
            )
            context.fill(disk, with: domeShading)
            context.stroke(disk, with: .color(seamColor), lineWidth: borderWidth)

            // Recessed inner bevel ring under fixed directional light.
            if segment.outerRadius > 10 {
                let insetR = segment.outerRadius - 3
                let bevelRect = CGRect(
                    x: layout.center.x - insetR,
                    y: layout.center.y - insetR,
                    width: insetR * 2,
                    height: insetR * 2
                )
                let bevel = Path(ellipseIn: bevelRect)
                let bevelColors: [Color] = isDark
                    ? [Color.white.opacity(0.22), Color.white.opacity(0.04), Color.black.opacity(0.35)]
                    : [Color.white.opacity(0.75), Color.white.opacity(0.15), Color.black.opacity(0.16)]
                let bevelShading = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: bevelColors),
                    startPoint: CGPoint(x: bevelRect.minX, y: bevelRect.minY),
                    endPoint: CGPoint(x: bevelRect.maxX, y: bevelRect.maxY)
                )
                context.stroke(bevel, with: bevelShading, lineWidth: 0.85)
            }

            if rimGlow > 0.01 {
                context.stroke(disk, with: .color(.white.opacity(rimGlow)), lineWidth: 1.4)
            }
            if labelOpacity > 0.01 {
                var labelContext = context
                labelContext.opacity *= labelOpacity
                let readout = centerReadout ?? .root(
                    name: segment.name,
                    size: segment.size,
                    freeBytes: layout.freeBytes
                )
                drawCenterLabel(for: readout, outerRadius: segment.outerRadius, layout: layout, in: &labelContext)
            }
            return
        }

        guard segment.outerRadius > segment.innerRadius + 0.25, segment.sweep > 0.0005 else { return }
        let sector = sectorPath(for: segment, center: layout.center)

        // Subtle inner-to-outer radial shading for machined enamel depth.
        let innerShade = Color(
            red: max(0, rgb.red * 0.90),
            green: max(0, rgb.green * 0.90),
            blue: max(0, rgb.blue * 0.90)
        )
        let outerShade = Color(
            red: min(1, rgb.red * 1.06),
            green: min(1, rgb.green * 1.06),
            blue: min(1, rgb.blue * 1.06)
        )
        let shading = GraphicsContext.Shading.radialGradient(
            Gradient(colors: [innerShade, rgb.color, outerShade]),
            center: layout.center,
            startRadius: segment.innerRadius,
            endRadius: segment.outerRadius
        )
        context.fill(sector, with: shading)
        context.stroke(sector, with: .color(seamColor), lineWidth: borderWidth)

        if rimGlow > 0.01 {
            context.stroke(sector, with: .color(.white.opacity(rimGlow)), lineWidth: 1.5)
        }
        if labelOpacity > 0.01 {
            let labelColor: Color = rgb.prefersDarkLabel ? .black : .white
            var labelContext = context
            labelContext.opacity *= labelOpacity
            drawSectorLabel(for: segment, layout: layout, color: labelColor, in: &labelContext)
        }

        if segment.hasHiddenChildren {
            var edge = Path()
            edge.addArc(
                center: layout.center,
                radius: segment.outerRadius + RingsChartLayout.continuedEdgeGap,
                startAngle: .radians(segment.startAngle),
                endAngle: .radians(segment.startAngle + segment.sweep),
                clockwise: false
            )
            context.stroke(
                edge, with: .color(rgb.color),
                lineWidth: RingsChartLayout.continuedEdgeWidth
            )
        }
    }

    private static func sectorPath(
        for segment: RingsChartLayout.Segment, center: CGPoint
    ) -> Path {
        var path = Path()
        let a0 = segment.startAngle
        let a1 = segment.startAngle + segment.sweep
        path.move(to: CGPoint(
            x: center.x + cos(a0) * segment.innerRadius,
            y: center.y + sin(a0) * segment.innerRadius
        ))
        path.addArc(
            center: center, radius: segment.outerRadius,
            startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false
        )
        path.addLine(to: CGPoint(
            x: center.x + cos(a1) * segment.innerRadius,
            y: center.y + sin(a1) * segment.innerRadius
        ))
        path.addArc(
            center: center, radius: segment.innerRadius,
            startAngle: .radians(a1), endAngle: .radians(a0), clockwise: true
        )
        path.closeSubpath()
        return path
    }

    private static func drawSectorLabel(
        for segment: RingsChartLayout.Segment,
        layout: RingsChartLayout.Layout,
        color: Color,
        in context: inout GraphicsContext
    ) {
        let midRadius = (segment.innerRadius + segment.outerRadius) / 2
        let thickness = segment.outerRadius - segment.innerRadius
        let arcLength = CGFloat(segment.sweep) * midRadius
        guard thickness >= 12, arcLength >= 30 else { return }

        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40)
        var glyphs: [GraphicsContext.ResolvedText] = []
        glyphs.reserveCapacity(segment.name.count)
        for character in segment.name {
            glyphs.append(context.resolve(
                Text(String(character))
                    .font(.caption2)
                    .foregroundColor(color)
            ))
        }

        let glyphWidths: [CGFloat] = glyphs.map { $0.measure(in: unbounded).width }
        let totalWidth: CGFloat = glyphWidths.reduce(0, +)
        let lineHeight: CGFloat = glyphs.first?.measure(in: unbounded).height ?? 12
        guard totalWidth <= arcLength * 0.85, lineHeight <= thickness * 0.85 else { return }

        let bisector = segment.startAngle + segment.sweep / 2
        let readsReversed = sin(bisector) > 0
        let totalAngle = Double(totalWidth / midRadius)
        var cursor = readsReversed ? bisector + totalAngle / 2 : bisector - totalAngle / 2

        for (index, glyph) in glyphs.enumerated() {
            let glyphAngle = Double(glyphWidths[index] / midRadius)
            let angle = readsReversed ? cursor - glyphAngle / 2 : cursor + glyphAngle / 2
            var glyphContext = context
            glyphContext.translateBy(
                x: layout.center.x + cos(angle) * midRadius,
                y: layout.center.y + sin(angle) * midRadius
            )
            glyphContext.rotate(by: .radians(readsReversed ? angle - .pi / 2 : angle + .pi / 2))
            glyphContext.draw(glyph, at: .zero)
            cursor += readsReversed ? -glyphAngle : glyphAngle
        }
    }

    private static func drawCenterLabel(
        for readout: RingsChartLayout.CenterReadout,
        outerRadius: CGFloat,
        layout: RingsChartLayout.Layout,
        in context: inout GraphicsContext
    ) {
        let maxWidth = outerRadius * 1.54
        let maxHeight = outerRadius * 1.64
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40)

        var lines: [GraphicsContext.ResolvedText] = []
        let showIndexDot: Bool

        switch readout {
        case .root(let name, let size, let freeBytes):
            showIndexDot = false
            lines.append(context.resolve(
                Text(truncatedLabel(name, maxWidth: maxWidth, font: .system(size: 11.5, weight: .semibold), in: context))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
            ))
            lines.append(context.resolve(
                Text(ByteFormatter.formatFileSize(size))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.84))
            ))
            if let free = freeBytes {
                lines.append(context.resolve(
                    Text("\(ByteFormatter.formatFileSize(free)) free")
                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                ))
            }

        case .indexed(let name, let size, let shareFraction, let isFreeSpace):
            showIndexDot = true
            let pct = shareFraction * 100
            let pctText = pct >= 9.95 ? String(format: "%.0f%%", pct) : String(format: "%.1f%%", pct)
            let subtitle = isFreeSpace ? "\(pctText) free" : pctText
            lines.append(context.resolve(
                Text(truncatedLabel(name, maxWidth: maxWidth, font: .system(size: 11, weight: .semibold), in: context))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
            ))
            lines.append(context.resolve(
                Text(ByteFormatter.formatFileSize(size))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.92))
            ))
            lines.append(context.resolve(
                Text(subtitle)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            ))
        }

        var sizes = lines.map { $0.measure(in: unbounded) }
        if sizes.count > 1 && sizes[0].width > maxWidth {
            lines.removeFirst()
            sizes.removeFirst()
        }
        let dotHeight: CGFloat = showIndexDot ? 7 : 0
        while lines.count > 1, sizes.last!.width > maxWidth
            || dotHeight + sizes.reduce(0, { $0 + $1.height }) + CGFloat(sizes.count - 1) * 2 > maxHeight
        {
            lines.removeLast()
            sizes.removeLast()
        }
        guard let firstSize = sizes.first, firstSize.width <= maxWidth else { return }

        let totalHeight = dotHeight + sizes.reduce(0) { $0 + $1.height } + CGFloat(sizes.count - 1) * 2
        var y = layout.center.y - totalHeight / 2

        if showIndexDot {
            let dotR: CGFloat = 2.4
            let dotRect = CGRect(
                x: layout.center.x - dotR,
                y: y + 1.0,
                width: dotR * 2,
                height: dotR * 2
            )
            context.fill(Path(ellipseIn: dotRect), with: .color(vermilion))
            y += dotHeight
        }

        for (line, size) in zip(lines, sizes) {
            context.draw(line, at: CGPoint(x: layout.center.x, y: y + size.height / 2))
            y += size.height + 2
        }
    }

    private static func truncatedLabel(
        _ text: String,
        maxWidth: CGFloat,
        font: Font,
        in context: GraphicsContext
    ) -> String {
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40)
        if context.resolve(Text(text).font(font)).measure(in: unbounded).width <= maxWidth {
            return text
        }
        var chars = Array(text)
        while chars.count > 2 {
            chars.removeLast()
            let candidate = String(chars) + "…"
            if context.resolve(Text(candidate).font(font)).measure(in: unbounded).width <= maxWidth {
                return candidate
            }
        }
        return text
    }
}
