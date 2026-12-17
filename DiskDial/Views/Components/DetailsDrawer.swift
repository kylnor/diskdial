import SwiftUI

/// The two drawers under the file list share one header shape, so neither moves the other.
enum DrawerHeader {
    static let height: CGFloat = 34

    struct Toggle: View {
        let title: LocalizedStringKey
        let isExpanded: Bool

        var body: some View {
            HStack(spacing: 8) {
                Text(isExpanded ? "Hide" : title)
                    .font(.caption.weight(.medium))
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// Says what the clicked item is, whether it can go, and the same for everything inside it.
struct DetailsDrawer: View {
    let subject: DetailsSubject
    let source: ExplanationSource
    let version: Int
    let isScanning: Bool
    /// Set by the window's height, never by what the drawer says, so the list above stays put.
    let contentHeight: CGFloat
    @Binding var isExpanded: Bool
    let onSelect: (FolderItem) -> Void
    let onUninstall: (FolderItem) -> Void

    @Environment(Collector.self) private var collector
    @Environment(ItemExplainer.self) private var itemExplainer
    @State private var shown: Shown?

    private struct Shown {
        let path: String
        var details: FolderDetails
        var guess: String?
    }

    private struct Request: Equatable {
        let subject: DetailsSubject
        let revision: UUID
        let version: Int
        let isScanning: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isExpanded {
                Divider()
                content
                    .frame(height: contentHeight)
                    .task(id: Request(subject: subject, revision: source.revision, version: version, isScanning: isScanning)) {
                        await load()
                    }
            }
        }
        .background(.quaternary.opacity(0.28))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detailsDrawer")
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.tint)
                Text("Details")
                    .font(.callout.weight(.semibold))
                    .fixedSize()
                Text(subject.item.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteFormatter.formatFileSize(subject.item.size))
                    .font(.system(.callout, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .accessibilityElement(children: .combine)
            if !subject.isGroup {
                ExplainButton(item: ExplainedItem(subject.item))
            }
            Button(action: toggle) {
                DrawerHeader.Toggle(title: "Show", isExpanded: isExpanded)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detailsToggle")
        }
        .padding(.horizontal, 12)
        .frame(height: DrawerHeader.height)
    }

    private func toggle() {
        withAnimation(A11y.reduceMotion ? nil : .easeOut(duration: 0.18)) {
            isExpanded.toggle()
        }
    }

    private var content: some View {
        ScrollView {
            if let shown {
                DetailsList(
                    details: shown.details,
                    guess: shown.guess,
                    kind: subject.item.isDirectory ? nil : FileKind.description(for: subject.item),
                    hiddenPaths: collector.pathSet,
                    collector: collector,
                    onSelect: onSelect,
                    onUninstall: canUninstall(shown) ? { onUninstall(subject.item) } : nil
                )
                .id(shown.path)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func canUninstall(_ shown: Shown) -> Bool {
        !subject.isGroup && shown.path == subject.item.path && AppUninstall.isOffered(for: subject.item)
    }

    /// Shows what the names alone say right away, then looks through folders no rule knows.
    private func load() async {
        let path = subject.item.path
        let quick = await FolderDetailsBuilder.build(subject, source: source, readsContents: false)
        guard !Task.isCancelled else { return }
        // The full answer is on screen already when only the version changed. Going back to the quick one would flicker.
        if shown?.path != path || shown?.details.rows.map(\.item) != quick.rows.map(\.item) {
            shown = Shown(path: path, details: quick)
        }
        guard !isScanning else { return }
        let full = await FolderDetailsBuilder.build(subject, source: source, readsContents: true)
        guard !Task.isCancelled else { return }
        shown = Shown(path: path, details: full, guess: shown?.guess)

        guard !full.isRecognized, !subject.isGroup else { return }
        // Holding an arrow key passes many folders. Only the one you stop on is worth asking about.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        let metadata = await ItemFactsProvider.metadata(item: ExplainedItem(subject.item), source: source)
        let answer = await itemExplainer.explain(metadata)
        guard !Task.isCancelled, answer.confidence == .guess, shown?.path == path else { return }
        shown?.guess = answer.whatItIs
    }
}

/// The drawer's content. It only draws what it is given.
struct DetailsList: View {
    let details: FolderDetails
    var guess: String?
    /// What to call a file that no rule knows.
    var kind: String?
    var hiddenPaths: Set<String> = []
    let collector: Collector
    let onSelect: (FolderItem) -> Void
    /// Set when the item is an app that can be uninstalled.
    var onUninstall: (() -> Void)?

    var body: some View {
        let rows = details.rows.filter { !hiddenPaths.contains($0.item.path) }
        LazyVStack(alignment: .leading, spacing: 0) {
            if details.meaning != nil || details.verdict != nil || onUninstall != nil {
                summary
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                if !rows.isEmpty { Divider() }
            }
            ForEach(rows) { row in
                DetailsRow(row: row, onSelect: onSelect)
                    .contextMenu { FileActionsMenu(file: CollectedFile(row.item), collector: collector) }
            }
            if details.smallerItems > 0, !rows.isEmpty {
                Text("and \(details.smallerItems) smaller")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
        }
        .padding(.bottom, 4)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let meaning = guess ?? details.meaning ?? kind {
                Text(meaning)
                    .font(.callout.weight(.medium))
            }
            if let verdict = details.verdict {
                VerdictText(verdict: verdict, detail: guess == nil ? nil : String(localized: "On-device AI guess"))
            }
            if let note = details.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let onUninstall {
                Button("Uninstall…", action: onUninstall)
                    .controlSize(.small)
                    .padding(.top, 4)
                    .accessibilityIdentifier("uninstallButton")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

private struct DetailsRow: View {
    let row: FolderDetails.Row
    let onSelect: (FolderItem) -> Void
    @State private var isHovered = false
    @State private var icon: NSImage?

    var body: some View {
        Button { onSelect(row.item) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: icon ?? FileIcon.cached(for: row.item.path) ?? typeIcon)
                    .resizable()
                    .frame(width: FileColumns.icon, height: FileColumns.icon)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(row.item.name)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(ByteFormatter.formatFileSize(row.item.size))
                            .font(.system(.callout, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    VerdictText(verdict: row.verdict, detail: row.meaning ?? FileKind.description(for: row.item))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(isHovered ? 0.05 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .task(id: row.item.path) {
            guard icon == nil, !row.item.path.hasPrefix("::") else { return }
            await FileIcon.warm(row.item.path)
            icon = FileIcon.cached(for: row.item.path)
        }
    }

    private var typeIcon: NSImage {
        FileIcon.typeIcon(forPathExtension: (row.item.name as NSString).pathExtension, isDirectory: row.item.isDirectory)
    }
}

/// Symbol, then "May contain user data · Mostly images". It wraps and never cuts a sentence off.
private struct VerdictText: View {
    let verdict: DeletionVerdict
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: verdict.symbol)
                .foregroundStyle(verdict.tint)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
    }

    private var text: AttributedString {
        var label = AttributedString(verdict.label)
        label.font = .caption.weight(.medium)
        if let detail { label += AttributedString(" · " + detail) }
        return label
    }
}
