import SwiftUI

struct ExplainButton: View {
    nonisolated static let side: CGFloat = 24

    let item: ExplainedItem
    @Environment(\.explanationSource) private var source
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            Image(systemName: "questionmark.circle")
                .frame(width: Self.side, height: Self.side)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("What is this?")
        .accessibilityLabel("What is this?")
        .accessibilityIdentifier("whatIsThisButton")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            ExplainPopover(item: item, source: source)
        }
    }
}

/// One line about the selected item. Its height never changes, so nothing around it moves.
struct ItemExplanationStrip: View {
    static let height: CGFloat = 24

    let item: ExplainedItem
    var body: some View {
        HStack(spacing: 8) {
            Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Text(ByteFormatter.formatFileSize(item.allocatedSize))
                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
            ExplainButton(item: item)
        }
        .font(.callout)
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("selectedItemExplanationStrip")
    }
}
