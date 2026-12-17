import Foundation
import Observation

protocol ItemGuessing: Sendable {
    func guess(_ metadata: ItemMetadata) async -> ItemGuess?
}
struct UnavailableItemGuesser: ItemGuessing {
    func guess(_ metadata: ItemMetadata) async -> ItemGuess? { nil }
}

/// Resolves promptly on timeout or popover cancellation, even if a provider ignores cancellation.
private final class BoundedItemGuess: Sendable {
    private struct State {
        var finished = false
        var continuation: CheckedContinuation<ItemGuess?, Never>?
        var worker: Task<Void, Never>?
        var timer: Task<Void, Never>?
    }
    private let state = Mutex(State())

    func run(timeout: Duration, operation: @escaping @Sendable () async -> ItemGuess?) async -> ItemGuess? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.withLock { value in
                    guard !value.finished else { continuation.resume(returning: nil); return }
                    value.continuation = continuation
                    value.worker = Task { self.resolve(await operation()) }
                    value.timer = Task {
                        do { try await Task.sleep(for: timeout) } catch { return }
                        self.resolve(nil)
                    }
                }
            }
        } onCancel: { self.resolve(nil) }
    }
    private func resolve(_ answer: ItemGuess?) {
        let completion = state.withLock { value -> (CheckedContinuation<ItemGuess?, Never>?, Task<Void, Never>?, Task<Void, Never>?) in
            guard !value.finished else { return (nil, nil, nil) }
            value.finished = true
            let tasks = (value.continuation, value.worker, value.timer)
            value.continuation = nil; value.worker = nil; value.timer = nil
            return tasks
        }
        completion.0?.resume(returning: answer)
        completion.1?.cancel(); completion.2?.cancel()
    }
}

@MainActor
@Observable
final class ItemExplainer {
    private let guesser: any ItemGuessing
    private let timeout: Duration
    private var cache: [String: ItemExplanation] = [:]
    private var order: [String] = []

    init(guesser: any ItemGuessing = ModelGuesserFactory.make(), timeout: Duration = .seconds(10)) {
        self.guesser = guesser; self.timeout = timeout
    }

    func explain(_ metadata: ItemMetadata) async -> ItemExplanation {
        guard !Task.isCancelled else { return .unknown }
        if let cached = cache[metadata.cacheKey] { return cached }
        if let entry = Self.recognized(metadata) {
            let answer = ItemExplanation(whatItIs: entry.explanation, creator: entry.creator,
                deletionNote: entry.deletionNote, impact: entry.impact, confidence: .known,
                matchedByName: entry.matchedByName)
            remember(answer, for: metadata.cacheKey)
            return answer
        }
        let guesser = self.guesser
        let guess = await BoundedItemGuess().run(timeout: timeout) { await guesser.guess(metadata) }
        guard !Task.isCancelled, let guess, Self.acceptable(guess) else { return .unknown }
        let answer = ItemExplanation(whatItIs: guess.whatItIs, creator: guess.likelyCreator,
            deletionNote: ItemExplanation.unknown.deletionNote, impact: .unknown, confidence: .guess)
        remember(answer, for: metadata.cacheKey)
        return answer
    }

    private static func recognized(_ metadata: ItemMetadata) -> KnownPathEntry? {
        let path = metadata.item.path
        if let entry = KnownPathMatcher.match(path: path, context: metadata.context) { return entry }
        guard let guide = FolderGuide(context: metadata.context) else { return nil }
        return guide.entry(at: path, isDirectory: metadata.item.kind == "directory", contents: metadata.contents)
            ?? guide.inherited(at: path)
    }

    private func remember(_ answer: ItemExplanation, for key: String) {
        if cache[key] == nil { order.append(key) }
        cache[key] = answer
        if order.count > 512 { cache[order.removeFirst()] = nil }
    }

    static func acceptable(_ guess: ItemGuess) -> Bool {
        let text = guess.whatItIs + " " + guess.likelyCreator
        guard !guess.whatItIs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !guess.likelyCreator.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              guess.whatItIs.count <= 240, guess.likelyCreator.count <= 100,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.decimalDigits.contains($0) }) else { return false }
        let lower = text.lowercased()
        let prohibited = ["safe", "delete", "remove", "clean up", "cleanup", "free up", "last opened",
                          "last used", "unused", "not used", "hasn't", "has not", "modified", "updated", "yesterday", "today",
                          "months ago", "years ago", "days ago", "photo of", "picture of", "image of", "depicts"]
        return !prohibited.contains(where: lower.contains)
    }
}
