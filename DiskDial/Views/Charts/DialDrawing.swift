import SwiftUI

/// Draws the dial from finished geometry. It holds no animation state.
@MainActor
enum DialDrawing {
    private static let vermilion = Color(red: 0.90, green: 0.28, blue: 0.18)

    static func draw(
        _ frame: DialStage.Frame, highContrast: Bool, isDark: Bool, in context: inout GraphicsContext
    ) {
        drawMachinedBezel(
            layout: frame.layout, rotation: frame.rotation, pawlAngle: frame.pawlAngle,
            highContrast: highContrast, isDark: isDark, in: &context
        )
        drawTracks(layout: frame.layout, highContrast: highContrast, isDark: isDark, in: &context)
        for var item in frame.items {
            if item.hub == .none {
                item.segment = item.segment.placed(
                    startAngle: item.segment.startAngle + frame.rotation, sweep: item.segment.sweep,
                    innerRadius: item.segment.innerRadius, outerRadius: item.segment.outerRadius
                )
            }
            draw(
                item, layout: frame.layout, highContrast: highContrast, isDark: isDark,
                in: &context
            )
        }
    }

    /// The grooves the rings turn in. They show where a folder has no more levels.
    private static func drawTracks(
        layout: RingsChartLayout.Layout, highContrast: Bool, isDark: Bool, in context: inout GraphicsContext
    ) {
        let base: Color = isDark ? .white : .black
        func disc(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(
                x: layout.center.x - radius, y: layout.center.y - radius,
                width: radius * 2, height: radius * 2
            ))
        }
        context.fill(disc(layout.maxRadius), with: .color(base.opacity(isDark ? 0.035 : 0.03)))
        for depth in 1...ChartItem.maxDepth {
            context.stroke(
                disc(RingsChartLayout.radii(depth: depth, thickness: layout.ringThickness).outer),
                with: .color(base.opacity(highContrast ? 0.22 : 0.08)), lineWidth: 0.75
            )
        }
    }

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
        _ item: DialItem,
        layout: RingsChartLayout.Layout,
        highlight: Double = 0,
        highContrast: Bool,
        isDark: Bool,
        rimGlow: Double = 0.0,
        in base: inout GraphicsContext
    ) {
        guard item.opacity > 0.005 else { return }
        var context = base
        context.opacity *= item.opacity
        let segment = item.segment
        let labelOpacity = item.labelOpacity
        let seamColor: Color = isDark
            ? .black.opacity(highContrast ? 0.75 : 0.45)
            : .black.opacity(highContrast ? 0.65 : 0.26)
        let borderWidth = RingsChartLayout.borderWidth * (highContrast ? 1.4 : 1)
        let rgb = item.fill
            .mixed(with: ChartPalette.fill(for: segment, highlighted: true), by: highlight)
            .shaded(by: item.shade)

        if item.hub == .disc {
            guard segment.outerRadius > 0.5 else { return }
            let fill = ChartPalette.centerColor(highlighted: highlight > 0.5)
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
            if item.shade > 0 {
                context.fill(disk, with: .color(.black.opacity(item.shade)))
            }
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
                let readout = item.readout ?? .root(name: segment.name, size: segment.size, freeBytes: nil)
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

        if item.edgeOpacity > 0.01 {
            var edge = Path()
            edge.addArc(
                center: layout.center,
                radius: segment.outerRadius + RingsChartLayout.continuedEdgeGap,
                startAngle: .radians(segment.startAngle),
                endAngle: .radians(segment.startAngle + segment.sweep),
                clockwise: false
            )
            context.stroke(
                edge, with: .color(rgb.color.opacity(item.edgeOpacity)),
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

        // Most wedges cannot fit their name. Known glyph sizes rule them out before any text is laid out.
        let room = arcLength * 0.91
        var totalWidth: CGFloat = 0
        var letters: [(character: Character, shape: DialLettering.Letter)] = []
        var lineHeight: CGFloat = 0
        for character in segment.name {
            let shape = DialLettering.letter(character)
            totalWidth += shape.width
            guard totalWidth <= room else { return }
            lineHeight = max(lineHeight, shape.height)
            letters.append((character, shape))
        }
        guard !letters.isEmpty else { return }
        // The name fades as its wedge closes in on it.
        let fit = min(room - totalWidth, thickness * 0.91 - lineHeight) / 1.5
        guard fit > 0.01 else { return }
        context.opacity *= Double(min(fit, 1))

        let bisector = segment.startAngle + segment.sweep / 2
        let readsReversed = sin(bisector) > 0
        let totalAngle = Double(totalWidth / midRadius)
        var cursor = readsReversed ? bisector + totalAngle / 2 : bisector - totalAngle / 2

        var lettering = Path()
        for letter in letters {
            let letterAngle = Double(letter.shape.width / midRadius)
            let angle = readsReversed ? cursor - letterAngle / 2 : cursor + letterAngle / 2
            let place = CGAffineTransform(
                translationX: layout.center.x + cos(angle) * midRadius,
                y: layout.center.y + sin(angle) * midRadius
            ).rotated(by: readsReversed ? angle - .pi / 2 : angle + .pi / 2)
            if let outline = letter.shape.outline {
                lettering.addPath(Path(outline), transform: place)
            } else {
                var pictureContext = context
                pictureContext.concatenate(place)
                pictureContext.draw(
                    Text(String(letter.character)).font(.caption2).foregroundColor(color), at: .zero
                )
            }
            cursor += readsReversed ? -letterAngle : letterAngle
        }
        context.fill(lettering, with: .color(color))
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
