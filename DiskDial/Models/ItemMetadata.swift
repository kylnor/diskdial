import Foundation

struct ExplainedItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let allocatedSize: Int64
    let kind: String

    init(name: String, path: String, allocatedSize: Int64, kind: String) {
        self.name = name; self.path = path; self.allocatedSize = allocatedSize; self.kind = kind
    }
    init(_ item: FolderItem) {
        self.init(name: item.name, path: item.path, allocatedSize: item.size,
                  kind: item.isDirectory ? "directory" : "file")
    }
}

/// A model request contains metadata values only. No content, file handles or content-loading closures.
struct ItemMetadata: Hashable, Sendable {
    let item: ExplainedItem
    let context: PathContext
    let modificationDate: Date?
    let owningApp: String?
    let revision: UUID
    /// Which of `FolderGuide.markers` the folder holds.
    var contents: Set<String> = []

    var cacheKey: String { "\(revision)|\(context)|\(item.path)|\(item.allocatedSize)|\(modificationDate?.timeIntervalSince1970 ?? 0)" }
}

struct ExplanationSource: Sendable {
    var tree: FileTree?
    var rootPath = ""
    var context = PathContext(platform: .macOS, home: UserHome.path, isRemote: false)
    var host: String?
    var isPartial = true
    var capturedAt = Date()
    var revision = UUID()
}

struct ItemFacts: Sendable {
    var allocatedSize: Int64 = 0
    var regularFiles = 0
    var folders = 0
    var excluded = 0
    var datedFiles = 0
    var formats: [String: Int] = [:]
    var filenameStem: String?
    var matchingNames = 0
    var newestFileChange: Date?
    var itemModificationDate: Date?
    var lastRecordedOpen: Date?
    var checkedOpeningRecords = 0
    var availableOpeningRecords = 0
    var openingQueryIncomplete = false
    var isPartial = true
    var isRemote = false
    var capturedAt = Date()
}

struct ItemGuess: Sendable {
    let whatItIs: String
    let likelyCreator: String
}

struct ItemExplanation: Sendable, Equatable {
    let whatItIs: String
    let creator: String
    let deletionNote: String
    let impact: DeletionImpact
    let confidence: ExplanationConfidence
    var matchedByName = false

    static let unknown = ItemExplanation(whatItIs: String(localized: "Not recognized."),
        creator: String(localized: "Not available"),
        deletionNote: String(localized: "The purpose is uncertain. Removing this item could lose data or affect an application."),
        impact: .unknown, confidence: .unknown)
}
