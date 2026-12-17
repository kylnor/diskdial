import SwiftUI

/// Pure SwiftUI linear bar avoiding AppKit `NSProgressIndicator` accessibility re-entrancy
/// inside `List` / `NSTableView` cells and combined accessibility containers on macOS 27.
struct LinearCapacityBar: View {
    let fraction: Double
    var tint: Color = .accentColor
    var height: CGFloat = 4

    private var clamped: Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.primary.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: max(0, geometry.size.width * CGFloat(clamped)))
                }
            }
            .clipShape(Capsule(style: .continuous))
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

/// Pure SwiftUI indeterminate ring spinner avoiding `AppKitProgressView` AttributeGraph
/// re-entrancy during high-frequency scan updates on macOS 27.
struct IndeterminateSpinner: View {
    var diameter: CGFloat = 14
    var lineWidth: CGFloat = 1.8

    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0.08, to: 0.78)
            .stroke(Color.secondary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onAppear {
                guard !A11y.reduceMotion else { return }
                withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                    spinning = true
                }
            }
            .accessibilityHidden(true)
    }
}

