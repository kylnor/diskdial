import SwiftUI

struct ExplainButton: View {
    let item: ExplainedItem
    @Environment(\.explanationSource) private var source
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            Image(systemName: "questionmark.circle")
                .frame(width: 24, height: 24)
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

struct ItemExplanationStrip: View {
    let item: ExplainedItem
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(ByteFormatter.formatFileSize(item.allocatedSize))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            ExplainButton(item: item)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("selectedItemExplanationStrip")
    }
}
