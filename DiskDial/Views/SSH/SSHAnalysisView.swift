import SwiftUI

struct SSHAnalysisView: View {
    let connection: SSHConnection
    @State private var model = SSHScanModel()
    @State private var chartCollector = Collector()
    @State private var selected = Set<String>()
    @State private var review = Set<String>()
    @State private var search = ""
    @State private var showCleanup = false
    @State private var confirmation = ""

    private var explanationSource: ExplanationSource {
        guard let snapshot = model.snapshot else {
            return ExplanationSource(context: PathContext(platform: .unknown, home: nil, isRemote: true), host: connection.host)
        }
        let platform: PathPlatform = snapshot.platform == "linux" ? .linux : snapshot.platform == "darwin" ? .macOS : .unknown
        return ExplanationSource(tree: snapshot.tree, rootPath: snapshot.root,
            context: PathContext(platform: platform, home: snapshot.home, isRemote: true),
            host: connection.host, isPartial: !snapshot.complete || snapshot.errorCount > 0,
            capturedAt: snapshot.capturedAt, revision: snapshot.revision)
    }
    private func explained(_ entry: RemoteEntry) -> ExplainedItem {
        ExplainedItem(name: (entry.path as NSString).lastPathComponent,
            path: (model.snapshot?.root ?? connection.root).directoryPrefix + entry.path,
            allocatedSize: size(entry), kind: entry.kind)
    }

    private var node: FileTree.NodeID {
        model.snapshot?.tree.nodeID(forPath: "/" + model.currentPath, rootPath: "/") ?? FileTree.rootID
    }
    private var chartPath: String {
        if selected.count == 1, let path = selected.first,
           let entry = model.snapshot?.entries[path], entry.isDirectory, !entry.excluded {
            return path
        }
        return model.currentPath
    }
    private var shownSize: String { ByteFormatter.formatFileSize(chart?.size ?? model.bytes) }

    private var chart: ChartItem? {
        guard let snapshot = model.snapshot,
              let chartNode = snapshot.tree.nodeID(forPath: "/" + chartPath, rootPath: "/") else { return nil }
        return ChartItem.build(from: snapshot.tree, at: chartNode,
                               name: chartPath.isEmpty ? connection.name : snapshot.tree.name(of: chartNode),
                               path: "/" + chartPath)
    }
    private var children: [RemoteEntry] {
        guard let snapshot = model.snapshot else { return [] }
        if !search.isEmpty {
            return snapshot.entries.values.filter { $0.path.localizedStandardContains(search) }
                .sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }
                .prefix(1_000).map { $0 }
        }
        return snapshot.tree.childrenSortedForDisplay(of: node).compactMap { id in
            let relative = model.currentPath.isEmpty ? snapshot.tree.name(of: id) : model.currentPath + "/" + snapshot.tree.name(of: id)
            return snapshot.entries[relative]
        }
    }
    private func size(_ entry: RemoteEntry) -> Int64 {
        guard entry.isDirectory, let snapshot = model.snapshot,
              let id = snapshot.tree.nodeID(forPath: "/" + entry.path, rootPath: "/") else { return entry.size }
        return snapshot.tree.size(of: id)
    }
    private var reviewBytes: Int64 {
        review.reduce(0) { $0 + (model.snapshot?.entries[$1].map(size) ?? 0) }
    }
    private var canClean: Bool {
        model.snapshot?.complete == true && model.snapshot?.errorCount == 0 && !model.isScanning && !model.isCleaning
    }

    var body: some View {
        VStack(spacing: 0) {
            sourceHeader
            Divider()
            if model.isScanning {
                scanningState
            } else if model.snapshot != nil {
                HSplitView {
                    VStack(spacing: 12) {
                        if let chart {
                            RingsChartView(root: chart, allowsLocalFileActions: false,
                                           onSelectDirectory: navigate, onSelectCenter: resetChartOrGoUp)
                                .environment(chartCollector)
                        }
                        ZStack {
                            if selected.count == 1, let path = selected.first, let entry = model.snapshot?.entries[path] {
                                ItemExplanationStrip(item: explained(entry))
                            }
                        }
                        .frame(height: ItemExplanationStrip.height)
                        (chartPath.isEmpty ? Text("\(shownSize) in scanned files") : Text("\(shownSize) in this folder"))
                            .font(.headline).monospacedDigit()
                        Text("Allocated file bytes. Hard links counted once; other mounted filesystems are excluded.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(24).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                    fileList.frame(minWidth: 360, idealWidth: 430)
                }
            } else {
                ContentUnavailableView("Scan server storage", systemImage: "server.rack",
                                       description: Text("Choose Scan to see the largest files and folders on \(connection.host)."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let snapshot = model.snapshot, snapshot.errorCount > 0 || snapshot.excludedCount > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(snapshot.errorCount) coverage gaps; \(snapshot.excludedCount) links, special files or mount points excluded.", systemImage: "exclamationmark.triangle")
                    if snapshot.errorCount > 0 {
                        Text("Remote cleanup is disabled until a scan completes without coverage gaps.")
                        DisclosureGroup("Show coverage details") {
                            ScrollView {
                                Text(snapshot.warnings.joined(separator: "\n")).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 100)
                        }
                    }
                }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).textSelection(.enabled).padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let receipt = model.cleanupReceipt {
                Label(receipt, systemImage: "checkmark.circle").font(.callout).padding(12)
            }
            Divider()
            cleanupBar
        }
        .navigationTitle(connection.name)
        .navigationSubtitle("SSH · \(connection.host)")
        .task { model.scan(connection) }
        .onDisappear { model.cancel() }
        .onChange(of: model.snapshot == nil) { _, missing in
            if missing { review.removeAll(); selected.removeAll() }
        }
        .sheet(isPresented: $showCleanup) { cleanupSheet }
        .environment(\.explanationSource, explanationSource)
    }

    private var sourceHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(connection.host).font(.headline)
                Text(model.snapshot?.root ?? connection.root).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            if let snapshot = model.snapshot {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(ByteFormatter.formatCapacity(snapshot.available)) available").monospacedDigit()
                    Text("of \(ByteFormatter.formatCapacity(snapshot.capacity)) on this filesystem")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.isScanning {
                Button("Cancel Scan") { model.cancel() }
            } else {
                Button("Scan", systemImage: "arrow.clockwise") {
                    selected.removeAll(); review.removeAll(); model.scan(connection)
                }.disabled(model.isCleaning).keyboardShortcut("r", modifiers: .command)
            }
        }.padding(18)
    }

    private var scanningState: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Scanning \(connection.host)").font(.title3)
            Text(verbatim: String(localized: "\(model.count) items") + " · " + ByteFormatter.formatFileSize(model.bytes))
                .monospacedDigit().foregroundStyle(.secondary)
            Text("Reading file metadata on the server. No file contents are downloaded.")
                .font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Up", systemImage: "chevron.up", action: goUp).disabled(model.currentPath.isEmpty)
                Text(model.currentPath.isEmpty ? "/" : model.currentPath)
                    .lineLimit(1).truncationMode(.middle).help(model.currentPath)
                Spacer()
            }.padding(12)
            TextField("Find files and folders", text: $search)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.bottom, 8)
            List(children, id: \.path, selection: $selected) { entry in
                HStack(spacing: 10) {
                    Image(systemName: entry.isDirectory ? "folder" : entry.kind == "symlink" ? "link" : "doc")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text((entry.path as NSString).lastPathComponent).lineLimit(1)
                        if !search.isEmpty { Text(entry.path).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    if entry.excluded { Text("Excluded").font(.caption).foregroundStyle(.secondary) }
                    Text(ByteFormatter.formatFileSize(size(entry))).monospacedDigit()
                    ExplainButton(item: explained(entry))
                    if entry.isDirectory && !entry.excluded {
                        Button("Open folder", systemImage: "chevron.right") { navigate("/" + entry.path) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                .tag(entry.path).help(entry.path)
                .contextMenu {
                    if entry.isDirectory && !entry.excluded {
                        Button("Open Folder") { navigate("/" + entry.path) }
                    }
                    Button("Add to Cleanup Review") { addToReview([entry.path]) }
                        .disabled(entry.excluded || !canClean)
                }
            }
            if !search.isEmpty { Text("Showing up to 1,000 matching items").font(.caption).foregroundStyle(.secondary).padding(8) }
            HStack {
                Text("Largest first").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Review Selected") { addToReview(selected) }.disabled(selected.isEmpty || !canClean)
            }.padding(12)
        }
    }

    private var cleanupBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray").foregroundStyle(.secondary)
            if model.isCleaning {
                ProgressView().controlSize(.small)
                Text("Cleaning selected items on \(connection.host)…")
            } else if review.isEmpty {
                Text("Select items to review before deleting anything.").foregroundStyle(.secondary)
            } else {
                Text("\(String(localized: "\(review.count) items")) · \(ByteFormatter.formatFileSize(reviewBytes)) selected").monospacedDigit()
                Button("Clear Review") { review.removeAll() }
            }
            Spacer()
            Button("Review Cleanup…") { confirmation = ""; showCleanup = true }
                .disabled(review.isEmpty || !canClean)
        }.padding(16)
    }

    private var cleanupSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete selected items on \(connection.host)?").font(.title2.weight(.semibold))
            Text("This permanently removes these files from the server. They do not go to your Mac’s Trash. Space shared by snapshots or hard links may remain allocated.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(review.sorted(), id: \.self) { path in
                        HStack {
                            Text(path).textSelection(.enabled)
                            Spacer()
                            Button("Remove") { review.remove(path) }.buttonStyle(.borderless)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 80, maxHeight: 220)
            Text("Type \(connection.host) to confirm the server.").font(.callout)
            TextField("SSH host", text: $confirmation).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { showCleanup = false }.keyboardShortcut(.cancelAction)
                Button("Permanently Delete", role: .destructive) {
                    showCleanup = false
                    model.cleanup(review, connection: connection)
                }.disabled(confirmation != connection.host || review.isEmpty || !canClean)
            }
        }.padding(28).frame(width: 580)
    }

    private func addToReview(_ paths: Set<String>) {
        guard canClean, let snapshot = model.snapshot else { return }
        for path in paths where snapshot.entries[path]?.excluded == false {
            if review.contains(where: { path.hasPrefix($0 + "/") }) { continue }
            review = review.filter { !$0.hasPrefix(path + "/") }
            review.insert(path)
        }
    }
    private func navigate(_ chartPath: String) {
        let relative = String(chartPath.dropFirst())
        guard let entry = model.snapshot?.entries[relative], entry.isDirectory, !entry.excluded else { return }
        model.currentPath = relative; selected.removeAll(); search = ""
    }
    private func resetChartOrGoUp() {
        if chartPath != model.currentPath { selected.removeAll() }
        else { goUp() }
    }
    private func goUp() {
        model.currentPath = model.currentPath.split(separator: "/").dropLast().joined(separator: "/")
        selected.removeAll(); search = ""
    }
}
