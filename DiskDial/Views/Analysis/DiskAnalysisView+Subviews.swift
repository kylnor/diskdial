import AppKit
import SwiftUI

extension DiskAnalysisView {
    var pathBar: some View {
        BreadcrumbBar(
            currentPath: currentPath,
            rootPath: rootPath,
            rootName: rootName,
            sizeOfPath: analyzer.size(ofPath:),
            onNavigate: { navigateLeavingSearch(to: $0) }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func columnHeader(columns: [FileListColumn], kindWidth: CGFloat) -> some View {
        HStack(spacing: FileColumns.spacing) {
            Color.clear
                .frame(width: listScale.icon, height: 1)
            sortHeaderButton(.name, String(localized: "Name"))
                .frame(maxWidth: .infinity, alignment: .leading)
            sortHeaderButton(.size, String(localized: "Size"))
                .frame(width: listScale.scaled(FileColumns.size), alignment: .trailing)
            Color.clear
                .frame(width: listScale.scaled(FileColumns.bar), height: 1)
            ForEach(columns) { column in
                columnTitle(column)
                    .frame(width: column.width(scale: listScale, kindWidth: kindWidth), alignment: .leading)
            }
        }
        .font(.system(size: listScale.headerFontSize, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, FileColumns.inset * 2)
        .padding(.trailing, FileColumns.explain)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .contextMenu { FileListColumnToggles() }
    }

    @ViewBuilder
    private func columnTitle(_ column: FileListColumn) -> some View {
        if column.isSortable {
            sortHeaderButton(.column(column), column.title)
        } else {
            Text(column.title)
        }
    }

    private func sortHeaderButton(_ field: FileListSortField, _ label: String) -> some View {
        let isSorted = displayedSort.field == field
        return Button {
            sort = displayedSort
            sort.select(field)
        } label: {
            HStack(spacing: 3) {
                Text(label)
                Image(systemName: displayedSort.ascending ? "chevron.up" : "chevron.down")
                    .font(.system(size: max(8, listScale.headerFontSize - 3), weight: .bold))
                    .opacity(isSorted ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityValue(isSorted ? Text(displayedSort.ascending ? "Sorted ascending" : "Sorted descending") : Text(verbatim: ""))
        .accessibilityAddTraits(isSorted ? .isSelected : [])
    }

    @ViewBuilder
    var emptyStateView: some View {
        if analyzer.needsFullDiskAccess {
            ContentUnavailableView {
                Label("Full Disk Access Required", systemImage: "exclamationmark.shield")
            } description: {
                Text("DiskDial needs Full Disk Access to analyze your entire system. Turn it on in System Settings, then **quit and reopen DiskDial**. macOS only applies the change to a freshly launched app.")
            } actions: {
                Button("Open System Settings") {
                    FullDiskAccess.openSystemSettings()
                }
                .buttonStyle(.borderedProminent)
                Button("Quit & Reopen") {
                    FullDiskAccess.relaunch()
                }
            }
        } else if analyzer.unreadableDirectories > 0 {
            ContentUnavailableView {
                Label("Couldn't Read This Location", systemImage: "lock.slash")
            } description: {
                Text("macOS denied access to this location. Check its permissions, or remove and re-grant it, then rescan.")
            } actions: {
                Button("Rescan") {
                    Task { await analyzer.scanDirectory(rootPath) }
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView(
                "Nothing to Show",
                systemImage: "folder",
                description: Text("This folder is empty, or nothing in it was large enough to scan.")
            )
        }
    }
}

struct WindowNumberReader: NSViewRepresentable {
    let onChange: (Int?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: ((Int?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let number = window?.windowNumber
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(number)
            }
        }
    }
}

extension KeyCombo {
    var systemShortcut: KeyboardShortcut? {
        guard let key = systemKey else { return nil }
        var flags: EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: flags)
    }
}
