import AppKit
import QuickLook
import QuickLookUI
import SwiftUI

struct DiskAnalysisView: View {
    let rootPath: String
    let rootName: String
    let navigationRequest: NavigationRequest?
    let onScanFinished: () -> Void

    @Environment(ScanAccess.self) var scanAccess
    @Environment(\.sidebarFolders) var sidebarFolders
    @State var pendingReveal: String?
    @State var analyzer = DiskAnalyzer()
    @State var collector = Collector()
    @State private var isCollectorTargeted = false
    @State var currentPath: String
    @State var history = NavigationHistory()
    @State var pendingFocus: String?
    @State private var restoredSelection: String?
    /// An item picked in the details. It opens on the dial even though its folder was opened to show it.
    @State var drilledPath: String?
    @State private var hasInitiallyScanned = false
    @State var searchText = ""
    @State var searchPresented = false
    @State var selectedPaths = Set<String>()
    @State var selectionAnchor: String?
    @State var dialHighlightPath: String?
    @State var quickLookURL: URL?
    @State private var keyMonitor: Any?
    @State private var navigationMonitor: Any?
    @State var windowNumber: Int?
    @State var keyBindings = KeyBindingStore.shared
    @State var sort = FileListSort()
    @State var metadataStore = FileMetadataStore()
    @AppStorage(FileListColumnSelection.defaultsKey)
    private var storedColumns = FileListColumnSelection.defaultStoredValue
    private let totalUsedDiskSpace: Int64
    @State private var volumeCapacity: VolumeCapacity?
    @AppStorage(FreeSpaceInfo.defaultsKey) private var showFreeSpace = true
    @AppStorage("inspector_visible") private var showInspector = true
    @AppStorage(ListScale.defaultsKey) private var listScaleLevel = ListScale.defaultLevel
    @State private var isVolumeRoot = false
    @State private var listWidth: CGFloat = 0
    @State private var columnHeight: CGFloat = 600
    @State private var isReclaimExpanded = false
    @State private var uninstall: AppUninstall?
    @AppStorage("details_drawer_visible") private var showDetails = true

    init(
        rootPath: String,
        rootName: String = String(localized: "Computer"),
        totalUsedSpace: Int64 = 0,
        navigationRequest: NavigationRequest? = nil,
        onScanFinished: @escaping () -> Void = {}
    ) {
        self.rootPath = rootPath
        self.rootName = rootName
        self.navigationRequest = navigationRequest
        self.onScanFinished = onScanFinished
        self.totalUsedDiskSpace = totalUsedSpace
        self._currentPath = State(initialValue: rootPath)
    }

    var body: some View {
        HSplitView {
            mainColumn
                .frame(minWidth: 340, idealWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
            if showInspector {
                inspectorPane
                    .frame(minWidth: 280, idealWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minHeight: 480, maxHeight: .infinity)
        .navigationTitle(windowTitle)
        .navigationSubtitle(windowSubtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ControlGroup {
                    Button("Back", systemImage: "chevron.backward", action: goBack)
                        .keyboardShortcut("[", modifiers: .command)
                        .disabled(parentPath == nil)
                        .help("Go up one level (⌘[ or ⌘↑)")
                    Button("Forward", systemImage: "chevron.forward", action: goForward)
                        .keyboardShortcut("]", modifiers: .command)
                        .disabled(!history.canGoForward)
                        .help("Go back into the folder you just left (⌘])")
                }
                .controlGroupStyle(.navigation)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise", action: rescanFromTop)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Rescan from the top level")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Inspector", systemImage: "sidebar.right") {
                    showInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help(showInspector ? "Hide Inspector (⌥⌘I)" : "Show Inspector (⌥⌘I)")
            }
        }
        .onAppear {
            collector.knownSize = knownSize
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    handleKey(event)
                }
            }
            if navigationMonitor == nil {
                navigationMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.otherMouseUp, .swipe, .scrollWheel]
                ) { event in
                    handleNavigationEvent(event)
                }
            }
            guard !hasInitiallyScanned else { return }
            hasInitiallyScanned = true
            isVolumeRoot = (try? URL(fileURLWithPath: rootPath)
                .resourceValues(forKeys: [.isVolumeKey]))?.isVolume ?? false
            scanAccess.beginAccess(toPath: rootPath)
            Task { await analyzer.scanDirectory(rootPath) }
        }
        .task(id: rootPath) {
            while !Task.isCancelled {
                await refreshVolumeCapacity()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: analyzer.isScanning) { _, isScanning in
            guard !isScanning else { return }
            Task { await refreshVolumeCapacity() }
            recordSidebarFolderSizes()
            if let pendingReveal { reveal(pendingReveal) }
            if !analyzer.rootItems.isEmpty, !analyzer.needsFullDiskAccess {
                onScanFinished()
                A11y.announce(DurationFormatter.scanDuration(analyzer.scanDuration))
            }
        }
        .onDisappear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            if let navigationMonitor {
                NSEvent.removeMonitor(navigationMonitor)
                self.navigationMonitor = nil
            }
            quickLookURL = nil
            analyzer.cancelCurrentScan()
            scanAccess.endAccess(toPath: rootPath)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if analyzer.needsFullDiskAccess {
                Task { await analyzer.scanDirectory(rootPath) }
            }
        }
        .onChange(of: searchText) {
            analyzer.updateSearch(query: searchText, scope: .all)
            if searchText.isEmpty, let drilledPath, selectedPaths == [drilledPath] {
                self.drilledPath = nil
                return
            }
            selectedPaths.removeAll()
            selectionAnchor = nil
        }
        .onChange(of: selectedPaths) { _, paths in
            if let highlight = dialHighlightPath, !paths.isEmpty, !paths.contains(highlight) {
                dialHighlightPath = nil
            }
            let isRestored = restoredSelection.map { paths == [$0] } ?? false
            restoredSelection = nil
            // Going back marks the folder you left. The dial is closing it and must not open it again.
            if !isRestored { previewSelection() }
        }
        .onChange(of: navigationRequest) { _, request in
            guard let request else { return }
            exitSearch()
            reveal(request.path)
        }
        .onChange(of: analyzer.displayVersion) {
            guard let pendingReveal, analyzer.isScanning else { return }
            reveal(pendingReveal)
        }
        .onChange(of: currentPath) {
            pendingReveal = nil
            metadataStore.removeAll()
            selectedPaths.removeAll()
            selectionAnchor = nil
            if let focus = pendingFocus {
                pendingFocus = nil
                if !focus.hasPrefix("::") {
                    if focus != drilledPath { restoredSelection = focus }
                    selectedPaths = [focus]
                }
                selectionAnchor = focus
            }
            drilledPath = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: FileDragSource.filesMovedNotification)) { _ in
            refresh()
        }
        .onChange(of: analyzer.currentPath) { _, newPath in
            guard !newPath.isEmpty, newPath != currentPath else { return }
            history.didNavigate(to: newPath)
            currentPath = newPath
        }
        .sheet(item: $uninstall) { uninstall in
            UninstallSheet(uninstall: uninstall, knownSize: knownSize, onMoved: handleUninstalled)
        }
        .background(WindowNumberReader { windowNumber = $0 })
        .environment(collector)
        .environment(metadataStore)
        .environment(\.explanationSource, analyzer.explanationSource)
        .background {
            Button("Undo Collect") { collector.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!collector.canUndo || searchPresented)
                .opacity(0)
                .accessibilityHidden(true)
            Button("Make Text Bigger") {
                listScaleLevel = ListScale(level: listScaleLevel + 1).level
            }
                .keyboardShortcut("=", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
            Button("Enclosing Folder", action: goBack)
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(parentPath == nil)
                .opacity(0)
                .accessibilityHidden(true)
            ForEach(KeyAction.allCases) { action in
                if let combo = keyBindings.combo(for: action), let shortcut = combo.systemShortcut {
                    Button(action.title) { performShortcut(action) }
                        .keyboardShortcut(shortcut)
                        .disabled(searchPresented)
                        .opacity(0)
                        .accessibilityHidden(true)
                        .id(combo)
                }
            }
        }
    }

    @ViewBuilder
    private var mainColumn: some View {
        VStack(spacing: 0) {
            if !analyzer.rootItems.isEmpty {
                listPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: { listWidth = $0 }
                    .searchable(
                        text: $searchText,
                        isPresented: $searchPresented,
                        placement: .toolbar,
                        prompt: "Search"
                    )
                Divider()
                DetailsDrawer(
                    subject: detailsSubject,
                    source: analyzer.explanationSource,
                    version: analyzer.displayVersion,
                    isScanning: analyzer.isScanning,
                    contentHeight: detailsHeight,
                    isExpanded: $showDetails,
                    onSelect: selectFromDetails,
                    onUninstall: { uninstall = AppUninstall(app: CollectedFile($0)) }
                )
                Divider()
                QuickReclaimDrawer(
                    report: analyzer.quickReclaimReport,
                    isPending: analyzer.isScanning || analyzer.isBuildingReclaimReport,
                    highlightedPath: dialHighlightPath,
                    maxContentHeight: min(240, (columnHeight * 0.3).rounded()),
                    isExpanded: $isReclaimExpanded,
                    onFocusItem: focusQuickReclaimItem,
                    onTrashedItem: handleTrashedQuickReclaimItem
                )
                ScanStatusBar(
                    isScanning: analyzer.isScanning,
                    phase: analyzer.scanPhase,
                    stepsCompleted: analyzer.scanStepsCompleted,
                    stepsTotal: analyzer.scanStepsTotal,
                    progressFraction: progressFraction,
                    scannedBytes: analyzer.totalDiskScannedBytes,
                    itemsScanned: analyzer.itemsScanned,
                    scanStartDate: analyzer.scanStartDate,
                    scanDuration: analyzer.scanDuration
                )
            } else if analyzer.isScanning {
                VStack(spacing: 8) {
                    IndeterminateSpinner(diameter: 18, lineWidth: 2)
                    Text("Preparing scan…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyStateView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { columnHeight = $0 }
    }

    private var detailsHeight: CGFloat {
        let isCramped = isReclaimExpanded && !analyzer.quickReclaimReport.items.isEmpty && columnHeight < 640
        return isCramped
            ? max(110, (columnHeight * 0.22).rounded())
            : min(300, max(150, (columnHeight * 0.36).rounded()))
    }

    /// The selected item, else what the dial points at, else the folder on screen.
    private var detailsSubject: DetailsSubject {
        let selected = selectedPaths.isEmpty ? [] : visibleItems.filter { selectedPaths.contains($0.path) }
        if selected.count == 1 { return DetailsSubject(item: selected[0]) }
        if !selected.isEmpty {
            return group(named: String(localized: "\(selected.count) items"), path: "::selection", members: selected)
        }
        if currentPath == HiddenSpaceInfo.sentinelPath || selectionAnchor == HiddenSpaceInfo.sentinelPath {
            let caches = analyzer.collectablePurgeableFiles().map {
                FolderItem(name: $0.name, path: $0.path, size: $0.size, isDirectory: $0.isDirectory, itemCount: 0)
            }
            return group(named: String(localized: "Caches"), path: HiddenSpaceInfo.sentinelPath, members: caches)
        }
        if let dialHighlightPath,
           let item = analyzer.quickReclaimReport.items.first(where: { $0.path == dialHighlightPath }) {
            return DetailsSubject(item: FolderItem(
                name: item.name, path: item.path, size: item.size, isDirectory: item.isDirectory, itemCount: 0
            ))
        }
        return DetailsSubject(item: FolderItem(
            name: windowTitle, path: currentPath, size: analyzer.displayedTotalBytes, isDirectory: true, itemCount: 0
        ))
    }

    private func group(named name: String, path: String, members: [FolderItem]) -> DetailsSubject {
        DetailsSubject(
            item: FolderItem(
                name: name, path: path, size: members.reduce(0) { $0 + $1.size },
                isDirectory: true, itemCount: members.count
            ),
            members: members.sorted { $0.size > $1.size }
        )
    }

    var isSearchActive: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var visibleItems: [FolderItem] {
        let collected = collector.pathSet
        if isSearchActive {
            return analyzer.searchResults.filter { !collected.contains($0.path) }
        }
        let filtered = analyzer.rootItems.filter { item in
            if item.path == HiddenSpaceInfo.sentinelPath {
                let purgeable = analyzer.collectablePurgeableFiles()
                return !purgeable.allSatisfy { collected.contains($0.path) }
            }
            return !collected.contains(item.path)
        }
        return sortedForDisplay(filtered)
    }

    private func sortedForDisplay(_ items: [FolderItem]) -> [FolderItem] {
        displayedSort.sorted(items, metadata: metadataStore.metadata(for:))
    }

    var displayedSort: FileListSort {
        sort.resolved(visibleColumns: columnSelection.columns)
    }

    private func selectionFiles(in items: [FolderItem]) -> [CollectedFile] {
        items.filter { selectedPaths.contains($0.path) }.map(CollectedFile.init)
    }

    @ViewBuilder
    private var listPane: some View {
        let items = visibleItems
        let kindWidth = FileColumns.kindWidth(for: items, scale: listScale)
        let columns = FileListLayout.columnsThatFit(
            columnSelection.columns, in: listWidth, scale: listScale, kindWidth: kindWidth
        )
        Group {
            if isSearchActive {
                VStack(spacing: 0) {
                    pathBar
                    Divider()
                    SearchResultsView(
                        items: items,
                        resultsVersion: analyzer.searchResultsVersion,
                        totalMatches: analyzer.searchTotalMatches,
                        isRunning: analyzer.isSearchRunning,
                        resultsArePartial: analyzer.searchResultsArePartial,
                        query: searchText,
                        selectedPaths: selectedPaths,
                        focusedPath: selectionAnchor,
                        columns: columns,
                        kindWidth: kindWidth,
                        selectionFiles: selectionFiles(in: items),
                        onQuickLook: quickLook,
                        onSelect: selectRow,
                        onOpen: openRow
                    )
                }
            } else {
                ScanResultsView(
                    items: items,
                    displayVersion: analyzer.displayVersion,
                    selectedPaths: selectedPaths,
                    focusedPath: selectionAnchor,
                    columns: columns,
                    kindWidth: kindWidth,
                    selectionFiles: selectionFiles(in: items),
                    onQuickLook: quickLook,
                    onSelect: selectRow,
                    onOpen: openRow
                ) {
                    VStack(spacing: 0) {
                        pathBar
                        columnHeader(columns: columns, kindWidth: kindWidth)
                    }
                }
                .id(currentPath)
            }
        }
        .environment(\.listScale, listScale)
        .task(id: MetadataRequest(items: items, columns: columns, version: listVersion)) {
            guard columns.contains(where: \.needsMetadata) else { return }
            await metadataStore.load(
                items.map(\.path),
                includingLastOpenedDate: columns.contains(.lastOpened)
            )
        }
        .quickLookPreview(
            $quickLookURL,
            in: items.compactMap {
                $0.path.hasPrefix("::") ? nil : URL(fileURLWithPath: $0.path)
            }
        )
    }

    var listScale: ListScale { ListScale(level: listScaleLevel) }

    private var columnSelection: FileListColumnSelection {
        FileListColumnSelection(storedValue: storedColumns)
    }

    private var listVersion: Int {
        isSearchActive ? analyzer.searchResultsVersion : analyzer.displayVersion
    }

    private struct MetadataRequest: Equatable {
        let paths: [String]
        let columns: [FileListColumn]
        let version: Int

        init(items: [FolderItem], columns: [FileListColumn], version: Int) {
            paths = items.map(\.path)
            self.columns = columns
            self.version = version
        }
    }

    /// The dial's size depends only on this pane. Nothing that comes and goes may share its column.
    @ViewBuilder
    private var inspectorPane: some View {
        VStack(spacing: 0) {
            Group {
                if let chartRoot = analyzer.chartRoot {
                    RingsChartView(
                        root: chartRoot,
                        freeBytes: chartFreeBytes,
                        highlightedPath: dialHighlightPath,
                        isLive: analyzer.isScanning,
                        onSelectDirectory: { navigateLeavingSearch(to: $0) },
                        onSelectCenter: {
                            dialHighlightPath = nil
                            if chartRoot.path != currentPath {
                                selectedPaths.removeAll()
                                selectionAnchor = nil
                                analyzer.focusChart(on: nil)
                            } else {
                                exitSearch()
                                goBack()
                            }
                        }
                    )
                } else if analyzer.isScanning || !analyzer.rootItems.isEmpty {
                    IndeterminateSpinner(diameter: 16, lineWidth: 1.8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
        }
        .padding(.bottom, Self.collectorReservedHeight)
        .overlay(alignment: .bottom) {
            CollectorBar(collector: collector, isTargeted: isCollectorTargeted) { _ in
                refresh()
            }
        }
        .coordinateSpace(.collectorDrop)
        .overlay {
            InAppFileDropTarget(
                onTargetChange: { isCollectorTargeted = $0 },
                perform: handleCollectorDrop
            )
        }
    }

    private static let collectorReservedHeight: CGFloat = 64

    private var chartFreeBytes: Int64? {
        guard showFreeSpace, isVolumeRoot, currentPath == rootPath, analyzer.chartRoot?.path == rootPath,
              let capacity = volumeCapacity, capacity.available > 0
        else { return nil }
        return capacity.available
    }

    /// Opens the selected folder on the dial without leaving the folder the list shows.
    func previewSelection() {
        let folder = selectedPaths.count == 1
            ? visibleItems.first { selectedPaths.contains($0.path) && $0.isDirectory }
            : nil
        analyzer.focusChart(on: folder?.path)
    }

    private func handleCollectorDrop(_ files: [CollectedFile], at location: CGPoint) -> Bool {
        if collector.draggingOut != nil {
            collector.resolveDragOut(droppedAt: location)
            return true
        }
        return collect(files)
    }

    @discardableResult
    func collect(_ files: [CollectedFile]) -> Bool {
        let expanded = files.flatMap { file in
            file.path == HiddenSpaceInfo.sentinelPath
                ? analyzer.collectablePurgeableFiles()
                : [file]
        }
        collector.flagDraggedProtected(nil)
        let allowed = expanded.filter { !ProtectedPaths.isProtected($0.path) }
        guard !allowed.isEmpty else { return false }
        collector.add(allowed)
        selectedPaths.subtract(allowed.map(\.path))
        return true
    }

    /// Rescans the whole location and stays in the folder on screen.
    private func refresh() {
        metadataStore.removeAll()
        Task { await analyzer.scanDirectory(rootPath, stayingAt: currentPath) }
    }

    private func focusQuickReclaimItem(_ item: QuickReclaimItem) {
        exitSearch()
        let parent = (item.path as NSString).deletingLastPathComponent
        if visibleItems.contains(where: { $0.path == item.path }) {
            selectedPaths.removeAll()
            selectionAnchor = item.path
            analyzer.focusChart(on: nil)
            dialHighlightPath = item.path
            return
        }
        if parent == rootPath || parent.hasPrefix(rootPath.directoryPrefix) {
            reveal(parent)
            dialHighlightPath = item.path
        } else {
            dialHighlightPath = item.path
        }
    }

    private func handleTrashedQuickReclaimItem(_ item: QuickReclaimItem) {
        if dialHighlightPath == item.path {
            dialHighlightPath = nil
        }
        analyzer.removeQuickReclaimItem(path: item.path)
        refresh()
    }

    private var knownSize: @MainActor (String) -> Int64? {
        { [analyzer] path in analyzer.isScanning ? nil : analyzer.size(ofPath: path) }
    }

    private func handleUninstalled(_ paths: Set<String>) {
        collector.forget(paths)
        dialHighlightPath = nil
        metadataStore.removeAll()
        // The app's own folder can be the one on screen, and it is gone now.
        let gone = paths.filter { currentPath == $0 || currentPath.hasPrefix($0 + "/") }.min { $0.count < $1.count }
        var place = gone.map { ($0 as NSString).deletingLastPathComponent } ?? currentPath
        if gone != nil, !place.hasPrefix(rootPath) { place = rootPath }
        Task { await analyzer.scanDirectory(rootPath, stayingAt: place) }
    }

    private func rescanFromTop() {
        dialHighlightPath = nil
        metadataStore.removeAll()
        history.reset()
        currentPath = rootPath
        Task { await analyzer.scanDirectory(rootPath) }
    }

    private var progressFraction: Double? {
        guard totalUsedDiskSpace > 0 else { return nil }
        return min(1.0, Double(analyzer.totalDiskScannedBytes) / Double(totalUsedDiskSpace))
    }

    private func refreshVolumeCapacity() async {
        let path = rootPath
        let capacity = await Task.detached(priority: .utility) {
            DeviceMonitor.volumeCapacity(ofPath: path)
        }.value
        if capacity != volumeCapacity { volumeCapacity = capacity }
    }

    private var windowTitle: String {
        if currentPath == rootPath { return rootName }
        if currentPath.hasPrefix("::") { return String(currentPath.dropFirst(2)) }
        return (currentPath as NSString).lastPathComponent
    }

    private var windowSubtitle: String {
        guard analyzer.displayedTotalBytes > 0 else {
            return analyzer.isScanning ? String(localized: "Scanning…") : ""
        }
        let count = analyzer.rootItems.count
        return "\(ByteFormatter.formatFileSize(analyzer.displayedTotalBytes)) · " + String(localized: "\(count) items")
    }

    private func recordSidebarFolderSizes() {
        guard !analyzer.rootItems.isEmpty else { return }
        for path in sidebarFolders.paths where SidebarFolders.path(path, isInside: rootPath) {
            if let size = analyzer.size(ofPath: path) {
                FolderSizeStore.shared.record(size, for: path)
            }
        }
    }
}

#Preview {
    NavigationSplitView {
        EmptyView()
    } detail: {
        DiskAnalysisView(rootPath: "/", totalUsedSpace: 500_000_000_000)
    }
}
