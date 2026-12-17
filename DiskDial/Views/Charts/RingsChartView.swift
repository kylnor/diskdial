import AppKit
import SwiftUI

struct RingsChartView: View {
    let root: ChartItem
    var freeBytes: Int64? = nil
    var allowsLocalFileActions = true
    var highlightedPath: String? = nil
    /// True while a scan still feeds this chart. Wedges then keep their places and chase their sizes.
    var isLive = false
    let onSelectDirectory: (String) -> Void
    let onSelectCenter: () -> Void

    @Environment(Collector.self) private var collector
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TumblerSoundEngine.defaultsKey) private var dialSoundEnabled = TumblerSoundEngine.defaultEnabled

    @State private var layout: RingsChartLayout.Layout?

    /// Every moving part. The timeline below is the only clock that steps it.
    @State private var stage = DialStage()
    @State private var clockRunning = false
    @State private var revision = 0
    @State private var velocityTracker = AngularVelocityTracker()
    @State private var feedbackController = TumblerFeedbackController()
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

    @State private var isPointerInside = false
    @State private var inputMonitor: Any?
    @State private var windowNumber: Int?

    @State private var hoveredPath: String?
    @State private var hoverLocation: CGPoint = .zero
    @State private var lastTapOpenedFolder = false

    @State private var layoutSide: CGFloat = 0
    @State private var resizeTask: Task<Void, Never>?

    private struct LayoutInputs: Equatable {
        let root: ChartItem
        let freeBytes: Int64?
        let isLive: Bool
    }

    private var flywheel: DialFlywheel {
        get { stage.flywheel }
        nonmutating set { stage.flywheel = newValue }
    }

    private func wake() {
        stage.stayAwake()
        if !clockRunning { clockRunning = true }
        revision &+= 1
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
                stage.releasePress()
                collector.flagDraggedProtected(protectedReason(for: files))
            } onEnd: { _ in
                collector.flagDraggedProtected(nil)
            }
            .contextMenu {
                if !stage.isDrilling, let segment = draggableSegment {
                    FileActionsMenu(file: collectedFile(for: segment), collector: collector)
                }
            }
            .background(WindowNumberReader { windowNumber = $0 })
            .accessibilityLabel(chartAccessibilityLabel)
            .accessibilityChildren {
                accessibilitySegmentList
            }
            .onAppear {
                installInputMonitorIfNeeded()
            }
            .onChange(of: LayoutInputs(root: root, freeBytes: freeBytes, isLive: isLive), initial: true) {
                show(side: side)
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
        TimelineView(.animation(paused: !clockRunning)) { timeline in
            let frame = frame(at: timeline.date, revision: revision)
            ZStack {
                if let frame {
                    Canvas { context, _ in
                        DialDrawing.draw(
                            frame, highContrast: contrast == .increased,
                            isDark: colorScheme == .dark, in: &context
                        )
                    }
                    .allowsHitTesting(false)
                    if !frame.isDrilling || frame.isHeld {
                        HoverCanvasLayer(
                            frame: frame,
                            path: hoveredPath ?? highlightedPath,
                            location: hoverLocation,
                            showTooltip: hoveredPath != nil && activeGestureOwner == .none && !frame.isDrilling,
                            lift: hoveredPath != nil ? frame.hoverLift : 1,
                            highContrast: contrast == .increased,
                            isDark: colorScheme == .dark
                        )
                        .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(width: renderSide, height: renderSide)
        .scaleEffect(scale)
    }

    /// Steps the dial to this display frame and describes it. `revision` makes input redraw at once.
    private func frame(at date: Date, revision _: Int) -> DialStage.Frame? {
        stage.advance(to: date)
        // Reacting inside the update would give the timeline a new date and draw this frame again.
        if clockRunning, stage.claimFollowUp() {
            Task { @MainActor in
                stage.finishFollowUp()
                finishTick()
            }
        }
        return stage.frame(isInteracting: activeGestureOwner != .none)
    }

    /// Plays what happened in the last frame and stops the clock when nothing moves.
    private func finishTick() {
        for event in stage.takeEvents() {
            switch event {
            case .crossings(let crossings):
                processCrossings(crossings, at: monotonicNow, reduceMotion: A11y.reduceMotion)
            case .brokeLoose(let mass, let direction):
                clearHover()
                triggerFolderGravity(mass: mass, direction: direction)
            case .landed(let mass, let direction):
                if mass >= 0.45 { triggerFolderLockSettle(mass: mass, direction: direction) }
            case .changedFolder:
                layout = stage.settledLayout
                if let highlightedPath { spinToHighlight(path: highlightedPath) }
            }
        }
        if isPointerInside, !stage.isDrilling, stage.isRearranging || hoveredPath == nil {
            updateHoverFromCurrentRotation()
        }
        if !stage.needsFrames { clockRunning = false }
    }

    private func handleHoverPhase(_ phase: HoverPhase, scale: CGFloat) {
        switch phase {
        case .active(let location):
            if !isPointerInside {
                isPointerInside = true
                feedbackController.prepare(soundEnabled: dialSoundEnabled)
            }
            let point = CGPoint(x: location.x / scale, y: location.y / scale)
            hoverLocation = point
            guard !stage.isDrilling else {
                if !stage.isHeld { clearHover() }
                return
            }
            updateHoverFromCurrentRotation()
        case .ended:
            isPointerInside = false
            stage.releasePress()
            wake()
            clearHover()
        }
    }

    private func handleTap(at location: CGPoint, scale: CGFloat) {
        if suppressNextTap {
            suppressNextTap = false
            return
        }
        let point = CGPoint(x: location.x / scale, y: location.y / scale)
        guard let segment = stage.segment(at: point) else { return }
        if segment.depth == 0 {
            // The second click of a double click lands on the hub the first one made. It is not a way out.
            let isDoubleClick = (NSApp.currentEvent?.clickCount ?? 1) > 1
            if isDoubleClick && lastTapOpenedFolder { return }
            lastTapOpenedFolder = false
            stage.clickPress()
            wake()
            onSelectCenter()
        } else if let folder = segment.folderToOpen {
            lastTapOpenedFolder = true
            stage.clickPress()
            wake()
            onSelectDirectory(folder)
        }
    }

    private func fileDragPayload(at location: CGPoint, scale: CGFloat) -> [CollectedFile] {
        guard !stage.isDrilling, activeGestureOwner == .none else { return [] }
        let point = CGPoint(x: location.x / scale, y: location.y / scale)
        if layout?.isInBezelRing(point) == true { return [] }
        return draggableSegment(at: point).map { [collectedFile(for: $0)] } ?? []
    }

    private func handleSideChange(_ newSide: CGFloat) {
        if layout == nil, newSide > 0 {
            show(side: newSide)
            return
        }
        resizeTask?.cancel()
        resizeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            resize(to: newSide)
        }
    }

    private func cleanupOnDisappear() {
        if let inputMonitor {
            NSEvent.removeMonitor(inputMonitor)
            self.inputMonitor = nil
        }
        resizeTask?.cancel()
        trackpadIdleTask?.cancel()
        clockRunning = false
        activeGestureOwner = .none
        suppressingNativeMomentum = false
        stage.reset()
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
        guard let layout, scale > 0 else { return }
        let startPoint = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
        if activeGestureOwner == .none {
            guard layout.isInBezelRing(startPoint) else { return }
            stage.cancelSpin()
            flywheel.cancelCoast()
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
        guard activeGestureOwner == .none || activeGestureOwner == .rotate else { return }
        let now = monotonicNow
        if activeGestureOwner == .none {
            stage.cancelSpin()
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

    private func installInputMonitorIfNeeded() {
        guard inputMonitor == nil else { return }
        inputMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .leftMouseDown, .leftMouseUp, .leftMouseDragged]
        ) { event in
            if event.type == .scrollWheel { return handleScrollWheel(event) }
            handleMouse(event)
            return event
        }
    }

    /// Lets a folder give under the pointer. The click itself still arrives as a tap.
    private func handleMouse(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if let windowNumber, event.windowNumber != windowNumber { return }
            guard isPointerInside, !A11y.reduceMotion else { return }
            if let mass = stage.pressFolder(at: hoverLocation) { triggerPressTick(mass: mass) }
            wake()
        case .leftMouseDragged:
            guard hypot(event.deltaX, event.deltaY) > 2 else { return }
            stage.releasePress()
        default:
            stage.releasePress()
            wake()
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
                suppressingNativeMomentum = true
                releaseFlywheelCoast(velocity: velocity)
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

        guard isPointerInside else { return event }

        // Let horizontal two-finger back/forward swipe pass through untouched.
        guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
              abs(event.scrollingDeltaY) > 0.01 else {
            return event
        }

        if event.hasPreciseScrollingDeltas {
            guard activeGestureOwner == .none || activeGestureOwner == .trackpadScroll else { return nil }
            let isBegin = event.phase == .began || activeGestureOwner != .trackpadScroll
            if isBegin {
                stage.cancelSpin()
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
            stage.cancelSpin()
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
            }
            wake()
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
        wake()
    }

    private func releaseFlywheelCoast(velocity: Double) {
        let detents = layout?.seamDetents ?? []
        flywheel.releaseCoast(velocity: velocity, detents: detents, reduceMotion: A11y.reduceMotion)
        wake()
    }

    // MARK: - Feedback

    private func processCrossings(_ crossings: [DialFlywheel.SeamCrossing], at now: Double, reduceMotion: Bool) {
        guard !crossings.isEmpty else { return }
        if !reduceMotion, let strongest = crossings.max(by: { $0.enteringMass < $1.enteringMass }) {
            stage.pawl.trigger(
                direction: strongest.direction,
                mass: strongest.enteringMass,
                speed: strongest.speed,
                reduceMotion: false
            )
            wake()
        }
        feedbackController.handle(crossings: crossings, at: now, soundEnabled: dialSoundEnabled)
    }

    private func updateHoverFromCurrentRotation() {
        guard isPointerInside, !stage.isDrilling else { return }
        let next = stage.segment(at: hoverLocation)?.path
        guard next != hoveredPath else { return }
        hoveredPath = next
        stage.startHoverLift(animated: !A11y.reduceMotion)
        wake()
    }

    private func clearHover() {
        guard hoveredPath != nil else { return }
        hoveredPath = nil
    }

    private func spinToHighlight(path: String) {
        guard !stage.isDrilling, stage.spin(to: path, animated: !A11y.reduceMotion) else { return }
        activeGestureOwner = .none
        suppressingNativeMomentum = false
        wake()
    }

    // MARK: - Folders

    private func show(side: CGFloat) {
        guard side > 0 else { return }
        resize(to: side)
        let previousPath = stage.folderPath
        stage.show(root, freeBytes: freeBytes, isLive: isLive, animated: !A11y.reduceMotion)
        layout = stage.settledLayout

        if previousPath != nil, previousPath != stage.folderPath {
            trackpadIdleTask?.cancel()
            activeGestureOwner = .none
            suppressingNativeMomentum = false
            if !stage.isHeld { clearHover() }
        }
        if !stage.isDrilling, previousPath != stage.folderPath, let highlightedPath {
            spinToHighlight(path: highlightedPath)
        }
        wake()
    }

    private func resize(to side: CGFloat) {
        layoutSide = side
        stage.resize(to: side)
        layout = stage.settledLayout
        wake()
    }

    /// A light tick as a folder goes down. The weight comes with the clunk when it breaks loose.
    private func triggerPressTick(mass: Double) {
        let tick = RingsChartLayout.SeamDetent(
            targetRotation: 0, boundaryAngle: 0, positiveMass: mass, negativeMass: mass, wellRadius: 0.065
        )
        let crossing = DialFlywheel.SeamCrossing(
            seam: tick, direction: 1, enteringMass: 0.12 + 0.2 * mass, speed: 1.2
        )
        feedbackController.handle(crossings: [crossing], at: monotonicNow, soundEnabled: dialSoundEnabled)
    }

    /// Fires mass-weighted haptic, brass tumbler sound, and pawl kick when a folder breaks loose either way.
    private func triggerFolderGravity(mass: Double, direction: Double) {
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
        stage.pawl.trigger(direction: direction, mass: mass, speed: speed, reduceMotion: A11y.reduceMotion)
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
        guard let segment = stage.segment(at: hoverLocation) else {
            return nil
        }
        return isDraggable(segment) ? segment : nil
    }

    private func draggableSegment(at location: CGPoint) -> RingsChartLayout.Segment? {
        guard let segment = stage.segment(at: location), isDraggable(segment) else { return nil }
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

private struct HoverCanvasLayer: View {
    let frame: DialStage.Frame
    let path: String?
    let location: CGPoint
    let showTooltip: Bool
    let lift: Double
    let highContrast: Bool
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            guard let path, var item = frame.items.first(where: { $0.segment.path == path }) else { return }
            let segment = item.segment
            item.segment = RingsChartMotion.rotated(segment, by: frame.rotation)
            var highlight = RingsChartMotion.easeOutCubic(lift)
            if item.hub == .disc {
                // The hub is either lit or not, so it fades over the one beneath it.
                item.opacity *= highlight
                highlight = 1
            }
            DialDrawing.draw(
                item, layout: frame.layout, highlight: highlight,
                highContrast: highContrast, isDark: isDark,
                rimGlow: lift * 0.55, in: &context
            )
            if segment.smallItems != nil { redrawSiblings(over: segment, in: &context) }
            if showTooltip {
                ChartTipRenderer.draw(
                    name: segment.name, size: segment.size,
                    fractionOfRoot: segment.fractionOfRoot,
                    count: segment.smallItems?.count,
                    near: location, highContrast: highContrast,
                    in: &context, bounds: size
                )
            }
        }
    }

    /// While a scan runs, wedges lie over the gray one. Lighting it must not cover them.
    private func redrawSiblings(over segment: RingsChartLayout.Segment, in context: inout GraphicsContext) {
        let end = segment.startAngle + segment.sweep
        for var item in frame.items
        where item.segment.depth == segment.depth && item.segment.smallItems == nil
            && item.segment.startAngle + item.segment.sweep > segment.startAngle
            && item.segment.startAngle < end {
            item.segment = RingsChartMotion.rotated(item.segment, by: frame.rotation)
            DialDrawing.draw(
                item, layout: frame.layout, highContrast: highContrast, isDark: isDark, in: &context
            )
        }
    }
}
