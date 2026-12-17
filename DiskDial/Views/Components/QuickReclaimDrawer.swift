import AppKit
import SwiftUI

struct QuickReclaimDrawer: View {
    let report: QuickReclaimReport
    /// The list is still being worked out.
    let isPending: Bool
    let highlightedPath: String?
    let maxContentHeight: CGFloat
    @Binding var isExpanded: Bool
    let onFocusItem: (QuickReclaimItem) -> Void
    let onTrashedItem: (QuickReclaimItem) -> Void

    @State private var trashingPaths = Set<String>()
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if isExpanded, !report.items.isEmpty {
                Divider()
                if let errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Dismiss") { self.errorMessage = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.orange.opacity(0.08))
                    Divider()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !report.regeneratesItems.isEmpty {
                            tierSection(
                                title: ReclaimTier.regeneratesAutomatically.title,
                                bytes: report.regeneratesBytes,
                                tint: .green,
                                items: report.regeneratesItems
                            )
                        }
                        if !report.reviewItems.isEmpty {
                            tierSection(
                                title: ReclaimTier.reviewFirst.title,
                                bytes: report.reviewBytes,
                                tint: .orange,
                                items: report.reviewItems
                            )
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: maxContentHeight)
            }
        }
        .background(.quaternary.opacity(0.28))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quickReclaimDrawer")
    }

    private static let rowLimit = 40

    private var headline: QuickReclaimReport.Headline { report.headline }

    private var headerBar: some View {
        Button {
            withAnimation(A11y.reduceMotion ? nil : .easeOut(duration: 0.18)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "dial.medium")
                    .foregroundStyle(.tint)
                if report.items.isEmpty {
                    Text("Safe to clear")
                        .font(.callout.weight(.semibold))
                    Text(isPending ? "Scanning…" : "Nothing to clear")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    Group {
                        Text(headline.title)
                            .font(.callout.weight(.semibold))
                        Text(ByteFormatter.formatFileSize(headline.bytes))
                            .font(.system(.callout, design: .monospaced).weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                    .layoutPriority(1)
                    // In a narrow window the counts go before the title is cut short.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            itemCount
                            if headline.reviewCount > 0 { reviewCount }
                        }
                        itemCount
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    DrawerHeader.Toggle(title: "Review", isExpanded: isExpanded)
                        .layoutPriority(1)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: DrawerHeader.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!report.items.isEmpty)
        .accessibilityIdentifier("quickReclaimToggle")
    }

    private var itemCount: some View {
        Text(verbatim: "· " + String(localized: "\(headline.count) items"))
    }

    private var reviewCount: some View {
        Text(verbatim: "· " + String(localized: "\(headline.reviewCount) to review"))
    }

    private func tierSection(
        title: String,
        bytes: Int64,
        tint: Color,
        items: [QuickReclaimItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ByteFormatter.formatFileSize(bytes))
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)

            ForEach(items.prefix(Self.rowLimit)) { item in
                itemRow(item, tint: tint)
            }
            if items.count > Self.rowLimit {
                Text("and \(items.count - Self.rowLimit) smaller")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func itemRow(_ item: QuickReclaimItem, tint: Color) -> some View {
        let isFocused = highlightedPath == item.path
        let isBusy = trashingPaths.contains(item.path)
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.category)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.14), in: Capsule())
                }
                Text(item.deletionNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                onFocusItem(item)
            }

            Text(ByteFormatter.formatFileSize(item.size))
                .font(.system(.callout, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 68, alignment: .trailing)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help(isTrashFolder(item.path) ? "Open Trash in Finder" : "Show in Finder")
            .accessibilityLabel("Show \(item.name) in Finder")

            if !isTrashFolder(item.path) {
                Button {
                    moveToTrash(item)
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("Move to Trash", systemImage: "trash")
                            .labelStyle(.iconOnly)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(isBusy || ProtectedPaths.isProtected(item.path))
                .help("Move \(item.name) to Trash")
                .accessibilityLabel("Move \(item.name) to Trash")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isFocused ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor).opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func isTrashFolder(_ path: String) -> Bool {
        let normalized = path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trash = (UserHome.path + "/.Trash").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return normalized == trash
    }

    private func moveToTrash(_ item: QuickReclaimItem) {
        guard !ProtectedPaths.isProtected(item.path) else {
            errorMessage = String(localized: "Protected system paths cannot be trashed.")
            return
        }
        errorMessage = nil
        trashingPaths.insert(item.path)
        let url = URL(fileURLWithPath: item.path)
        NSWorkspace.shared.recycle([url]) { _, error in
            Task { @MainActor in
                trashingPaths.remove(item.path)
                if let error {
                    errorMessage = error.localizedDescription
                } else {
                    onTrashedItem(item)
                }
            }
        }
    }
}
