import Foundation

struct LocalItemMetadataReader: Sendable {
    var attributes: @Sendable (String) -> FileMetadata? = { FileMetadata.read(atPath: $0, includingLastOpenedDate: false) }
    var lastOpened: @Sendable (String) -> Date? = { FileMetadata.lastOpenedDate(atPath: $0) }
    var caseSensitive: @Sendable (String) -> Bool = {
        (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames ?? true
    }
    var appIdentifier: @Sendable (String) -> String? = { FileMetadata.indexedBundleIdentifier(atPath: $0) }
}

/// Inventory aggregation never enumerates a directory or reads file contents.
enum ItemFactsProvider {
    struct InventoryResult: Sendable {
        var facts: ItemFacts
        var openingPaths: [String]
        var projectMarkers: Set<String>
    }
    static let maximumOpeningLookups = 2_048
    static let openingBudget: TimeInterval = 2

    static func date(nanoseconds: Int64?) -> Date? {
        nanoseconds.map { Date(timeIntervalSince1970: Double($0) / 1_000_000_000) }
    }

    static func aggregate(item: ExplainedItem, source: ExplanationSource,
                          isCancelled: () -> Bool = { false }) -> InventoryResult {
        var facts = ItemFacts()
        facts.allocatedSize = item.allocatedSize; facts.isPartial = source.isPartial
        facts.capturedAt = source.capturedAt; facts.isRemote = source.context.isRemote
        guard let tree = source.tree,
              let node = tree.nodeID(forPath: item.path, rootPath: source.rootPath) else {
            facts.isPartial = true
            return InventoryResult(facts: facts, openingPaths: [], projectMarkers: [])
        }
        facts.itemModificationDate = date(nanoseconds: tree.modificationNanoseconds(of: node))
        var stack = [node]
        var regularNodes: [FileTree.NodeID] = []
        var openingPaths: [String] = []
        var candidate: String?
        var balance = 0
        var visited = 0
        while let id = stack.popLast(), visited < tree.nodeCount {
            if isCancelled() { facts.isPartial = true; break }
            visited += 1
            let kind = tree.observedKind(of: id)
            if kind == .excluded || kind == .symlink || kind == .special {
                facts.excluded += 1; continue
            }
            if tree.isDirectory(id) {
                if id != node { facts.folders += 1 }
                stack.append(contentsOf: tree.children(of: id))
                continue
            }
            facts.regularFiles += 1
            let name = tree.name(of: id)
            facts.formats[FileGroup(fileName: name).label, default: 0] += 1
            if let modified = date(nanoseconds: tree.modificationNanoseconds(of: id)) {
                facts.datedFiles += 1
                facts.newestFileChange = max(facts.newestFileChange ?? modified, modified)
            }
            if !source.context.isRemote, openingPaths.count < maximumOpeningLookups {
                openingPaths.append(source.rootPath.directoryPrefix + tree.relativePath(of: id))
            }
            let stem = filenameStem(name)
            if balance == 0 { candidate = stem; balance = 1 }
            else { balance += candidate == stem ? 1 : -1 }
            regularNodes.append(id)
        }
        if let candidate, facts.regularFiles > 0 {
            let matches = regularNodes.lazy.filter { filenameStem(tree.name(of: $0)) == candidate }.count
            if Double(matches) / Double(facts.regularFiles) >= 0.8 {
                facts.filenameStem = String(candidate.prefix(64)); facts.matchingNames = matches
            }
        }
        facts.isPartial = facts.isPartial || facts.excluded > 0
        return InventoryResult(facts: facts, openingPaths: openingPaths, projectMarkers: projectMarkers(of: node, in: tree))
    }

    @concurrent
    static func metadata(item: ExplainedItem, source: ExplanationSource,
                         reader: LocalItemMetadataReader = LocalItemMetadataReader()) async -> ItemMetadata {
        var context = source.context
        var modified: Date?
        var kind = item.kind
        var owningApp: String?
        var contents = Set<String>()
        if let tree = source.tree, let node = tree.nodeID(forPath: item.path, rootPath: source.rootPath) {
            modified = date(nanoseconds: tree.modificationNanoseconds(of: node))
            if tree.observedKind(of: node) == .symlink { kind = "symlink" }
            context.projectMarkers.formUnion(projectMarkers(of: node, in: tree))
            contents = folderMarkers(of: node, in: tree)
        }
        if !context.isRemote {
            let metadata = reader.attributes(item.path)
            modified = metadata?.modificationDate ?? modified
            context.caseSensitive = reader.caseSensitive(item.path)
            if item.kind == "directory", item.path.hasSuffix(".app") {
                owningApp = reader.appIdentifier(item.path)
            }
        }
        if owningApp == nil {
            let components = item.path.split(separator: "/").map(String.init)
            for parent in ["Containers", "Group Containers", "Caches", "Application Support"] {
                if let index = components.firstIndex(of: parent), components.indices.contains(index + 1) {
                    owningApp = components[index + 1]; break
                }
            }
        }
        let resolved = ExplainedItem(name: item.name, path: item.path, allocatedSize: item.allocatedSize, kind: kind)
        return ItemMetadata(item: resolved, context: context, modificationDate: modified,
                            owningApp: owningApp, revision: source.revision, contents: contents)
    }

    @concurrent
    static func facts(item: ExplainedItem, source: ExplanationSource,
                      reader: LocalItemMetadataReader = LocalItemMetadataReader()) async -> ItemFacts {
        var result = aggregate(item: item, source: source, isCancelled: { Task.isCancelled })
        guard !Task.isCancelled else { return result.facts }
        if !source.context.isRemote {
            if let metadata = reader.attributes(item.path) {
                result.facts.itemModificationDate = metadata.modificationDate
            }
            let deadline = ProcessInfo.processInfo.systemUptime + openingBudget
            for path in result.openingPaths {
                if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline { break }
                result.facts.checkedOpeningRecords += 1
                if let opened = reader.lastOpened(path) {
                    result.facts.availableOpeningRecords += 1
                    result.facts.lastRecordedOpen = max(result.facts.lastRecordedOpen ?? opened, opened)
                }
            }
            result.facts.openingQueryIncomplete = result.facts.checkedOpeningRecords < result.facts.regularFiles
        }
        return result.facts
    }

    private static func filenameStem(_ name: String) -> String? {
        let basename = (name as NSString).deletingPathExtension
        let trailing = CharacterSet.decimalDigits.union(CharacterSet(charactersIn: "-_ .()[]"))
        var scalars = Array(basename.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        while let last = scalars.last, trailing.contains(last) { scalars.removeLast() }
        let stem = String(String.UnicodeScalarView(scalars)).lowercased()
        return stem.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count >= 3 ? stem : nil
    }

    /// "Cargo.toml" when the item is a "target" folder beside one, or sits inside such a folder.
    static func projectMarkers(of node: FileTree.NodeID, in tree: FileTree) -> Set<String> {
        var ancestor = node
        var ancestorCount = 0
        while ancestor != FileTree.noNode && ancestorCount < tree.nodeCount {
            ancestorCount += 1
            let parent = tree.parent(of: ancestor)
            if tree.name(of: ancestor) == "target", parent != FileTree.noNode,
               tree.child(of: parent, named: "Cargo.toml") != nil { return ["Cargo.toml"] }
            ancestor = parent
        }
        return []
    }

    static func folderMarkers(of node: FileTree.NodeID, in tree: FileTree) -> Set<String> {
        guard tree.isDirectory(node) else { return [] }
        return FolderGuide.markers.intersection(tree.children(of: node).lazy.map { tree.name(of: $0) })
    }
}

/// The broad kind of a file, judged by its name alone.
enum FileGroup: CaseIterable, Sendable {
    case images, videos, audio, documents, other

    private static let byExtension: [String: FileGroup] = {
        let names: [(FileGroup, [String])] = [
            (.images, ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "avif", "raw", "cr2", "cr3", "nef", "arw", "dng"]),
            (.videos, ["mov", "mp4", "m4v", "mkv", "avi", "webm"]),
            (.audio, ["mp3", "m4a", "wav", "flac", "aiff", "aac"]),
            (.documents, ["pdf", "doc", "docx", "pages", "txt", "md", "rtf", "xlsx", "numbers", "pptx", "key"]),
        ]
        return Dictionary(uniqueKeysWithValues: names.flatMap { group, names in names.map { ($0, group) } })
    }()

    init(fileName: String) {
        self = Self.byExtension[(fileName as NSString).pathExtension.lowercased()] ?? .other
    }

    var label: String {
        switch self {
        case .images: String(localized: "image files")
        case .videos: String(localized: "video files")
        case .audio: String(localized: "audio files")
        case .documents: String(localized: "documents")
        case .other: String(localized: "other files")
        }
    }
}
