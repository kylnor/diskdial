import AppKit
import SwiftUI

struct ContentView: View {
    @State private var deviceMonitor = DeviceMonitor()
    @State private var scanAccess = ScanAccess()
    @State private var itemExplainer = ItemExplainer()
    @AppStorage("sidebar_folders") private var storedFolders = ""
    @State private var selection: String?
    @State private var active: DeviceInfo?
    @State private var activeSSH: SSHConnection?
    @State private var isAddingSSH = false
    @AppStorage("ssh_connections_v1") private var storedSSH = "[]"

    private var connections: [SSHConnection] {
        (try? JSONDecoder().decode([SSHConnection].self, from: Data(storedSSH.utf8))) ?? []
    }
    private func saveConnections(_ values: [SSHConnection]) {
        if let data = try? JSONEncoder().encode(values), let text = String(data: data, encoding: .utf8) { storedSSH = text }
    }
    @State private var isChoosingFolder = false
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var didSelectInitialLocation = false
    @AppStorage("last_location") private var lastLocation = ""
    @State private var navigationRequest: NavigationRequest?
    @State private var restoringSelection = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LocationsSidebar(
                devices: deviceMonitor.devices,
                folders: folderLocations,
                selection: $selection,
                onAddFolder: addFolder,
                onRemoveFolder: removeFolder,
                connections: connections,
                onAddSSH: { isAddingSSH = true },
                onRemoveSSH: { connection in
                    saveConnections(connections.filter { $0.id != connection.id })
                    if activeSSH?.id == connection.id { activeSSH = nil; selection = nil }
                }
            )
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 300)
        } detail: {
            if let activeSSH {
                SSHAnalysisView(connection: activeSSH).id(activeSSH.id)
            } else if let active {
                DiskAnalysisView(
                    rootPath: active.path,
                    rootName: active.name,
                    totalUsedSpace: active.usedBytes,
                    navigationRequest: navigationRequest,
                    onScanFinished: {
                        withAnimation(A11y.reduceMotion ? nil : .default) {
                            columnVisibility = .detailOnly
                        }
                    }
                )
                .id(active.path)
            } else {
                placeholder
            }
        }
        .frame(
            minWidth: 980, idealWidth: 1280, maxWidth: .infinity,
            minHeight: 600, idealHeight: 800, maxHeight: .infinity
        )
        .sheet(isPresented: $isAddingSSH) {
            SSHConnectionSheet { connection in
                saveConnections(connections + [connection])
                selection = "ssh:" + connection.id.uuidString
            }
        }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { addFolder(at: url) }
        }
        .fileDialogConfirmationLabel("Scan")
        .fileDialogMessage("Choose a folder to analyze")
        .onChange(of: selection) { _, path in
            Task { @MainActor in open(path) }
        }
        .onChange(of: active?.path) { _, path in
            if let path { lastLocation = path }
        }

        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            func value(_ key: String) -> String? {
                guard let index = args.firstIndex(of: key), args.indices.contains(index + 1) else { return nil }
                return args[index + 1]
            }
            if let host = value("--ssh-host"), let root = value("--ssh-root") {
                let connection = SSHConnection(name: host, host: host, root: root)
                if connection.validationMessage == nil { active = nil; activeSSH = connection }
            } else if let path = value("--scan-path"), path.hasPrefix("/") {
                activeSSH = nil
                active = folder(path: path, name: nil)
            }
        }
        .environment(scanAccess)
        .environment(itemExplainer)
        .environment(\.sidebarFolders, sidebarFolders)
    }

    private var sidebarFolders: SidebarFolders {
        SidebarFolders(
            paths: Set(folderLocations.map(\.path)),
            add: { path, size in addFolderToSidebar(path, size: size) },
            remove: { path in removeFolder(atPath: path) }
        )
    }

    private func addFolderToSidebar(_ path: String, size: Int64?) {
        if ScanAccess.isSandboxed {
            guard scanAccess.addGrant(forPath: path) != nil else { return }
        } else if !savedFolderPaths.contains(path) {
            storedFolders = (savedFolderPaths + [path]).joined(separator: "\n")
        }
        if let size { FolderSizeStore.shared.record(size, for: path) }
    }

    private func removeFolder(atPath path: String) {
        if let folder = folderLocations.first(where: { $0.path == path }) {
            removeFolder(folder)
        }
    }

    private var primaryVolume: DeviceInfo? {
        deviceMonitor.devices.first(where: { $0.path == "/" }) ?? deviceMonitor.devices.first
    }

    private var placeholder: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                Text("Make room.")
                    .font(.system(size: 34, weight: .semibold))
                Text("See what fills your storage. Choose what stays.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            if let volume = primaryVolume, volume.totalBytes > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(volume.name, systemImage: "internaldrive")
                            .font(.headline)
                        Spacer()
                        Text("\(ByteFormatter.formatCapacity(volume.availableBytes)) available of \(volume.formattedTotalStorage)")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Gauge(value: Double(volume.usedBytes), in: 0...Double(volume.totalBytes)) {
                        EmptyView()
                    }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(.accentColor)
                }
                .padding(14)
                .frame(maxWidth: 460)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 10) {
                if let volume = primaryVolume {
                    Button("Scan \(volume.name)", systemImage: "internaldrive") {
                        selection = volume.path
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                if !ScanAccess.isSandboxed {
                    Button("Scan Home", systemImage: "house") {
                        addFolder(at: URL(fileURLWithPath: UserHome.path))
                    }
                    .controlSize(.large)
                }
                Button("Scan a Folder…", systemImage: "folder", action: addFolder)
                    .controlSize(.large)
                Button("Connect over SSH…", systemImage: "server.rack") { isAddingSSH = true }
                    .controlSize(.large)
            }

            HStack(alignment: .top, spacing: 20) {
                welcomePillar(
                    icon: "dial.medium",
                    title: "Machined dial",
                    detail: "Scrub, rotate, and drill in with mass-weighted inertia."
                )
                welcomePillar(
                    icon: "questionmark.circle",
                    title: "Safe to clear & AI",
                    detail: "Auto-spotted caches plus on-device Apple Intelligence."
                )
                welcomePillar(
                    icon: "server.rack",
                    title: "Zero-daemon SSH",
                    detail: "Scan remote servers with your existing SSH keys."
                )
            }
            .frame(maxWidth: 560)
            .padding(.top, 4)

            Text("Cleanup always starts with your selection. File contents never leave your Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("DiskDial")
    }

    private func welcomePillar(icon: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.callout.weight(.medium))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectInitialLocation() {
        guard selection == nil, !didSelectInitialLocation, !deviceMonitor.devices.isEmpty else { return }
        didSelectInitialLocation = true
        let canOpen = { (location: DeviceInfo) in
            !ScanAccess.isSandboxed || scanAccess.isGranted(location.path)
        }
        let locations = deviceMonitor.devices + folderLocations
        if let last = locations.first(where: { $0.path == lastLocation }),
           Self.isInternal(last.path), canOpen(last) {
            selection = last.path
        } else if let computer = deviceMonitor.devices.first(where: { $0.path == "/" }), canOpen(computer) {
            selection = computer.path
        }
    }

    private static func isInternal(_ path: String) -> Bool {
        path != "/Volumes" && !path.hasPrefix("/Volumes/")
    }

    private var savedFolderPaths: [String] {
        storedFolders.split(separator: "\n").map(String.init)
    }

    private var folderLocations: [DeviceInfo] {
        let devicePaths = Set(deviceMonitor.devices.map(\.path))
        if ScanAccess.isSandboxed {
            return scanAccess.grants
                .filter { !devicePaths.contains($0.path) }
                .map { folder(path: $0.path, name: $0.name) }
        }
        return savedFolderPaths
            .filter { !devicePaths.contains($0) && FileManager.default.fileExists(atPath: $0) }
            .map { folder(path: $0, name: nil) }
    }

    private func folder(path: String, name: String?) -> DeviceInfo {
        let last = (path as NSString).lastPathComponent
        return DeviceInfo(
            name: name ?? (last.isEmpty ? path : last),
            icon: "folder",
            path: path,
            totalBytes: 0,
            availableBytes: 0
        )
    }

    private func open(_ path: String?) {
        if let path, path.hasPrefix("ssh:"), let connection = connections.first(where: { "ssh:" + $0.id.uuidString == path }) {
            active = nil; activeSSH = connection; return
        }
        activeSSH = nil
        guard let path else {
            active = nil
            return
        }
        if let active, path == active.path {
            if restoringSelection {
                restoringSelection = false
            } else {
                navigationRequest = NavigationRequest(path: path)
            }
            return
        }

        if let active, path != active.path,
           folderLocations.contains(where: { $0.path == path }),
           SidebarFolders.path(path, isInside: active.path) {
            navigationRequest = NavigationRequest(path: path)
            return
        }

        if let device = deviceMonitor.devices.first(where: { $0.path == path }) {
            guard ScanAccess.isSandboxed, !scanAccess.isGranted(device.path) else {
                active = device
                return
            }
            guard let opened = requestAccess(to: device) else {
                restoringSelection = active != nil
                selection = active?.path
                return
            }
            active = opened
            if opened.path != path { selection = opened.path }
            return
        }

        if let folder = folderLocations.first(where: { $0.path == path }) {
            active = folder
        }
    }

    private func requestAccess(to device: DeviceInfo) -> DeviceInfo? {
        let isBootVolume = device.path == "/"
        let start = isBootVolume
            ? URL(fileURLWithPath: "/")
            : URL(fileURLWithPath: device.path).deletingLastPathComponent()
        guard let grant = scanAccess.requestGrant(
            startingAt: start,
            suggestedName: isBootVolume ? nil : device.name
        ) else { return nil }
        let matched = grant.path == device.path
        return DeviceInfo(
            name: grant.name, icon: device.icon, path: grant.path,
            totalBytes: matched ? device.totalBytes : 0,
            availableBytes: matched ? device.availableBytes : 0
        )
    }

    private func addFolder() {
        if ScanAccess.isSandboxed {
            guard let grant = scanAccess.requestGrant() else { return }
            selection = grant.path
            return
        }

        isChoosingFolder = true
    }

    private func addFolder(at url: URL) {
        let path = url.path
        if !deviceMonitor.devices.contains(where: { $0.path == path }),
           !savedFolderPaths.contains(path) {
            storedFolders = (savedFolderPaths + [path]).joined(separator: "\n")
        }
        selection = path
    }

    private func removeFolder(_ folder: DeviceInfo) {
        let wasSelected = selection == folder.path
        if ScanAccess.isSandboxed {
            if let grant = scanAccess.grants.first(where: { $0.path == folder.path }) {
                scanAccess.removeGrant(grant)
            }
        } else {
            storedFolders = savedFolderPaths.filter { $0 != folder.path }.joined(separator: "\n")
        }
        FolderSizeStore.shared.forget(folder.path)
        if wasSelected {
            let keepActive = active.map { $0.path != folder.path } ?? false
            restoringSelection = keepActive
            selection = keepActive ? active?.path : nil
        }
    }
}

#Preview {
    ContentView()
}
