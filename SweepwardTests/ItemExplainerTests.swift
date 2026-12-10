import Foundation
import Testing
@testable import Sweepward

private actor RecordingItemGuesser: ItemGuessing {
    var received: [ItemMetadata] = []
    let answer: ItemGuess?
    init(_ answer: ItemGuess? = nil) { self.answer = answer }
    func guess(_ metadata: ItemMetadata) async -> ItemGuess? { received.append(metadata); return answer }
}
private struct SlowItemGuesser: ItemGuessing {
    func guess(_ metadata: ItemMetadata) async -> ItemGuess? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                continuation.resume(returning: ItemGuess(whatItIs: "Late result", likelyCreator: "Unknown"))
            }
        }
    }
}

@Suite("Read-only item explanations")
@MainActor
struct ItemExplainerTests {
    private func metadata(_ path: String) -> ItemMetadata {
        ItemMetadata(item: ExplainedItem(name: "example", path: path, allocatedSize: 1_024, kind: "file"),
            context: PathContext(platform: .macOS, home: UserHome.path, isRemote: false),
            modificationDate: nil, owningApp: nil, revision: UUID())
    }

    @Test("known paths bypass the model; missing model still supplies deterministic answers")
    func knownWithoutModel() async {
        let fake = RecordingItemGuesser()
        let service = ItemExplainer(guesser: fake)
        let known = await service.explain(metadata(UserHome.path + "/Library/Developer/Xcode/DerivedData"))
        #expect(known.confidence == .known)
        #expect(await fake.received.isEmpty)
        let unknown = await ItemExplainer(guesser: UnavailableItemGuesser()).explain(metadata("/unrecognized/example.tomato"))
        #expect(unknown == .unknown)
    }

    @Test("a model gets metadata but never a temporary file's unique content marker")
    func contentsNeverEnterModel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("sample.bin")
        let marker = "PRIVATE-BYTES-" + UUID().uuidString
        try Data(marker.utf8).write(to: path)
        let fake = RecordingItemGuesser(ItemGuess(whatItIs: "An application data file.", likelyCreator: "Unknown"))
        let input = await ItemFactsProvider.metadata(item: ExplainedItem(name: "sample.bin", path: path.path, allocatedSize: 4096, kind: "file"), source: ExplanationSource())
        let service = ItemExplainer(guesser: fake)
        let answer = await service.explain(input)
        let captured = await fake.received
        #expect(captured.count == 1)
        #expect(!String(reflecting: captured).contains(marker))
        #expect(answer.confidence == .guess)
        #expect(answer.impact == .unknown)
        #expect(answer.deletionNote == ItemExplanation.unknown.deletionNote)
        _ = await service.explain(input)
        #expect(await fake.received.count == 1)
    }

    @Test("unsafe guidance, invented dates/counts and usage claims are discarded")
    func generatedFactsAreRejected() async {
        for prose in ["Safe to remove", "Delete this cache", "Not used in six months", "Last opened yesterday", "Contains 1000 photos", "Files from 2020"] {
            let service = ItemExplainer(guesser: RecordingItemGuesser(ItemGuess(whatItIs: prose, likelyCreator: "Unknown")))
            #expect(await service.explain(metadata("/unknown/example")) == .unknown)
        }
    }

    @Test("timeouts return promptly even when the provider ignores cancellation")
    func boundedTimeout() async {
        let service = ItemExplainer(guesser: SlowItemGuesser(), timeout: .milliseconds(20))
        let start = ContinuousClock.now
        let answer = await service.explain(metadata("/unknown/example"))
        #expect(answer == .unknown)
        #expect(ContinuousClock.now - start < .milliseconds(500))
    }

    @Test("closing a popover cancels a pending explanation promptly")
    func cancellation() async {
        let service = ItemExplainer(guesser: SlowItemGuesser())
        let input = metadata("/unknown/example")
        let task = Task { await service.explain(input) }
        try? await Task.sleep(for: .milliseconds(10))
        task.cancel()
        let start = ContinuousClock.now
        #expect(await task.value == .unknown)
        #expect(ContinuousClock.now - start < .milliseconds(500))
    }
}
