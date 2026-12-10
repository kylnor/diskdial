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

    @State private var layout: RingsChartLayout.Layout?
    @State private var transition: RingsChartMotion.TransitionKind = .none
    @State private var transitionStartDate: Date?
    @State private var isTransitioning = false
    @State private var transitionTask: Task<Void, Never>?

    @State private var dialRotation: Double = 0
    @State private var lastTopSegmentPath: String?
    @State private var gestureBaseRotation: Double?

    // Analytic programmatic spin (e.g. aligning a Safe-to-Clear item to 12 o'clock)
    @State private var spinFromRotation: Double = 0
    @State private var spinToRotation: Double = 0
    @State private var spinStartDate: Date?
    @State private var spinDuration: Double = 0
    @State private var spinMass: Double = 0.5
    @State private var isSpinning = false
    @State private var spinTask: Task<Void, Never>?

    // Analytic inertial coast for non-precise mouse wheel clicks
    @State private var coastStartRotation: Double = 0
    @State private var coastVelocity: Double = 0
    @State private var coastStartDate: Date?
    @State private var coastMass: Double = 0.5
    @State private var isCoasting = false
    @State private var coastTask: Task<Void, Never>?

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

    private var isTimelineActive: Bool {
        isTransitioning || isHoverAnimating || isSpinning || isCoasting
    }

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height).rounded(.down)
            let renderSide = layoutSide > 0 ? layoutSide : side
            let scale = renderSide > 0 ? side / renderSide : 1
            TimelineView(.animation(paused: !isTimelineActive)) { timeline in
                let now = timeline.date
                let progress = currentTransitionProgress(at: now)
                let liftProgress = currentHoverLiftProgress(at: now)
                let activeRotation = currentRotation(at: now)
                let activeHighlight = hoveredPath ?? highlightedPath
                let activeLift = hoveredPath != nil ? liftProgress : (highlightedPath != nil ? 1.0 : 0.0)
                ZStack {
                    if let layout {
                        ChartCanvasLayer(
                            layout: layout,
                            transition: transition,
                            progress: progress,
                            rotation: activeRotation,
                            highContrast: contrast == .increased,
                            isDark: colorScheme == .dark
                        )
                        .allowsHitTesting(false)
                        HoverCanvasLayer(
                            layout: layout,
                            hoveredPath: activeHighlight,
                            hoverLocation: hoverLocation,
                            showTooltip: hoveredPath != nil,
                            rotation: activeRotation,
                            liftProgress: activeLift,
                            highContrast: contrast == .increased,
                            isDark: colorScheme == .dark
                        )
                        .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: renderSide, height: renderSide)
            .scaleEffect(scale)
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    isPointerInside = true
                    guard !isTransitioning else {
                        if hoveredPath != nil { clearHover() }
                        return
                    }
                    let point = CGPoint(x: location.x / scale, y: location.y / scale)
                    hoverLocation = point
                    let activeRotation = currentRotation(at: Date())
                    let nextHovered = layout?.segment(at: point, rotation: activeRotation)?.path
                    if nextHovered != hoveredPath {
                        hoveredPath = nextHovered
                        startHoverLift(active: nextHovered != nil)
                    }
                case .ended:
                    isPointerInside = false
                    clearHover()
                }
            }
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    guard !isTransitioning else { return }
                    let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                    let activeRotation = currentRotation(at: Date())
                    guard let segment = layout?.segment(at: point, rotation: activeRotation) else { return }
                    if segment.depth == 0 {
                        onSelectCenter()
                    } else if segment.kind == .directory {
                        onSelectDirectory(segment.path)
                    }
                }
            )
            .simultaneousGesture(
                RotateGesture()
                    .onChanged { value in
                        guard !isTransitioning else { return }
                        cancelSpinAndCoast()
                        if gestureBaseRotation == nil {
                            gestureBaseRotation = dialRotation
                        }
                        if let base = gestureBaseRotation {
                            applyScrubRotation(base + value.rotation.radians)
                        }
                    }
                    .onEnded { _ in
                        gestureBaseRotation = nil
                    }
            )
            .fileDrag { location in
                guard !isTransitioning else { return [] }
                let point = CGPoint(x: location.x / scale, y: location.y / scale)
                return draggableSegment(at: point).map { [collectedFile(for: $0)] } ?? []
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
            .onChange(of: side) { _, newSide in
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
            .onDisappear {
                if let scrollMonitor {
                    NSEvent.removeMonitor(scrollMonitor)
                    self.scrollMonitor = nil
                }
                resizeTask?.cancel()
                transitionTask?.cancel()
                hoverTask?.cancel()
                spinTask?.cancel()
                coastTask?.cancel()
                isTransitioning = false
                isHoverAnimating = false
                isSpinning = false
                isCoasting = false
                transitionStartDate = nil
                hoverStartDate = nil
                spinStartDate = nil
                coastStartDate = nil
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    // MARK: - Rotation & Haptics

    private func currentRotation(at date: Date) -> Double {
        if isSpinning, let start = spinStartDate, spinDuration > 0 {
            let rawT = RingsChartMotion.progress(elapsed: date.timeIntervalSince(start), duration: spinDuration)
            let eased = RingsChartMotion.criticallyDamped(rawT, mass: spinMass)
            return spinFromRotation + (spinToRotation - spinFromRotation) * eased
        }
        if isCoasting, let start = coastStartDate {
            return RingsChartMotion.analyticCoast(
                startRotation: coastStartRotation,
                initialVelocity: coastVelocity,
                elapsed: date.timeIntervalSince(start),
                mass: coastMass
            )
        }
        return dialRotation
    }

    private func installScrollMonitorIfNeeded() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            handleScrollWheel(event)
        }
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard isPointerInside, !isTransitioning else { return event }
        if let windowNumber, event.windowNumber != windowNumber { return event }
        // Let horizontal two-finger back/forward swipe pass through untouched.
        guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
              abs(event.scrollingDeltaY) > 0.01 else {
            return event
        }

        let mass = RingsChartMotion.massFactor(forBytes: root.size)
        if event.hasPreciseScrollingDeltas {
            cancelSpinAndCoast()
            // Scale subtle weight into trackpad scrubbing sensitivity.
            let sensitivity = 0.0085 - 0.0022 * mass
            let deltaRadians = Double(event.scrollingDeltaY) * sensitivity
            applyScrubRotation(dialRotation + deltaRadians)
        } else {
            // Stepped mouse wheel: kick a mass-weighted analytic flywheel coast.
            let settled = currentRotation(at: Date())
            let impulse = Double(event.scrollingDeltaY) * (0.45 - 0.12 * mass)
            startAnalyticCoast(from: settled, velocity: impulse, mass: mass)
        }
        return nil
    }

    private func applyScrubRotation(_ nextRotation: Double) {
        dialRotation = nextRotation
        checkTopCrossingHaptic(at: nextRotation)
        if isPointerInside {
            hoveredPath = layout?.segment(at: hoverLocation, rotation: nextRotation)?.path
        }
    }

    private func checkTopCrossingHaptic(at rotation: Double) {
        guard let topPath = layout?.topSegment(forRotation: rotation)?.path else { return }
        if let previous = lastTopSegmentPath, previous != topPath {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        lastTopSegmentPath = topPath
    }

    private func cancelSpinAndCoast() {
        if isSpinning || isCoasting {
            dialRotation = currentRotation(at: Date())
        }
        spinTask?.cancel()
        coastTask?.cancel()
        isSpinning = false
        isCoasting = false
        spinStartDate = nil
        coastStartDate = nil
    }

    private func startAnalyticCoast(from start: Double, velocity: Double, mass: Double) {
        cancelSpinAndCoast()
        if A11y.reduceMotion {
            let finalRotation = RingsChartMotion.analyticCoast(
                startRotation: start, initialVelocity: velocity, elapsed: 0.3, mass: mass
            )
            applyScrubRotation(finalRotation)
            return
        }
        let duration = RingsChartMotion.coastDuration(initialVelocity: velocity, mass: mass)
        guard duration > 0.02 else { return }

        coastStartRotation = start
        coastVelocity = velocity
        coastMass = mass
        coastStartDate = Date()
        isCoasting = true
        coastTask = Task { @MainActor in
            let steps = max(Int((duration / 0.04).rounded()), 1)
            for _ in 0..<steps {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled else { return }
                let nowRot = currentRotation(at: Date())
                checkTopCrossingHaptic(at: nowRot)
            }
            guard !Task.isCancelled else { return }
            let finalRot = RingsChartMotion.analyticCoast(
                startRotation: start, initialVelocity: velocity, elapsed: duration, mass: mass
            )
            dialRotation = finalRot
            checkTopCrossingHaptic(at: finalRot)
            isCoasting = false
            coastStartDate = nil
        }
    }

    private func spinToHighlight(path: String) {
        guard let layout,
              let segment = layout.segments.first(where: { $0.path == path && $0.depth >= 1 }) else {
            return
        }
        let current = currentRotation(at: Date())
        let target = RingsChartMotion.rotationToAlignTop(for: segment, from: current)
        guard abs(target - current) > 0.02 else { return }

        cancelSpinAndCoast()
        if A11y.reduceMotion {
            dialRotation = target
            lastTopSegmentPath = layout.topSegment(forRotation: target)?.path
            return
        }
        let mass = RingsChartMotion.massFactor(forBytes: segment.size)
        let duration = RingsChartMotion.weightedDuration(forBytes: segment.size, share: segment.fractionOfRoot)
        spinFromRotation = current
        spinToRotation = target
        spinMass = mass
        spinDuration = duration
        spinStartDate = Date()
        isSpinning = true
        spinTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.03))
            guard !Task.isCancelled else { return }
            dialRotation = target
            lastTopSegmentPath = self.layout?.topSegment(forRotation: target)?.path
            isSpinning = false
            spinStartDate = nil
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
        layoutSide = side
        let nextLayout = RingsChartLayout.layout(
            root: root, in: CGSize(width: side, height: side), freeBytes: freeBytes
        )
        layout = nextLayout

        guard animate, !A11y.reduceMotion else {
            transitionTask?.cancel()
            isTransitioning = false
            transition = .none
            transitionStartDate = nil
            lastTopSegmentPath = nextLayout.topSegment(forRotation: dialRotation)?.path
            return
        }

        let startRotation = currentRotation(at: Date())
        let kind = RingsChartMotion.classifyTransition(
            from: previousLayout, to: nextLayout, previousRotation: startRotation
        )
        guard kind != .none else { return }

        transitionTask?.cancel()
        cancelSpinAndCoast()
        clearHover()
        // Smoothly settle dial rotation back to canonical alignment on root navigation.
        dialRotation = 0
        lastTopSegmentPath = nextLayout.topSegment(forRotation: 0)?.path
        transition = kind
        transitionStartDate = Date()
        isTransitioning = true
        let duration = kind.duration
        transitionTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.03))
            guard !Task.isCancelled else { return }
            isTransitioning = false
            transition = .none
            transitionStartDate = nil
            if let highlightedPath = self.highlightedPath {
                self.spinToHighlight(path: highlightedPath)
            }
        }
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
        let activeRotation = currentRotation(at: Date())
        guard let segment = layout?.segment(at: hoverLocation, rotation: activeRotation) else {
            return nil
        }
        return isDraggable(segment) ? segment : nil
    }

    private func draggableSegment(at location: CGPoint) -> RingsChartLayout.Segment? {
        let activeRotation = currentRotation(at: Date())
        guard let segment = layout?.segment(at: location, rotation: activeRotation), isDraggable(segment) else { return nil }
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
    let highContrast: Bool
    let isDark: Bool

    var body: some View {
        Canvas { context, _ in
            ChartDrawing.drawMachinedBezel(
                layout: layout,
                rotation: rotation,
                highContrast: highContrast,
                isDark: isDark,
                in: &context
            )

            if progress >= 0.9999 || transition == .none {
                for segment in layout.segments {
                    let rotated = RingsChartMotion.rotated(segment, by: rotation)
                    ChartDrawing.draw(
                        rotated, layout: layout, highlighted: false,
                        highContrast: highContrast, isDark: isDark, in: &context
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
                        highContrast: highContrast, isDark: isDark, in: &context
                    )
                }

            case .centerBloom(let mass, _):
                for segment in layout.segments {
                    let frame = RingsChartMotion.bloomFromCenter(segment, progress: progress, mass: mass)
                    drawAnimated(frame, layout: layout, rotation: rotation, in: &context)
                }

            case .drillIn(let previous, let anchor, let previousRotation, let mass, _):
                for segment in previous.segments {
                    if let frame = RingsChartMotion.drillInOutgoing(segment, anchorPath: anchor.path, progress: progress) {
                        drawAnimated(frame, layout: previous, rotation: previousRotation, in: &context)
                    }
                }
                for segment in layout.segments {
                    let frame = RingsChartMotion.drillInIncoming(segment, from: anchor, progress: progress, mass: mass)
                    drawAnimated(frame, layout: layout, rotation: rotation, in: &context)
                }

            case .drillOut(let previous, let targetAnchor, let previousRotation, let mass, _):
                for segment in layout.segments {
                    let frame = RingsChartMotion.drillOutIncoming(segment, progress: progress, mass: mass)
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
    /// Renders a machined precision-instrument bezel with 72 rotating degree ticks and a fixed 12 o'clock index pointer.
    static func drawMachinedBezel(
        layout: RingsChartLayout.Layout,
        rotation: Double,
        highContrast: Bool,
        isDark: Bool,
        in context: inout GraphicsContext
    ) {
        let bezelRadius = layout.maxRadius + 7
        guard bezelRadius > 16 else { return }

        let baseColor: Color = isDark ? .white : .black
        let trackAlpha = highContrast ? 0.30 : (isDark ? 0.14 : 0.12)
        let track = Path(ellipseIn: CGRect(
            x: layout.center.x - bezelRadius,
            y: layout.center.y - bezelRadius,
            width: bezelRadius * 2,
            height: bezelRadius * 2
        ))
        context.stroke(track, with: .color(baseColor.opacity(trackAlpha)), lineWidth: 0.75)

        // 72 hairline degree ticks (every 5°), turning with the dial.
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
                ? (highContrast ? 0.75 : 0.42)
                : (isMajor ? (highContrast ? 0.50 : 0.26) : (highContrast ? 0.30 : 0.13))
            context.stroke(tick, with: .color(baseColor.opacity(alpha)), lineWidth: isCardinal ? 1.2 : 0.75)
        }

        // Fixed 12 o'clock precision index pointer triangle.
        let tipY = layout.center.y - bezelRadius - 2
        let baseY = tipY - 7
        var pointer = Path()
        pointer.move(to: CGPoint(x: layout.center.x, y: tipY))
        pointer.addLine(to: CGPoint(x: layout.center.x - 4.2, y: baseY))
        pointer.addLine(to: CGPoint(x: layout.center.x + 4.2, y: baseY))
        pointer.closeSubpath()
        context.fill(pointer, with: .color(Color(red: 0.90, green: 0.28, blue: 0.18)))
    }

    static func draw(
        _ segment: RingsChartLayout.Segment,
        layout: RingsChartLayout.Layout,
        highlighted: Bool,
        highContrast: Bool,
        isDark: Bool,
        labelOpacity: Double = 1.0,
        rimGlow: Double = 0.0,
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
            let disk = Path(ellipseIn: CGRect(
                x: layout.center.x - segment.outerRadius,
                y: layout.center.y - segment.outerRadius,
                width: segment.outerRadius * 2,
                height: segment.outerRadius * 2
            ))
            context.fill(disk, with: .color(fill))
            context.stroke(disk, with: .color(seamColor), lineWidth: borderWidth)

            // Recessed inner bevel ring on the machined center hub.
            if segment.outerRadius > 10 {
                let insetR = segment.outerRadius - 3
                let bevel = Path(ellipseIn: CGRect(
                    x: layout.center.x - insetR,
                    y: layout.center.y - insetR,
                    width: insetR * 2,
                    height: insetR * 2
                ))
                let bevelColor: Color = isDark ? .white.opacity(0.14) : .white.opacity(0.55)
                context.stroke(bevel, with: .color(bevelColor), lineWidth: 0.75)
            }

            if rimGlow > 0.01 {
                context.stroke(disk, with: .color(.white.opacity(rimGlow)), lineWidth: 1.4)
            }
            if labelOpacity > 0.01 {
                var labelContext = context
                labelContext.opacity *= labelOpacity
                drawCenterLabel(for: segment, layout: layout, in: &labelContext)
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
        for segment: RingsChartLayout.Segment,
        layout: RingsChartLayout.Layout,
        in context: inout GraphicsContext
    ) {
        var lines: [GraphicsContext.ResolvedText] = [
            context.resolve(
                Text(segment.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
            ),
            context.resolve(
                Text(ByteFormatter.formatFileSize(segment.size))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.82))
            ),
        ]
        if let free = layout.freeBytes {
            lines.append(context.resolve(
                Text("\(ByteFormatter.formatFileSize(free)) free")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            ))
        }

        let maxWidth = segment.outerRadius * 1.52
        let maxHeight = segment.outerRadius * 1.62
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40)
        var sizes = lines.map { $0.measure(in: unbounded) }
        if sizes[0].width > maxWidth {
            lines.removeFirst()
            sizes.removeFirst()
        }
        while lines.count > 1, sizes.last!.width > maxWidth
            || sizes.reduce(0, { $0 + $1.height }) + CGFloat(sizes.count - 1) * 2 > maxHeight
        {
            lines.removeLast()
            sizes.removeLast()
        }
        guard sizes[0].width <= maxWidth else { return }

        let totalHeight = sizes.reduce(0) { $0 + $1.height } + CGFloat(sizes.count - 1) * 2
        var y = layout.center.y - totalHeight / 2
        for (line, size) in zip(lines, sizes) {
            context.draw(line, at: CGPoint(x: layout.center.x, y: y + size.height / 2))
            y += size.height + 2
        }
    }
}
