import SwiftUI

struct RingsChartView: View {
    let root: ChartItem
    var freeBytes: Int64? = nil
    var allowsLocalFileActions = true
    let onSelectDirectory: (String) -> Void
    let onSelectCenter: () -> Void

    @Environment(Collector.self) private var collector
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var layout: RingsChartLayout.Layout?
    @State private var transition: RingsChartMotion.TransitionKind = .none
    @State private var transitionStartDate: Date?
    @State private var isTransitioning = false
    @State private var transitionTask: Task<Void, Never>?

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

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height).rounded(.down)
            let renderSide = layoutSide > 0 ? layoutSide : side
            let scale = renderSide > 0 ? side / renderSide : 1
            TimelineView(.animation(paused: !isTransitioning && !isHoverAnimating)) { timeline in
                let now = timeline.date
                let progress = currentTransitionProgress(at: now)
                let liftProgress = currentHoverLiftProgress(at: now)
                ZStack {
                    if let layout {
                        ChartCanvasLayer(
                            layout: layout,
                            transition: transition,
                            progress: progress,
                            highContrast: contrast == .increased
                        )
                        .allowsHitTesting(false)
                        HoverCanvasLayer(
                            layout: layout,
                            hoveredPath: hoveredPath,
                            hoverLocation: hoverLocation,
                            liftProgress: liftProgress,
                            highContrast: contrast == .increased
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
                guard !isTransitioning else {
                    if hoveredPath != nil { clearHover() }
                    return
                }
                switch phase {
                case .active(let location):
                    let point = CGPoint(x: location.x / scale, y: location.y / scale)
                    hoverLocation = point
                    let nextHovered = layout?.segment(at: point)?.path
                    if nextHovered != hoveredPath {
                        hoveredPath = nextHovered
                        startHoverLift(active: nextHovered != nil)
                    }
                case .ended:
                    clearHover()
                }
            }
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    guard !isTransitioning else { return }
                    let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                    guard let segment = layout?.segment(at: point) else { return }
                    if segment.depth == 0 {
                        onSelectCenter()
                    } else if segment.kind == .directory {
                        onSelectDirectory(segment.path)
                    }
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
            .accessibilityLabel(chartAccessibilityLabel)
            .accessibilityChildren {
                accessibilitySegmentList
            }
            .onChange(of: LayoutInputs(root: root, freeBytes: freeBytes), initial: true) {
                relayout(side: side, animate: true)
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
                resizeTask?.cancel()
                transitionTask?.cancel()
                hoverTask?.cancel()
                isTransitioning = false
                isHoverAnimating = false
                transitionStartDate = nil
                hoverStartDate = nil
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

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
            return
        }

        let kind = RingsChartMotion.classifyTransition(from: previousLayout, to: nextLayout)
        guard kind != .none else { return }

        transitionTask?.cancel()
        clearHover()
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
        }
    }

    private var chartAccessibilityLabel: String {
        let items = String(localized: "\(root.children.count) items")
        return String(localized: "Disk usage chart for \(root.name), \(items), total size \(ByteFormatter.formatFileSize(root.size))")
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
        guard let hoveredPath,
              let segment = layout?.segments.first(where: { $0.path == hoveredPath })
        else { return nil }
        return isDraggable(segment) ? segment : nil
    }

    private func draggableSegment(at location: CGPoint) -> RingsChartLayout.Segment? {
        guard let segment = layout?.segment(at: location), isDraggable(segment) else { return nil }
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
    let highContrast: Bool

    var body: some View {
        Canvas { context, _ in
            if progress >= 0.9999 || transition == .none {
                for segment in layout.segments {
                    ChartDrawing.draw(
                        segment, layout: layout, highlighted: false,
                        highContrast: highContrast, in: &context
                    )
                }
                return
            }

            switch transition {
            case .none:
                for segment in layout.segments {
                    ChartDrawing.draw(
                        segment, layout: layout, highlighted: false,
                        highContrast: highContrast, in: &context
                    )
                }

            case .centerBloom:
                for segment in layout.segments {
                    let frame = RingsChartMotion.bloomFromCenter(segment, progress: progress)
                    drawAnimated(frame, layout: layout, in: &context)
                }

            case .drillIn(let previous, let anchor):
                for segment in previous.segments {
                    if let frame = RingsChartMotion.drillInOutgoing(segment, anchorPath: anchor.path, progress: progress) {
                        drawAnimated(frame, layout: previous, in: &context)
                    }
                }
                for segment in layout.segments {
                    let frame = RingsChartMotion.drillInIncoming(segment, from: anchor, progress: progress)
                    drawAnimated(frame, layout: layout, in: &context)
                }

            case .drillOut(let previous, let targetAnchor):
                for segment in layout.segments {
                    let frame = RingsChartMotion.drillOutIncoming(segment, progress: progress)
                    drawAnimated(frame, layout: layout, in: &context)
                }
                for segment in previous.segments {
                    if let frame = RingsChartMotion.drillOutOutgoing(segment, into: targetAnchor, progress: progress) {
                        drawAnimated(frame, layout: previous, in: &context)
                    }
                }
            }
        }
    }

    private func drawAnimated(
        _ frame: RingsChartMotion.AnimatedSegment,
        layout: RingsChartLayout.Layout,
        in context: inout GraphicsContext
    ) {
        guard frame.opacity > 0.005 else { return }
        var layer = context
        layer.opacity = frame.opacity
        ChartDrawing.draw(
            frame.segment, layout: layout, highlighted: false,
            highContrast: highContrast, labelOpacity: frame.labelOpacity,
            in: &layer
        )
    }
}

private struct HoverCanvasLayer: View {
    let layout: RingsChartLayout.Layout
    let hoveredPath: String?
    let hoverLocation: CGPoint
    let liftProgress: Double
    let highContrast: Bool

    var body: some View {
        Canvas { context, size in
            guard let hoveredPath,
                  let segment = layout.segments.first(where: { $0.path == hoveredPath }) else {
                return
            }
            let lifted = RingsChartMotion.hoveredGeometry(segment, liftProgress: liftProgress)
            ChartDrawing.draw(
                lifted, layout: layout, highlighted: true,
                highContrast: highContrast, rimGlow: liftProgress * 0.45,
                in: &context
            )
            ChartTipRenderer.draw(
                name: segment.name, size: segment.size,
                fractionOfRoot: segment.fractionOfRoot,
                near: hoverLocation, highContrast: highContrast,
                in: &context, bounds: size
            )
        }
    }
}

private enum ChartDrawing {
    static func draw(
        _ segment: RingsChartLayout.Segment,
        layout: RingsChartLayout.Layout,
        highlighted: Bool,
        highContrast: Bool,
        labelOpacity: Double = 1.0,
        rimGlow: Double = 0.0,
        in context: inout GraphicsContext
    ) {
        let border = GraphicsContext.Shading.color(.black.opacity(highContrast ? 0.7 : 0.35))
        let borderWidth = RingsChartLayout.borderWidth * (highContrast ? 1.5 : 1)
        let isFreeSpace = segment.path == FreeSpaceInfo.sentinelPath
        let rgb = isFreeSpace
            ? (highlighted ? ChartPalette.freeSpaceHighlighted : ChartPalette.freeSpace)
            : ChartPalette.fill(
                position: segment.colorPosition,
                depth: segment.depth,
                highlighted: highlighted
            )
        let fill = segment.depth == 0
            ? ChartPalette.centerColor(highlighted: highlighted)
            : rgb.color

        if segment.depth == 0 {
            guard segment.outerRadius > 0.5 else { return }
            let disk = Path(ellipseIn: CGRect(
                x: layout.center.x - segment.outerRadius,
                y: layout.center.y - segment.outerRadius,
                width: segment.outerRadius * 2,
                height: segment.outerRadius * 2
            ))
            context.fill(disk, with: .color(fill))
            context.stroke(disk, with: border, lineWidth: borderWidth)
            if rimGlow > 0.01 {
                context.stroke(disk, with: .color(.white.opacity(rimGlow)), lineWidth: 1.5)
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
        context.fill(sector, with: .color(fill))
        context.stroke(sector, with: border, lineWidth: borderWidth)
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
                edge, with: .color(fill),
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
                Text(segment.name).font(.caption).fontWeight(.semibold)
                    .foregroundStyle(.primary)
            ),
            context.resolve(
                Text(ByteFormatter.formatFileSize(segment.size)).font(.caption2)
                    .foregroundStyle(.secondary)
            ),
        ]
        if let free = layout.freeBytes {
            lines.append(context.resolve(
                Text("\(ByteFormatter.formatFileSize(free)) free").font(.caption2)
                    .foregroundStyle(.secondary)
            ))
        }

        let maxWidth = segment.outerRadius * 1.5
        let maxHeight = segment.outerRadius * 1.6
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
