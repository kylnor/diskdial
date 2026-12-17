import Foundation

enum PathPlatform: String, Codable, Sendable { case macOS, linux, unknown }

struct PathContext: Hashable, Sendable {
    let platform: PathPlatform
    let home: String?
    let isRemote: Bool
    var caseSensitive = true
    var projectMarkers: Set<String> = []
}

enum ExplanationConfidence: String, Sendable { case known, guess, unknown }

enum DeletionImpact: String, Sendable {
    case usuallyRecreated, mayContainUserData, installedSoftware, systemManaged, unknown
    var label: String {
        switch self {
        case .usuallyRecreated: String(localized: "Usually recreated")
        case .mayContainUserData: String(localized: "May contain user data")
        case .installedSoftware: String(localized: "Installed software")
        case .systemManaged: String(localized: "System-managed")
        case .unknown: String(localized: "Unknown consequences")
        }
    }
}

struct KnownPathEntry: Sendable, Equatable {
    let name: String
    let explanation: String
    let creator: String
    let regenerates: Bool
    let deletionNote: String
    let impact: DeletionImpact
    var confidence: ExplanationConfidence { .known }
    var matchedByName = false
}

/// Pure path matching. No filesystem, file contents, child enumeration or network access.
enum KnownPathMatcher {
    static func normalized(_ value: String, context: PathContext) -> String? {
        var path = value
        if path == "~" || path.hasPrefix("~/") {
            guard let home = context.home else { return nil }
            path = home + path.dropFirst()
        }
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let components = path.split(separator: "/")
        guard !components.contains(".."), !components.contains(".") else { return nil }
        path = "/" + components.joined(separator: "/")
        return context.caseSensitive ? path : path.lowercased()
    }

    static func match(path: String, context: PathContext) -> KnownPathEntry? {
        match(path: path, context: context, locations: KnownLocations(context: context))
    }

    /// For checking many paths: `locations` is the same for all of them, only the project markers differ.
    static func match(path: String, context: PathContext, locations: KnownLocations) -> KnownPathEntry? {
        locations.entry(at: path) ?? projectFolder(path: path, context: context)
    }

    /// Only exact, distinctive tool directory names. Generic cache/tmp/dist names do not qualify.
    private static let projectFolders: [String: KnownPathEntry] = {
        func entry(_ name: String, _ creator: String) -> KnownPathEntry {
            KnownPathEntry(
                name: name, explanation: String(localized: "Looks like a tool-generated folder, recognized by its name."),
                creator: creator, regenerates: true,
                deletionNote: String(localized: "This data is commonly recreated by the tool, but local edits, environment setup or configuration stored here may be lost."),
                impact: .usuallyRecreated, matchedByName: true
            )
        }
        let python = entry(String(localized: "Python environment"), "Python")
        return [
            "node_modules": entry(String(localized: "Node.js dependencies"), "npm / pnpm / Yarn"),
            ".build": entry(String(localized: "Swift build output"), "Swift Package Manager"),
            "__pycache__": entry(String(localized: "Python bytecode cache"), "Python"),
            ".venv": python,
            "venv": python,
            ".next": entry(String(localized: "Next.js build output"), "Next.js"),
            ".gradle": entry(String(localized: "Gradle working data"), "Gradle"),
            "Pods": entry(String(localized: "CocoaPods dependencies"), "CocoaPods"),
            "target": entry(String(localized: "Rust build output"), "Cargo"),
        ]
    }()

    private static let projectFoldersByLowercaseName = Dictionary(
        uniqueKeysWithValues: projectFolders.map { ($0.key.lowercased(), $0.value) }
    )

    private static func projectFolder(path: String, context: PathContext) -> KnownPathEntry? {
        // A copy that ships inside an app or a system-wide install is part of that software. Nothing rebuilds it.
        guard let path = normalized(path, context: context), !isInsideInstalledSoftware(path) else { return nil }
        let folders = context.caseSensitive ? projectFolders : projectFoldersByLowercaseName
        for component in path.split(separator: "/").reversed() {
            let name = String(component)
            // "target" is an ordinary word, so it needs Cargo's project file beside it.
            if name == "target", !context.projectMarkers.contains("Cargo.toml") { continue }
            if let entry = folders[name] { return entry }
        }
        return nil
    }

    private static let installRoots = ["/opt", "/usr", "/applications", "/library", "/system"]
    private static let bundleExtensions: Set<String> = [
        "appex", "bundle", "framework", "kext", "plugin", "xpc",
    ]

    /// Whether the path sits in a system-wide install folder, on this disk or a mounted one, or below a macOS bundle.
    static func isInsideInstalledSoftware(_ path: String) -> Bool {
        var lower = path.lowercased()
        let parts = lower.split(separator: "/")
        if parts.count > 2, parts[0] == "volumes" { lower = "/" + parts.dropFirst(2).joined(separator: "/") }
        if installRoots.contains(where: { lower == $0 || lower.hasPrefix($0 + "/") }) { return true }
        // An app holds "Contents". A folder that is only named after a .app web address does not.
        if lower.contains(".app/contents/") { return true }
        return lower.split(separator: "/").dropLast().contains {
            // ".bundle" alone is Ruby's settings folder. NSString reports no extension for it.
            bundleExtensions.contains((String($0) as NSString).pathExtension)
        }
    }
}

/// The fixed locations DiskDial knows, resolved once for a home folder and platform.
/// Build it once and reuse it when checking many paths.
struct KnownLocations: Sendable {
    private struct Location: Sendable {
        let root: String
        let prefix: String
        let entry: KnownPathEntry
    }

    private let context: PathContext
    private let locations: [Location]
    private let cachesRoot: String?

    init(context: PathContext) {
        self.context = context
        let rules = switch context.platform {
        case .macOS: Self.macOS(home: context.home)
        case .linux: Self.linux
        case .unknown: [(String, KnownPathEntry)]()
        }
        locations = rules.compactMap { path, entry in
            KnownPathMatcher.normalized(path, context: context).map { Location(root: $0, prefix: $0 + "/", entry: entry) }
        }
        cachesRoot = context.platform == .macOS ? KnownPathMatcher.normalized("~/Library/Caches", context: context) : nil
    }

    /// The most specific known location that holds the path.
    func entry(at path: String) -> KnownPathEntry? {
        guard let path = KnownPathMatcher.normalized(path, context: context) else { return nil }
        let best = locations
            .filter { path == $0.root || path.hasPrefix($0.prefix) }
            .max { $0.root.utf8.count < $1.root.utf8.count }
        if let cachesRoot, best.map({ $0.root.utf8.count < cachesRoot.utf8.count }) ?? true,
           path == cachesRoot || path.hasPrefix(cachesRoot + "/") {
            let owner = path.dropFirst(cachesRoot.count).split(separator: "/").first.map(String.init)
            return Self.entry(
                String(localized: "Application caches"), String(localized: "Working cache data stored by applications."),
                owner ?? String(localized: "Applications"),
                String(localized: "Applications commonly rebuild caches, which can require downloads or temporarily slower startup. A path alone cannot confirm every file's purpose.")
            )
        }
        return best?.entry
    }

    private static func entry(
        _ name: String, _ explanation: String, _ creator: String,
        _ consequence: String, _ impact: DeletionImpact = .usuallyRecreated
    ) -> KnownPathEntry {
        KnownPathEntry(name: name, explanation: explanation, creator: creator,
                       regenerates: impact == .usuallyRecreated, deletionNote: consequence, impact: impact)
    }

    private static func macOS(home: String?) -> [(String, KnownPathEntry)] {
        let catalog: [(String, KnownPathEntry)] = CleanableCacheCatalog.locations.compactMap { location in
            var root = location.path
            if root.hasPrefix(UserHome.path + "/") {
                guard let home else { return nil }
                root = home + root.dropFirst(UserHome.path.count)
            }
            return (root, catalogEntry(named: location.name))
        }
        return catalog + [
            ("~/Library/Developer/CoreSimulator", entry(String(localized: "Simulator data"), String(localized: "Virtual Apple devices, installed apps and simulator data."), "Xcode / Simulator", String(localized: "Simulated device state and app data may be lost; downloaded runtimes may need to be fetched again."), .mayContainUserData)),
            ("/Library/Developer/CoreSimulator", entry(String(localized: "Simulator runtimes"), String(localized: "Shared runtime images used by Apple device simulators."), "Xcode / Simulator", String(localized: "Installed simulator runtimes may become unavailable until installed again."), .systemManaged)),
            ("~/Library/Application Support/MobileSync/Backup", entry(String(localized: "Device backups"), String(localized: "Local backups of iPhone or iPad data."), "Finder / Apple device services", String(localized: "The stored backup and its restore history would be lost. It is not recreated from the original device's past state."), .mayContainUserData)),
            ("~/Library/Mail", entry("Mail", String(localized: "Mail messages, attachments and local mailbox data."), "Apple Mail", String(localized: "Locally stored messages and attachments may be lost, and Mail may need to rebuild its indexes."), .mayContainUserData)),
            ("~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", entry(String(localized: "Mail downloads"), String(localized: "Working copies of attachments opened from Mail."), "Apple Mail", String(localized: "Original attachments may remain in their messages, but changes made only to these copies may be lost."), .mayContainUserData)),
            ("~/Library/Containers/com.docker.docker", entry("Docker Desktop", String(localized: "Docker's local storage, including its virtual disk."), "Docker Desktop", String(localized: "Container images, containers and volumes can include application or database data. Their loss may not be recoverable without backups."), .mayContainUserData)),
        ]
    }

    private static let linux: [(String, KnownPathEntry)] = {
        func rule(_ path: String, _ name: String, _ creator: String, _ consequence: String,
                  _ impact: DeletionImpact = .usuallyRecreated) -> (String, KnownPathEntry) {
            (path, entry(name, name, creator, consequence, impact))
        }
        return [
            rule("~/.cache", String(localized: "Application caches"), String(localized: "Applications"), String(localized: "Applications commonly rebuild this working data. Offline downloads or application-specific state may also be present.")),
            rule("~/.cache/pip", String(localized: "Python package cache"), "pip", String(localized: "Packages may need to be downloaded again when installing dependencies.")),
            rule("~/.npm", String(localized: "npm working data"), "npm", String(localized: "Cached packages may need downloading again; working records and logs may also be lost.")),
            rule("~/.cargo/registry", String(localized: "Rust package registry"), "Cargo", String(localized: "Downloaded Rust packages and registry indexes may need fetching again.")),
            rule("~/.local/share/Trash", String(localized: "Trash"), String(localized: "Desktop file manager"), String(localized: "These files would lose this remaining local restore route."), .mayContainUserData),
            rule("/var/lib/docker", String(localized: "Docker storage"), "Docker", String(localized: "Container images, containers and volumes can include application or database data. Their loss may not be recoverable without backups."), .mayContainUserData),
            rule("/var/log", String(localized: "System logs"), String(localized: "Linux services"), String(localized: "Diagnostic and audit history may be lost; active services may still hold log files open."), .systemManaged),
            rule("/var/cache/apt", String(localized: "Package manager cache"), "APT", String(localized: "Downloaded installation packages may need to be downloaded again.")),
            rule("/var/lib/snapd", String(localized: "Snap application storage"), "snapd", String(localized: "Installed application revisions and service-managed data may be disrupted."), .systemManaged),
            rule("~/.docker", String(localized: "Docker user settings"), "Docker", String(localized: "Connection settings, credentials or other user configuration may be lost."), .mayContainUserData),
        ]
    }()

    private static func catalogEntry(named name: String) -> KnownPathEntry {
        let isArchive = name == String(localized: "Xcode Archives")
        let isTrash = name == String(localized: "Trash")
        let isSupport = name == String(localized: "Xcode iOS DeviceSupport")
        let isLogs = name == String(localized: "User Logs")
        let explanation: String
        let note: String
        let impact: DeletionImpact
        if isArchive {
            explanation = String(localized: "Archived builds and distribution records created by Xcode.")
            note = String(localized: "Past build archives and distribution records would be lost; rebuilding may not reproduce the exact archived app.")
            impact = .mayContainUserData
        } else if isTrash {
            explanation = String(localized: "Files moved to the Trash and still awaiting permanent disposal.")
            note = String(localized: "These files would lose this remaining local restore route.")
            impact = .mayContainUserData
        } else if isLogs {
            explanation = String(localized: "Application and user-session diagnostic logs.")
            note = String(localized: "Past diagnostic history would be lost; applications may create new logs later.")
            impact = .mayContainUserData
        } else if isSupport {
            explanation = String(localized: "Support data Xcode uses with physical Apple devices.")
            note = String(localized: "Xcode may need to download or recreate device-support data before debugging again.")
            impact = .usuallyRecreated
        } else {
            explanation = String(localized: "Cached downloads, packages or generated working data for \(name).")
            note = String(localized: "The associated tool commonly rebuilds or downloads this data again. Offline availability or startup speed may be affected; the path does not prove every file is disposable.")
            impact = .usuallyRecreated
        }
        return KnownPathEntry(name: name, explanation: explanation, creator: name,
                              regenerates: impact == .usuallyRecreated, deletionNote: note, impact: impact)
    }
}
