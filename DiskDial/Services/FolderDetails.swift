import Foundation

/// What the Details drawer is about: one item, or a group that is not a folder on disk.
struct DetailsSubject: Equatable, Sendable {
    let item: FolderItem
    /// The rows to list when they cannot be read from the scanned folder itself.
    var members: [FolderItem]?

    var isGroup: Bool { members != nil }
}

/// Whether an item can go, in the same words everywhere.
enum DeletionVerdict: Equatable, Sendable {
    case protected
    case impact(DeletionImpact)

    var label: String {
        switch self {
        case .protected: String(localized: "Can't be deleted")
        case .impact(let impact): impact.label
        }
    }
}

struct FolderDetails: Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let item: FolderItem
        /// Nil for a plain file. Its kind says what it is.
        let meaning: String?
        let verdict: DeletionVerdict

        var id: String { item.path }
    }

    var meaning: String?
    /// Whether `meaning` comes from a rule, not only from counting what is inside.
    var isRecognized = true
    var note: String?
    var verdict: DeletionVerdict?
    var rows: [Row] = []
    var smallerItems = 0
}

/// Reads names and sizes from the finished scan. It never opens a file or lists a folder on disk.
struct FolderDetailsBuilder: Sendable {
    private let source: ExplanationSource
    private let locations: KnownLocations
    private let guide: FolderGuide?

    init(source: ExplanationSource, appNames: AppNames = .shared) {
        self.source = source
        locations = KnownLocations(context: source.context)
        guide = FolderGuide(context: source.context, appNames: appNames)
    }

    /// `readsContents` also looks through unrecognized folders to say what they mostly hold, which takes longer.
    @concurrent
    static func build(_ subject: DetailsSubject, source: ExplanationSource, readsContents: Bool) async -> FolderDetails {
        FolderDetailsBuilder(source: source).details(of: subject, readsContents: readsContents)
    }

    func details(of subject: DetailsSubject, readsContents: Bool) -> FolderDetails {
        var budget = readsContents ? Self.contentBudget : 0
        if let members = subject.members {
            var details = FolderDetails()
            if subject.item.path == HiddenSpaceInfo.sentinelPath {
                details.meaning = String(localized: "Caches that apps and macOS rebuild when they need them.")
                details.verdict = .impact(.usuallyRecreated)
            }
            details.rows = members.map { row(for: $0, node: node(at: $0.path), above: nil, budget: &budget) }
            return details
        }

        let item = subject.item
        let node = node(at: item.path)
        let parent = (item.path as NSString).deletingLastPathComponent
        let answer = answer(for: item, node: node, above: locations.entry(at: parent)?.explanation)
        let entry = answer.own ?? answer.fallback
        var details = FolderDetails()
        details.meaning = entry?.explanation ?? (item.isDirectory ? contents(of: node, budget: &budget) : nil)
        details.isRecognized = entry != nil
        details.verdict = verdict(for: item.path, answer: answer)
        details.note = entry?.deletionNote
            ?? (guide?.isPersonal(item.path) == true ? FolderGuide.personalNote : ItemExplanation.unknown.deletionNote)

        guard let tree = source.tree, let node, tree.isDirectory(node) else { return details }
        let children = tree.childrenSortedForDisplay(of: node)
        let shown = children.prefix(DiskAnalyzer.maxVisibleChildren).prefix { tree.size(of: $0) > DiskAnalyzer.minVisibleSize }
        details.smallerItems = children.count - shown.count
        let prefix = item.path.directoryPrefix
        for child in shown {
            if Task.isCancelled { break }
            let childItem = FolderItem(
                name: tree.name(of: child), path: prefix + tree.name(of: child), size: tree.size(of: child),
                isDirectory: tree.isDirectory(child), itemCount: tree.childCount(of: child)
            )
            details.rows.append(row(for: childItem, node: child, above: details.meaning, budget: &budget))
        }
        return details
    }

    // MARK: One item

    private struct Answer {
        /// Says something about this item that the folder around it does not.
        var own: KnownPathEntry?
        /// True of the whole area the item is in.
        var fallback: KnownPathEntry?
    }

    private func answer(for item: FolderItem, node: FileTree.NodeID?, above: String?) -> Answer {
        var context = source.context
        var markers = Set<String>()
        if let tree = source.tree, let node {
            context.projectMarkers = ItemFactsProvider.projectMarkers(of: node, in: tree)
            markers = ItemFactsProvider.folderMarkers(of: node, in: tree)
        }
        let known = KnownPathMatcher.match(path: item.path, context: context, locations: locations)
        if let known, known.explanation != above { return Answer(own: known, fallback: known) }
        let guided = guide?.entry(at: item.path, isDirectory: item.isDirectory, contents: markers)
        return Answer(own: guided?.explanation == above ? nil : guided,
                      fallback: known ?? guided ?? guide?.inherited(at: item.path))
    }

    private func row(for item: FolderItem, node: FileTree.NodeID?, above: String?, budget: inout Int) -> FolderDetails.Row {
        let answer = answer(for: item, node: node, above: above)
        let meaning = answer.own?.explanation ?? (item.isDirectory ? contents(of: node, budget: &budget) : nil)
        return FolderDetails.Row(item: item, meaning: meaning, verdict: verdict(for: item.path, answer: answer))
    }

    private func verdict(for path: String, answer: Answer) -> DeletionVerdict {
        if ProtectedPaths.isProtected(path) { return .protected }
        if let impact = (answer.own ?? answer.fallback)?.impact { return .impact(impact) }
        return .impact(guide?.isPersonal(path) == true ? .mayContainUserData : .unknown)
    }

    private func node(at path: String) -> FileTree.NodeID? {
        guard !path.hasPrefix("::") else { return nil }
        return source.tree?.nodeID(forPath: path, rootPath: source.rootPath)
    }

    // MARK: What a folder mostly holds

    /// How many entries one drawer may look through, so a huge folder cannot keep it waiting.
    private static let contentBudget = 400_000
    private static let folderBudget = 150_000

    private func contents(of node: FileTree.NodeID?, budget: inout Int) -> String? {
        guard let tree = source.tree, let node else { return nil }
        return mainGroup(of: node, in: tree, budget: &budget) ?? String(localized: "\(tree.childCount(of: node)) items")
    }

    private func mainGroup(of node: FileTree.NodeID, in tree: FileTree, budget: inout Int) -> String? {
        guard budget > 0 else { return nil }
        var sizes: [FileGroup: Int64] = [:]
        var remaining = min(budget, Self.folderBudget)
        let allowance = remaining
        defer { budget -= allowance - remaining }
        var stack = [node]
        while let id = stack.popLast() {
            remaining -= 1
            guard remaining > 0, !remaining.isMultiple(of: 4_096) || !Task.isCancelled else { return nil }
            if tree.isDirectory(id) {
                stack.append(contentsOf: tree.children(of: id))
            } else {
                sizes[FileGroup(fileName: tree.name(of: id)), default: 0] += tree.size(of: id)
            }
        }
        guard let main = sizes.max(by: { $0.value < $1.value }),
              Double(main.value) >= 0.6 * Double(max(tree.size(of: node), 1)) else { return nil }
        switch main.key {
        case .images: return String(localized: "Mostly images")
        case .videos: return String(localized: "Mostly videos")
        case .audio: return String(localized: "Mostly audio")
        case .documents: return String(localized: "Mostly documents")
        case .other: return nil
        }
    }
}
