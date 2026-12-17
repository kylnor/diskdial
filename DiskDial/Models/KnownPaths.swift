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
    case usuallyRecreated, mayContainUserData, systemManaged, unknown
    var label: String {
        switch self {
        case .usuallyRecreated: String(localized: "Usually recreated")
        case .mayContainUserData: String(localized: "May contain user data")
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
        guard let normalized = normalized(path, context: context) else { return nil }
        var candidates: [(String, KnownPathEntry)] = []
        func add(_ root: String, _ entry: KnownPathEntry) {
            guard let root = self.normalized(root, context: context),
                  normalized == root || normalized.hasPrefix(root + "/") else { return }
            candidates.append((root, entry))
        }
        func entry(_ name: String, _ explanation: String, _ creator: String,
                   _ consequence: String, _ impact: DeletionImpact = .usuallyRecreated) -> KnownPathEntry {
            KnownPathEntry(name: name, explanation: explanation, creator: creator,
                           regenerates: impact == .usuallyRecreated, deletionNote: consequence, impact: impact)
        }
        if context.platform == .macOS {
            for location in CleanableCacheCatalog.locations {
                var root = location.path
                if root.hasPrefix(UserHome.path + "/") {
                    guard let home = context.home else { continue }
                    root = home + root.dropFirst(UserHome.path.count)
                }
                add(root, catalogEntry(named: location.name))
            }
            add("~/Library/Developer/CoreSimulator", entry(String(localized: "Simulator data"), String(localized: "Virtual Apple devices, installed apps and simulator data."), "Xcode / Simulator", String(localized: "Simulated device state and app data may be lost; downloaded runtimes may need to be fetched again."), .mayContainUserData))
            add("/Library/Developer/CoreSimulator", entry(String(localized: "Simulator runtimes"), String(localized: "Shared runtime images used by Apple device simulators."), "Xcode / Simulator", String(localized: "Installed simulator runtimes may become unavailable until installed again."), .systemManaged))
            add("~/Library/Application Support/MobileSync/Backup", entry(String(localized: "Device backups"), String(localized: "Local backups of iPhone or iPad data."), "Finder / Apple device services", String(localized: "The stored backup and its restore history would be lost. It is not recreated from the original device's past state."), .mayContainUserData))
            add("~/Library/Mail", entry("Mail", String(localized: "Mail messages, attachments and local mailbox data."), "Apple Mail", String(localized: "Locally stored messages and attachments may be lost, and Mail may need to rebuild its indexes."), .mayContainUserData))
            add("~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", entry(String(localized: "Mail downloads"), String(localized: "Working copies of attachments opened from Mail."), "Apple Mail", String(localized: "Original attachments may remain in their messages, but changes made only to these copies may be lost."), .mayContainUserData))
            add("~/Library/Containers/com.docker.docker", entry("Docker Desktop", String(localized: "Docker's local storage, including its virtual disk."), "Docker Desktop", String(localized: "Container images, containers and volumes can include application or database data. Their loss may not be recoverable without backups."), .mayContainUserData))
            let cacheRoot = self.normalized("~/Library/Caches", context: context)
            if let cacheRoot, normalized == cacheRoot || normalized.hasPrefix(cacheRoot + "/") {
                let creator = String(normalized.dropFirst(min(normalized.count, cacheRoot.count + 1)).split(separator: "/").first ?? "")
                add("~/Library/Caches", entry(String(localized: "Application caches"), String(localized: "Working cache data stored by applications."), creator.isEmpty ? String(localized: "Applications") : creator, String(localized: "Applications commonly rebuild caches, which can require downloads or temporarily slower startup. A path alone cannot confirm every file's purpose.")))
            }
        } else if context.platform == .linux {
            let definitions: [(String, String, String, String, DeletionImpact)] = [
                ("~/.cache", "Application caches", "Applications", "Applications commonly rebuild this working data. Offline downloads or application-specific state may also be present.", .usuallyRecreated),
                ("~/.cache/pip", "Python package cache", "pip", "Packages may need to be downloaded again when installing dependencies.", .usuallyRecreated),
                ("~/.npm", "npm working data", "npm", "Cached packages may need downloading again; working records and logs may also be lost.", .usuallyRecreated),
                ("~/.cargo/registry", "Rust package registry", "Cargo", "Downloaded Rust packages and registry indexes may need fetching again.", .usuallyRecreated),
                ("~/.local/share/Trash", "Trash", "Desktop file manager", "Files awaiting disposal would lose this remaining local restore route.", .mayContainUserData),
                ("/var/lib/docker", "Docker storage", "Docker", "Container volumes may hold databases and other unique application data; images and containers may also be lost.", .mayContainUserData),
                ("/var/log", "System logs", "Linux services", "Diagnostic and audit history may be lost; active services may still hold log files open.", .systemManaged),
                ("/var/cache/apt", "Package manager cache", "APT", "Downloaded installation packages may need to be downloaded again.", .usuallyRecreated),
                ("/var/lib/snapd", "Snap application storage", "snapd", "Installed application revisions and service-managed data may be disrupted.", .systemManaged),
                ("~/.docker", "Docker user settings", "Docker tools", "Connection settings, credentials or other user configuration may be lost.", .mayContainUserData)
            ]
            for rule in definitions {
                add(rule.0, entry(rule.1, rule.1 + ".", rule.2, rule.3, rule.4))
            }
        }
        if let best = candidates.max(by: { $0.0.count < $1.0.count }) { return best.1 }

        // A copy that ships inside an app or a system-wide install is part of that software. Nothing rebuilds it.
        guard !isInsideInstalledSoftware(normalized) else { return nil }

        // Only exact, distinctive tool directory names; generic cache/tmp/dist names do not qualify.
        let tools: [String: (String, String)] = [
            "node_modules": ("Node.js dependencies", "Node.js package managers"),
            ".build": ("Swift build output", "Swift Package Manager"),
            "__pycache__": ("Python bytecode cache", "Python"),
            ".venv": ("Python environment", "Python environment tools"),
            "venv": ("Python environment", "Python environment tools"),
            ".next": ("Next.js build output", "Next.js"),
            ".gradle": ("Gradle working data", "Gradle"),
            "Pods": ("CocoaPods dependencies", "CocoaPods")
        ]
        for component in normalized.split(separator: "/").reversed() {
            let name = String(component)
            let tool = tools.first { context.caseSensitive ? $0.key == name : $0.key.lowercased() == name.lowercased() }?.value
                ?? (name == "target" && context.projectMarkers.contains("Cargo.toml") ? ("Rust build output", "Cargo") : nil)
            if let tool {
                var result = entry(tool.0, String(localized: "Looks like a tool-generated folder, recognized by its name."), tool.1,
                                   String(localized: "This data is commonly recreated by the tool, but local edits, environment setup or configuration stored here may be lost."))
                result.matchedByName = true
                return result
            }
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
