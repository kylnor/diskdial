import Foundation

enum ReclaimTier: String, Sendable, CaseIterable {
    case regeneratesAutomatically
    case reviewFirst

    var title: String {
        switch self {
        case .regeneratesAutomatically: String(localized: "Regenerates automatically")
        case .reviewFirst: String(localized: "Review first")
        }
    }
}

struct QuickReclaimItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let size: Int64
    let isDirectory: Bool
    let tier: ReclaimTier
    let category: String
    let deletionNote: String
}

struct QuickReclaimReport: Equatable, Sendable {
    let items: [QuickReclaimItem]

    static let empty = QuickReclaimReport(items: [])

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.size }
    }

    var regeneratesItems: [QuickReclaimItem] {
        items.filter { $0.tier == .regeneratesAutomatically }
    }

    var reviewItems: [QuickReclaimItem] {
        items.filter { $0.tier == .reviewFirst }
    }

    var regeneratesBytes: Int64 {
        regeneratesItems.reduce(0) { $0 + $1.size }
    }

    var reviewBytes: Int64 {
        reviewItems.reduce(0) { $0 + $1.size }
    }

    struct Headline: Equatable, Sendable {
        let title: String
        let bytes: Int64
        let count: Int
        let reviewCount: Int
    }

    /// What the closed drawer promises. Only items that come back by themselves count as safe to clear.
    var headline: Headline {
        let safe = regeneratesItems
        let review = reviewItems
        guard !safe.isEmpty else {
            return Headline(title: ReclaimTier.reviewFirst.title, bytes: reviewBytes, count: review.count, reviewCount: 0)
        }
        return Headline(
            title: String(localized: "Safe to clear"), bytes: regeneratesBytes,
            count: safe.count, reviewCount: review.count
        )
    }
}

/// Pure, metadata-only quick-reclaim detector operating strictly on an in-memory FileTree.
/// Never reads file contents, never touches the filesystem, and never deletes anything.
enum QuickReclaimScanner {
    static let defaultMinimumBytes: Int64 = 1_048_576 // 1 MB

    private static let excludedFromQuickReclaimSuffixes: [String] = [
        "/library/mail",
        "/library/containers/com.apple.mail",
        "/library/application support/mobilesync/backup",
    ]

    /// Projects where a `build` folder is usually output. People also keep hand-written scripts in one,
    /// so it is always offered for review first.
    private static let buildManifests: Set<String> = [
        "package.swift", "build.gradle", "build.gradle.kts",
        "cmakelists.txt", "makefile", "pyproject.toml", "setup.py", "meson.build",
    ]

    /// Folders recognized by name alone, with the project files one of which must sit beside them.
    /// Without that proof the folder may be part of installed software that nothing rebuilds.
    private struct ProjectRule: Sendable {
        let evidence: Set<String>
        var tier: ReclaimTier = .regeneratesAutomatically
    }

    private static let pythonEvidence: Set<String> = [
        "pyproject.toml", "requirements.txt", "setup.py", "setup.cfg", "pipfile", "uv.lock", "poetry.lock",
    ]

    private static let projectRules: [String: ProjectRule] = [
        "node_modules": ProjectRule(evidence: ["package.json"]),
        ".next": ProjectRule(evidence: ["package.json"]),
        ".build": ProjectRule(evidence: ["package.swift"]),
        "pods": ProjectRule(evidence: ["podfile"]),
        ".gradle": ProjectRule(evidence: [
            "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "gradlew",
        ]),
        "target": ProjectRule(evidence: ["cargo.toml"]),
        "venv": ProjectRule(evidence: pythonEvidence, tier: .reviewFirst),
        ".venv": ProjectRule(evidence: pythonEvidence, tier: .reviewFirst),
    ]

    static func scan(
        tree: FileTree,
        home: String = UserHome.path,
        minItemBytes: Int64 = defaultMinimumBytes
    ) -> QuickReclaimReport {
        let normalizedHome = normalize(home)
        let cachesRoot = normalizedHome + "/library/caches"
        let gradleHomeRoot = normalizedHome + "/.gradle"
        let downloadsRoot = normalizedHome + "/downloads"
        let baseContext = PathContext(platform: .macOS, home: home, isRemote: false, caseSensitive: false)
        let knownLocations = KnownLocations(context: baseContext)

        var found: [QuickReclaimItem] = []
        var stack: [FileTree.NodeID] = tree.children(of: FileTree.rootID)

        while let nodeID = stack.popLast(), !Task.isCancelled {
            let kind = tree.observedKind(of: nodeID)
            guard kind == .directory || kind == .regularFile else { continue }
            let size = tree.size(of: nodeID)
            guard size >= minItemBytes else { continue }

            let fullPath = tree.path(of: nodeID)
            guard !ProtectedPaths.isProtected(fullPath) else {
                // Protected container (e.g. /Users or ~/Library): descend to check safe sub-locations inside.
                if kind == .directory {
                    stack.append(contentsOf: tree.children(of: nodeID))
                }
                continue
            }

            let lowerPath = normalize(fullPath)
            if excludedFromQuickReclaimSuffixes.contains(where: { lowerPath == normalizedHome + $0 || lowerPath.hasPrefix(normalizedHome + $0 + "/") }) {
                continue
            }

            // Descend into ~/Library/Caches and ~/.gradle so individual caches appear selectively
            // without ever offering ~/.gradle user configuration (gradle.properties, init.d).
            if (lowerPath == cachesRoot || lowerPath == gradleHomeRoot) && kind == .directory {
                stack.append(contentsOf: tree.children(of: nodeID))
                continue
            }
            if lowerPath.hasPrefix(gradleHomeRoot + "/") && lowerPath != gradleHomeRoot + "/caches" {
                continue
            }

            let name = tree.name(of: nodeID)

            // 1. Check .dmg / .pkg installers directly inside ~/Downloads.
            if kind == .regularFile,
               isDirectChild(lowerPath, of: downloadsRoot),
               isInstallerFile(name) {
                found.append(QuickReclaimItem(
                    name: name,
                    path: fullPath,
                    size: size,
                    isDirectory: false,
                    tier: .reviewFirst,
                    category: String(localized: "Downloaded installer"),
                    deletionNote: String(localized: "Installer disk image or package in Downloads. Once the app is installed, this installer can usually be trashed.")
                ))
                continue
            }

            // 2. Check deterministic KnownPathMatcher rules (with observed sibling project markers).
            let lowerName = name.lowercased()
            if kind == .directory, needsSiblings(lowerName) {
                var context = baseContext
                let siblingNames = siblingFileNames(of: nodeID, in: tree)
                if siblingNames.contains("cargo.toml") {
                    context.projectMarkers.insert("Cargo.toml")
                }

                // Recognize `build` directory when a sibling build manifest exists.
                if lowerName == "build",
                   isProjectLocation(lowerPath, normalizedHome: normalizedHome),
                   hasBuildManifest(siblings: siblingNames) {
                    found.append(QuickReclaimItem(
                        name: name,
                        path: fullPath,
                        size: size,
                        isDirectory: true,
                        tier: .reviewFirst,
                        category: String(localized: "Build output"),
                        deletionNote: String(localized: "This data is commonly recreated by the tool, but local edits, environment setup or configuration stored here may be lost.")
                    ))
                    continue
                }

                if let verdict = projectFolderVerdict(
                    name: lowerName, lowerPath: lowerPath,
                    siblings: siblingNames, normalizedHome: normalizedHome
                ) {
                    if case .offer(let tier) = verdict,
                       let match = KnownPathMatcher.match(path: fullPath, context: context) {
                        found.append(QuickReclaimItem(
                            name: name,
                            path: fullPath,
                            size: size,
                            isDirectory: true,
                            tier: tier,
                            category: match.name,
                            deletionNote: match.deletionNote
                        ))
                    }
                    // Offered whole or left alone whole. Nothing inside is judged on its own.
                    continue
                }
            }

            if let match = knownLocations.entry(at: fullPath) {
                if let tier = tier(for: match, lowerPath: lowerPath, normalizedHome: normalizedHome) {
                    found.append(QuickReclaimItem(
                        name: name,
                        path: fullPath,
                        size: size,
                        isDirectory: kind == .directory,
                        tier: tier,
                        category: match.name,
                        deletionNote: match.deletionNote
                    ))
                    // Stop descending into matched root to prevent double-counting nested items.
                    continue
                }
            }

            if kind == .directory {
                stack.append(contentsOf: tree.children(of: nodeID))
            }
        }

        // Sort largest first within each tier (regenerates first, then review first).
        let sorted = found.sorted { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier == .regeneratesAutomatically
            }
            if lhs.size != rhs.size {
                return lhs.size > rhs.size
            }
            return lhs.path < rhs.path
        }

        return QuickReclaimReport(items: sorted)
    }

    /// Reading what sits beside a folder is slow in large ones, so only names that need it ask.
    private static func needsSiblings(_ lowerName: String) -> Bool {
        lowerName == "build" || lowerName == "__pycache__" || projectRules[lowerName] != nil
    }

    private enum ProjectFolderVerdict {
        case offer(ReclaimTier)
        case leaveAlone
    }

    /// Nil when the name is not a tool's project folder.
    private static func projectFolderVerdict(
        name: String, lowerPath: String, siblings: Set<String>, normalizedHome: String
    ) -> ProjectFolderVerdict? {
        if name == "__pycache__" {
            let hasSource = siblings.contains { $0.hasSuffix(".py") }
            return hasSource && isProjectLocation(lowerPath, normalizedHome: normalizedHome)
                ? .offer(.regeneratesAutomatically) : .leaveAlone
        }
        guard let rule = projectRules[name] else { return nil }
        guard !siblings.isDisjoint(with: rule.evidence) else {
            // "target" is an ordinary word. Keep looking inside one that is not Cargo's.
            return name == "target" ? nil : .leaveAlone
        }
        return isProjectLocation(lowerPath, normalizedHome: normalizedHome) ? .offer(rule.tier) : .leaveAlone
    }

    /// Where people keep projects: in their home folder or on another disk, outside Library,
    /// hidden folders (installed tools live there) and app bundles.
    private static func isProjectLocation(_ lowerPath: String, normalizedHome: String) -> Bool {
        guard !KnownPathMatcher.isInsideInstalledSoftware(lowerPath) else { return false }
        let relative: Substring
        if lowerPath.hasPrefix(normalizedHome + "/") {
            relative = lowerPath.dropFirst(normalizedHome.count)
            guard !relative.hasPrefix("/library/") else { return false }
        } else if lowerPath.hasPrefix("/volumes/") {
            relative = lowerPath[...]
            guard !relative.contains("/library/") else { return false }
        } else {
            return false
        }
        return !relative.split(separator: "/").dropLast().contains { $0.hasPrefix(".") }
    }

    private static func tier(
        for entry: KnownPathEntry,
        lowerPath: String,
        normalizedHome: String
    ) -> ReclaimTier? {
        switch entry.impact {
        case .usuallyRecreated:
            return .regeneratesAutomatically
        case .mayContainUserData:
            // Only surface reviewable developer/cache/trash items (not Mail or iOS backups).
            let reviewablePrefixes = [
                normalizedHome + "/library/developer/xcode/archives",
                normalizedHome + "/library/developer/coresimulator",
                normalizedHome + "/library/containers/com.docker.docker",
                normalizedHome + "/library/logs",
                normalizedHome + "/.trash",
            ]
            if reviewablePrefixes.contains(where: { lowerPath == $0 || lowerPath.hasPrefix($0 + "/") }) {
                return .reviewFirst
            }
            return nil
        case .systemManaged:
            if lowerPath == "/library/developer/coresimulator" {
                return .reviewFirst
            }
            return nil
        case .installedSoftware, .unknown:
            return nil
        }
    }

    /// Names beside the node. Folders are left out, except Xcode's, which are folders themselves.
    private static func siblingFileNames(of nodeID: FileTree.NodeID, in tree: FileTree) -> Set<String> {
        let parent = tree.parent(of: nodeID)
        guard parent != FileTree.noNode else { return [] }
        var names = Set<String>()
        for sibling in tree.children(of: parent) where sibling != nodeID {
            let name = tree.name(of: sibling).lowercased()
            if tree.observedKind(of: sibling) != .directory || isXcodeContainer(name) { names.insert(name) }
        }
        return names
    }

    private static func hasBuildManifest(siblings: Set<String>) -> Bool {
        !siblings.isDisjoint(with: buildManifests) || siblings.contains(where: isXcodeContainer)
    }

    private static func isXcodeContainer(_ lowerName: String) -> Bool {
        lowerName.hasSuffix(".xcodeproj") || lowerName.hasSuffix(".xcworkspace")
    }

    private static func isDirectChild(_ lowerPath: String, of lowerParent: String) -> Bool {
        let prefix = lowerParent + "/"
        guard lowerPath.hasPrefix(prefix) else { return false }
        let remainder = lowerPath.dropFirst(prefix.count)
        return !remainder.isEmpty && !remainder.contains("/")
    }

    private static func isInstallerFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".dmg") || lower.hasSuffix(".pkg")
    }

    private static func normalize(_ path: String) -> String {
        var result = path.lowercased()
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
