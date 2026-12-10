import Foundation
import Testing
@testable import Sweepward

@Suite("Measured contents and activity")
struct ItemFactsTests {
    private func fixture(count: Int = 1_000) -> (ExplainedItem, ExplanationSource) {
        var tree = FileTree(rootName: "/fixture")
        let photos = tree.addNode(name: "Tomato photos", parent: 0, size: 0, isDirectory: true,
                                  modificationNanoseconds: 1_000_000_000)
        let nested = tree.addNode(name: "nested", parent: photos, size: 0, isDirectory: true)
        for index in 0..<count {
            tree.addNode(name: "tomato-\(index).jpg", parent: nested,
                         size: 140_000_000_000 / Int64(count), isDirectory: false,
                         modificationNanoseconds: Int64(index + 100) * 1_000_000_000)
        }
        tree.rollUpDirectorySizes()
        return (ExplainedItem(name: "Tomato photos", path: "/fixture/Tomato photos", allocatedSize: tree.size(of: photos), kind: "directory"),
                ExplanationSource(tree: tree, rootPath: "/fixture", isPartial: false))
    }

    @Test("nested file activity beats an old folder-entry timestamp; contents come only from the inventory")
    func tomatoInventory() {
        let (item, source) = fixture()
        let result = ItemFactsProvider.aggregate(item: item, source: source)
        #expect(result.facts.allocatedSize == 140_000_000_000)
        #expect(result.facts.regularFiles == 1_000)
        #expect(result.facts.formats[String(localized: "image files")] == 1_000)
        #expect(result.facts.filenameStem == "tomato")
        #expect(result.facts.matchingNames == 1_000)
        #expect(result.facts.newestFileChange == Date(timeIntervalSince1970: 1_099))
        #expect(result.facts.itemModificationDate == Date(timeIntervalSince1970: 1))
        #expect(result.facts.datedFiles == 1_000)
        #expect(!result.facts.isPartial)
    }

    @Test("partial opening records remain qualified; missing records do not become never-opened dates")
    func openingCoverage() async {
        let (item, source) = fixture()
        let counter = Mutex(0)
        let reader = LocalItemMetadataReader(attributes: { _ in nil }, lastOpened: { _ in
            let index = counter.withLock { n in defer { n += 1 }; return n }
            return index < 742 ? Date(timeIntervalSince1970: 500) : nil
        })
        let facts = await ItemFactsProvider.facts(item: item, source: source, reader: reader)
        #expect(facts.checkedOpeningRecords == 1_000)
        #expect(facts.availableOpeningRecords == 742)
        #expect(facts.lastRecordedOpen == Date(timeIntervalSince1970: 500))
        let absent = await ItemFactsProvider.facts(item: item, source: source,
            reader: LocalItemMetadataReader(attributes: { _ in nil }, lastOpened: { _ in nil }))
        #expect(absent.lastRecordedOpen == nil)
        #expect(absent.availableOpeningRecords == 0)
    }

    @Test("opening lookup has a finite file budget with explicit incomplete coverage")
    func openingBudget() async {
        let (item, source) = fixture(count: ItemFactsProvider.maximumOpeningLookups + 5)
        let facts = await ItemFactsProvider.facts(item: item, source: source,
            reader: LocalItemMetadataReader(attributes: { _ in nil }, lastOpened: { _ in nil }))
        #expect(facts.checkedOpeningRecords == ItemFactsProvider.maximumOpeningLookups)
        #expect(facts.openingQueryIncomplete)
    }

    @Test("remote paths never invoke any local metadata reader or lookup")
    func remoteDoesNoLocalIO() async {
        let (item, local) = fixture(count: 4)
        var source = local
        source.context = PathContext(platform: .linux, home: "/fixture", isRemote: true)
        source.host = "fixture-server"
        let calls = Mutex(0)
        let reader = LocalItemMetadataReader(attributes: { _ in calls.withLock { $0 += 1 }; return nil },
            lastOpened: { _ in calls.withLock { $0 += 1 }; return nil },
            caseSensitive: { _ in calls.withLock { $0 += 1 }; return true },
            appIdentifier: { _ in calls.withLock { $0 += 1 }; return nil })
        let metadata = await ItemFactsProvider.metadata(item: item, source: source, reader: reader)
        _ = KnownPathMatcher.match(path: metadata.item.path, context: metadata.context)
        let facts = await ItemFactsProvider.facts(item: item, source: source, reader: reader)
        #expect(calls.withLock { $0 } == 0)
        #expect(facts.lastRecordedOpen == nil)
        #expect(facts.checkedOpeningRecords == 0)
        #expect(facts.newestFileChange != nil)
    }

    @Test("an opaque file has its own facts; mixed names, missing dates and exclusions remain explicit")
    func opaqueAndIncomplete() {
        var tree = FileTree(rootName: "/fixture")
        tree.addNode(name: "archive.zip", parent: 0, size: 140_000_000_000, isDirectory: false)
        let dir = tree.addNode(name: "mixed", parent: 0, size: 0, isDirectory: true)
        for name in ["alpha.jpg", "beta.jpg", "gamma.jpg", "delta.jpg"] {
            tree.addNode(name: name, parent: dir, size: 2_000, isDirectory: false)
        }
        tree.addNode(name: "remote-volume", parent: dir, size: 0, isDirectory: true, observedKind: .excluded)
        tree.rollUpDirectorySizes()
        let source = ExplanationSource(tree: tree, rootPath: "/fixture", isPartial: false)
        let archive = ExplainedItem(name: "archive.zip", path: "/fixture/archive.zip", allocatedSize: 140_000_000_000, kind: "file")
        #expect(ItemFactsProvider.aggregate(item: archive, source: source).facts.regularFiles == 1)
        let mixed = ExplainedItem(name: "mixed", path: "/fixture/mixed", allocatedSize: 8_000, kind: "directory")
        let result = ItemFactsProvider.aggregate(item: mixed, source: source).facts
        #expect(result.filenameStem == nil)
        #expect(result.datedFiles == 0)
        #expect(result.newestFileChange == nil)
        #expect(result.excluded == 1)
        #expect(result.isPartial)
    }

    @Test("timestamp kind and coverage survive cache serialization, compaction and subtree adoption")
    func metadataRoundTrip() throws {
        var tree = FileTree(rootName: "/fixture")
        let file = tree.addNode(name: "a.jpg", parent: 0, size: 2_000, isDirectory: false, modificationNanoseconds: 1_234_567_890)
        tree.addNode(name: "link", parent: 0, size: 0, isDirectory: false, observedKind: .symlink)
        let restored = try #require(FileTree(serializedData: tree.serializedData()))
        #expect(restored.modificationNanoseconds(of: file) == 1_234_567_890)
        #expect(restored.observedKind(of: 2) == .symlink)
        var adopted = FileTree(rootName: "/new")
        adopted.adoptSubtree(from: restored, otherNode: file, under: 0)
        #expect(adopted.modificationNanoseconds(of: 1) == 1_234_567_890)
        tree.removeChild(named: "link", of: 0)
        let compacted = tree.compactIfFragmented(minimumFraction: 0)
        #expect(compacted)
        #expect(tree.modificationNanoseconds(of: 1) == 1_234_567_890)
    }
}
