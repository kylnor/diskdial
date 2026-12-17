import Foundation
import Observation

struct RemoteEntry: Decodable, Sendable {
    let path: String
    let kind: String
    let size: Int64
    let logicalSize: Int64
    let token: String
    let excluded: Bool
    var mtime_ns: Int64? = nil
    var isDirectory: Bool { kind == "directory" }
}

struct RemoteMessage: Decodable, Sendable {
    let type: String
    var version: Int?
    var root: String?
    var rootToken: String?
    var device: String?
    var capacity: Int64?
    var available: Int64?
    var entries: [RemoteEntry]?
    var count: Int?
    var bytes: Int64?
    var errors: Int?
    var excluded: Int?
    var elapsed: Double?
    var path: String?
    var removed: Int?
    var platform: String?
    var home: String?
    var mtime_ns: Int64?
    var message: String?
}

struct RemoteSnapshot: Sendable {
    var tree: FileTree
    var entries: [String: RemoteEntry] = [:]
    var root = ""
    var rootToken = ""
    var device = ""
    var capacity: Int64 = 0
    var available: Int64 = 0
    var warnings: [String] = []
    var errorCount = 0
    var excludedCount = 0
    var elapsed: Double = 0
    var complete = false
    var platform: String?
    var home: String?
    var capturedAt = Date()
    var revision = UUID()

    init(name: String) { tree = FileTree(rootName: name) }

    func cleanupRequest(paths: Set<String>) throws -> Data {
        guard complete, errorCount == 0, !paths.isEmpty else {
            throw SSHFailure(String(localized: "Complete a scan without coverage errors before remote cleanup."))
        }
        let minimal = paths.filter { path in !paths.contains { path.hasPrefix($0 + "/") } }.sorted()
        let selections: [[String: Any]] = try minimal.map { path in
            guard let entry = entries[path], !entry.excluded else {
                throw SSHFailure(String(localized: "An excluded or unknown item cannot be cleaned up."))
            }
            let prefix = path + "/"
            let members = entries.filter { $0.key == path || $0.key.hasPrefix(prefix) }
            guard !members.values.contains(where: \.excluded) else {
                throw SSHFailure(String(localized: "This folder contains excluded entries. Choose individual files instead."))
            }
            return ["path": path, "snapshot": members.mapValues(\.token)]
        }
        return try JSONSerialization.data(withJSONObject: [
            "version": 1, "action": "cleanup", "confirm": "permanently-delete-selected",
            "root": root, "rootToken": rootToken, "device": device, "selections": selections
        ])
    }
}

/// A stream is trusted only after a valid hello, every batch, and a matching done receipt.
struct RemoteScanAssembler {
    private(set) var snapshot: RemoteSnapshot
    private var nodes: [String: FileTree.NodeID] = ["": FileTree.rootID]
    private var hello = false
    private var done = false
    private(set) var count = 0
    private(set) var bytes: Int64 = 0

    init(name: String) { snapshot = RemoteSnapshot(name: name) }

    mutating func consume(_ data: Data) throws {
        let message = try JSONDecoder().decode(RemoteMessage.self, from: data)
        guard !done else { throw SSHFailure("Unexpected output after the scan receipt.") }
        switch message.type {
        case "hello":
            guard !hello, message.version == 1, let root = message.root, root.hasPrefix("/"),
                  let token = message.rootToken, let device = message.device else {
                throw SSHFailure("Unsupported SSH scanner response.")
            }
            hello = true
            snapshot.root = root; snapshot.rootToken = token; snapshot.device = device
            snapshot.capacity = message.capacity ?? 0; snapshot.available = message.available ?? 0
            snapshot.platform = message.platform; snapshot.home = message.home
            snapshot.tree.setModificationNanoseconds(message.mtime_ns, of: FileTree.rootID)
        case "entries":
            guard hello, let entries = message.entries else { throw SSHFailure("Missing scan header.") }
            for entry in entries {
                let components = entry.path.split(separator: "/", omittingEmptySubsequences: false)
                guard !entry.path.isEmpty, !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                      !entry.path.contains("\0"), snapshot.entries[entry.path] == nil, entry.size >= 0,
                      ["directory", "file", "symlink", "special"].contains(entry.kind) else {
                    throw SSHFailure("Invalid or duplicate remote file record.")
                }
                let parent = components.dropLast().joined(separator: "/")
                guard let parentID = nodes[parent], snapshot.tree.isDirectory(parentID) else {
                    throw SSHFailure("The remote scan returned a file without its parent directory.")
                }
                let id = snapshot.tree.addNode(name: String(components.last!), parent: parentID,
                                               size: entry.size, isDirectory: entry.isDirectory,
                                               observedKind: entry.excluded ? .excluded : entry.isDirectory ? .directory : .regularFile,
                                               modificationNanoseconds: entry.mtime_ns)
                nodes[entry.path] = id
                snapshot.entries[entry.path] = entry
                count += 1
                let (sum, overflow) = bytes.addingReportingOverflow(entry.size)
                guard !overflow else { throw SSHFailure("Remote size total is too large.") }
                bytes = sum
            }
        case "warning":
            guard hello else { throw SSHFailure("Missing scan header.") }
            snapshot.errorCount += 1
            if snapshot.warnings.count < 20 {
                snapshot.warnings.append("\(message.path ?? ""): \(message.message ?? "Unreadable path")")
            }
        case "done":
            guard hello, message.count == count, message.bytes == bytes,
                  message.errors == snapshot.errorCount else {
                throw SSHFailure("The SSH scan receipt does not match the received files.")
            }
            done = true
            snapshot.complete = true
            snapshot.excludedCount = message.excluded ?? 0
            snapshot.elapsed = message.elapsed ?? 0
            snapshot.tree.rollUpDirectorySizes()
        case "fatal": throw SSHFailure(message.message ?? String(localized: "The server could not scan this location."))
        default: throw SSHFailure("Unknown SSH scan record.")
        }
    }

    func finish() throws -> RemoteSnapshot {
        guard done else { throw SSHFailure(String(localized: "The connection ended before the scan completed. Cleanup is disabled.")) }
        return snapshot
    }
}

@MainActor
@Observable
final class SSHScanModel {
    private(set) var snapshot: RemoteSnapshot?
    private(set) var isScanning = false
    private(set) var isCleaning = false
    private(set) var count = 0
    private(set) var bytes: Int64 = 0
    private(set) var message: String?
    private(set) var cleanupReceipt: String?
    var currentPath = ""
    private var process: SSHProcess?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func scan(_ connection: SSHConnection) {
        cancel()
        let generation = UUID(); self.generation = generation
        snapshot = nil; message = nil; cleanupReceipt = nil
        currentPath = ""; count = 0; bytes = 0; isScanning = true
        let process = SSHProcess(); self.process = process
        task = Task { [weak self] in
            do {
                let request = try JSONSerialization.data(withJSONObject: ["version": 1, "action": "scan", "root": connection.root])
                let assembler = Mutex(RemoteScanAssembler(name: connection.name))
                let lastProgress = Mutex(Date.distantPast)
                try await process.run(connection: connection, request: request) { [weak self] line in
                    let progress = try assembler.withLock { value -> (Int, Int64) in
                        try value.consume(line)
                        return (value.count, value.bytes)
                    }
                    let publish = lastProgress.withLock { last -> Bool in
                        guard Date().timeIntervalSince(last) >= 0.2 else { return false }
                        last = Date(); return true
                    }
                    if publish {
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == generation else { return }
                            self.count = progress.0; self.bytes = progress.1
                        }
                    }
                }
                let result = try assembler.withLock { try $0.finish() }
                guard let self, self.generation == generation else { return }
                self.snapshot = result
                self.count = result.entries.count; self.bytes = result.tree.size(of: .zero)
                self.isScanning = false; self.process = nil; self.task = nil
            } catch {
                guard let self, self.generation == generation else { return }
                self.message = error is CancellationError ? String(localized: "Scan cancelled. Scan again before cleaning up.") : error.localizedDescription
                self.isScanning = false; self.process = nil; self.task = nil
            }
        }
    }

    func cancel() {
        generation = UUID()
        process?.cancel(); task?.cancel()
        process = nil; task = nil
        if isScanning { message = String(localized: "Scan cancelled. Scan again before cleaning up.") }
        if isCleaning {
            snapshot = nil
            message = String(localized: "Cleanup interrupted. Some items may have been removed. Scan again before retrying.")
        }
        isScanning = false; isCleaning = false
    }

    @concurrent
    private static func makeCleanupRequest(snapshot: RemoteSnapshot, paths: Set<String>) async throws -> Data {
        try snapshot.cleanupRequest(paths: paths)
    }

    func cleanup(_ paths: Set<String>, connection: SSHConnection) {
        guard !isScanning, !isCleaning, let snapshot else { return }
        isCleaning = true; message = nil; cleanupReceipt = nil
        let generation = UUID(); self.generation = generation
        self.snapshot = nil
        let process = SSHProcess(); self.process = process
        task = Task { [weak self] in
            var removedCount = 0
            let removed = Mutex(Set<String>())
            let completed = Mutex(false)
            do {
                let request = try await Self.makeCleanupRequest(snapshot: snapshot, paths: paths)
                try Task.checkCancellation()
                try await process.run(connection: connection, request: request) { line in
                    let response = try JSONDecoder().decode(RemoteMessage.self, from: line)
                    switch response.type {
                    case "removed":
                        guard let path = response.path, paths.contains(path) else { throw SSHFailure("Unexpected cleanup receipt.") }
                        _ = removed.withLock { $0.insert(path) }
                    case "cleanupDone":
                        guard response.removed == removed.withLock({ $0.count }) else {
                            throw SSHFailure("The cleanup receipt does not match the removed items.")
                        }
                        completed.withLock { $0 = true }
                    case "fatal": throw SSHFailure(response.message ?? String(localized: "Remote cleanup stopped."))
                    default: throw SSHFailure("Unexpected remote cleanup response.")
                    }
                }
                guard completed.withLock({ $0 }) else { throw SSHFailure(String(localized: "Connection lost before cleanup was confirmed.")) }
                removedCount = removed.withLock { $0.count }
                guard let self, self.generation == generation else { return }
                self.cleanupReceipt = String(localized: "Items removed on \(connection.host): \(removedCount). Scan again to see current free space.")
            } catch {
                guard let self, self.generation == generation else { return }
                removedCount = removed.withLock { $0.count }
                self.message = String(localized: "Cleanup stopped. \(error.localizedDescription) Items confirmed removed: \(removedCount). Scan again before retrying.")
            }
            guard let self, self.generation == generation else { return }
            self.snapshot = nil
            self.isCleaning = false; self.process = nil; self.task = nil
        }
    }
}
