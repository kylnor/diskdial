import AppKit
import Foundation
import Observation

/// One app and everything that belongs to it, from the list to the Trash.
@MainActor
@Observable
final class AppUninstall: Identifiable {
    enum Step: Equatable { case looking, choosing, removing, finished(Outcome) }

    struct Outcome: Equatable {
        var movedBytes: Int64 = 0
        var movedPaths: Set<String> = []
        var failures: [Failure] = []
        /// The app itself would not move, so everything else was left alone.
        var appStayed = false
        var removedHelper = false
    }

    struct Failure: Equatable, Identifiable {
        let name: String
        let path: String
        let reason: String
        var id: String { path }
    }

    let app: CollectedFile
    let name: String
    /// The App Store and installers leave apps that only an administrator can move.
    let appNeedsAdministrator: Bool
    private(set) var step = Step.looking
    private(set) var files: [CollectedFile] = []
    private(set) var restricted: [String] = []
    private(set) var otherCopy: String?
    private(set) var isRunning = false
    private(set) var ticked: Set<String> = []

    private let bundleID: String?
    private let places: RelatedFiles.Places
    private let trasher: Collector.Trasher
    private let runningCheck: @MainActor (_ bundleID: String?, _ appPath: String) -> Bool

    init(
        app: CollectedFile,
        places: RelatedFiles.Places = .live,
        trasher: @escaping Collector.Trasher = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        runningCheck: @escaping @MainActor (String?, String) -> Bool = AppUninstall.isOpen
    ) {
        self.app = app
        self.places = places
        self.trasher = trasher
        self.runningCheck = runningCheck
        name = (app.name as NSString).deletingPathExtension
        appNeedsAdministrator = RelatedFiles.needsAdministrator(app.path)
        bundleID = RelatedFiles.bundleIdentifier(ofAppAt: app.path)
        refreshRunning()
    }

    /// Whether the item is an installed app that can be uninstalled, and not DiskDial or a part of another app.
    static func isOffered(for item: FolderItem) -> Bool {
        guard RelatedFiles.isAppBundle(item.path, isDirectory: item.isDirectory),
              item.path != Bundle.main.bundlePath,
              !ProtectedPaths.isProtected(item.path) else { return false }
        let folders = (item.path as NSString).deletingLastPathComponent.split(separator: "/")
        guard !folders.contains(where: { $0.lowercased().hasSuffix(".app") || $0 == ".Trash" }) else { return false }
        return FileManager.default.fileExists(atPath: item.path + "/Contents/Info.plist")
    }

    var plainFiles: [CollectedFile] { files.filter { $0.relatedKind?.mayHoldUserData != true } }
    var personalFiles: [CollectedFile] { files.filter { $0.relatedKind?.mayHoldUserData == true } }

    private var targets: [CollectedFile] {
        (appNeedsAdministrator ? [] : [app]) + files.filter { ticked.contains($0.path) }
    }

    var selectedBytes: Int64 { targets.reduce(0) { $0 + $1.size } }
    var canRemove: Bool { step == .choosing && !isRunning && !targets.isEmpty }

    func setTicked(_ file: CollectedFile, _ isTicked: Bool) {
        guard step == .choosing else { return }
        if isTicked { ticked.insert(file.path) } else { ticked.remove(file.path) }
    }

    func refreshRunning() { isRunning = runningCheck(bundleID, app.path) }

    func look(knownSize: (@MainActor (String) -> Int64?)? = nil) async {
        guard step == .looking else { return }
        let path = app.path
        let places = self.places
        let discovery = await Task.detached(priority: .userInitiated) {
            RelatedFiles.discover(appAt: path, in: places)
        }.value
        let found = await RelatedFiles.sizedFiles(for: discovery.candidates, appPath: path, knownSize: knownSize)
        guard !Task.isCancelled, step == .looking else { return }
        files = found.sorted { $0.size > $1.size }
        restricted = discovery.restricted
        otherCopy = discovery.otherCopy
        ticked = Set(plainFiles.map(\.path))
        step = .choosing
    }

    func moveToTrash() async {
        refreshRunning()
        guard canRemove else { return }
        let targets = self.targets
        step = .removing
        var outcome = Outcome()
        for file in targets {
            // Quitting can make an app clean up after itself.
            guard (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil else { continue }
            if let reason = await move(file) {
                outcome.failures.append(Failure(name: file.name, path: file.path, reason: reason))
                guard file.path != app.path else {
                    outcome.appStayed = true
                    break
                }
            } else {
                outcome.movedBytes += file.size
                outcome.movedPaths.insert(file.path)
                if file.relatedKind == .launchAgent { outcome.removedHelper = true }
            }
        }
        step = .finished(outcome)
    }

    private func move(_ file: CollectedFile) async -> String? {
        if let reason = ProtectedPaths.message(for: file.path, name: file.name) { return reason }
        let trasher = self.trasher
        return await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                try trasher(URL(fileURLWithPath: file.path))
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
    }

    static func isOpen(bundleID: String?, appPath: String) -> Bool {
        let own = (appPath as NSString).standardizingPath
        return NSWorkspace.shared.runningApplications.contains { running in
            guard !running.isTerminated else { return false }
            if let path = running.bundleURL?.standardizedFileURL.path { return path == own }
            return bundleID != nil && running.bundleIdentifier == bundleID
        }
    }
}
