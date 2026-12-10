//
//  FakeAIEngine.swift
//  Aere Browser
//
//  (M16a) The engine under the XCTest host and `--ui-testing`: deterministic, scriptable, and never the real model.
//  Reach it from a test as `AereAppController.shared.aiService.fake`.
//
//  What a test can script:
//    • `availability` (any reason; setting it notifies the service, so `.modelNotReady` can flip to `.available`),
//      `contextSize` (4096 tests the macOS 26 path on a Mac whose model has 8192), `supportedLanguages`
//    • `respond(to:)`: a responder per task id (`.text`, `.json`, `.failure`); the default answers `"Fake <task id>
//      answer."` for free text and `{}` for guided output
//    • `setDelay(_:for:)` / `defaultDelay`: how long a request takes (slow model, cancel and deadline tests);
//      `setPartialSteps(_:for:)`: a stream arrives as N growing snapshots, the delay split between them
//    • `requests`: every request that started, with its task, priority, kind, instructions, trusted task text,
//      untrusted blocks, the rendered prompt and a token estimate; `completedCount` / `cancelledCount`
//  A cancelled request stops at once and, like the real stream, ends without throwing.
//

import Foundation
import FoundationModels
import os

nonisolated final class FakeAIEngine: AIEngine, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        var index: Int
        var taskID: String
        var feature: AIFeature
        var priority: AIPriority
        var kind: AIWorkKind
        var instructions: String
        /// `AIPrompt.trusted`: Aere's task text.
        var trusted: String
        var untrusted: [AIUntrustedBlock]
        /// What the real engine would send as the prompt.
        var rendered: String
        var estimatedInputTokens: Int
        var isGuided: Bool
        var maxResponseTokens: Int
        var language: String?
    }

    enum Output: Sendable {
        case text(String)
        /// For guided requests: parsed with `GeneratedContent(json:)`; invalid JSON becomes `.malformedOutput`.
        case json(String)
        case failure(AIFailure)
    }

    typealias Responder = @Sendable (RecordedRequest) -> Output

    private struct State {
        var availability = AIAvailability.available
        var contextSize = 8192
        var languages: Set<String>?
        var responders: [String: Responder] = [:]
        var delays: [String: Duration] = [:]
        var defaultDelay = Duration.zero
        var steps: [String: Int] = [:]
        var log: [RecordedRequest] = []
        var completed = 0
        var cancelled = 0
        var watchers: [UUID: AsyncStream<AIAvailability>.Continuation] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {}

    // MARK: Scripting

    var availability: AIAvailability {
        get { state.withLock { $0.availability } }
        set {
            let watchers = state.withLock { state -> [AsyncStream<AIAvailability>.Continuation] in
                guard state.availability != newValue else { return [] }
                state.availability = newValue
                return Array(state.watchers.values)
            }
            for watcher in watchers { watcher.yield(newValue) }
        }
    }

    var contextSize: Int {
        get { state.withLock { $0.contextSize } }
        set { state.withLock { $0.contextSize = newValue } }
    }

    /// Languages the fake "supports" (base codes such as "en"); nil = all.
    var supportedLanguages: Set<String>? {
        get { state.withLock { $0.languages } }
        set { state.withLock { $0.languages = newValue } }
    }

    var defaultDelay: Duration {
        get { state.withLock { $0.defaultDelay } }
        set { state.withLock { $0.defaultDelay = newValue } }
    }

    func setDelay(_ delay: Duration, for task: AITask) { state.withLock { $0.delays[task.id] = delay } }
    func setPartialSteps(_ steps: Int, for task: AITask) { state.withLock { $0.steps[task.id] = max(1, steps) } }
    func respond(to task: AITask, _ responder: @escaping Responder) { state.withLock { $0.responders[task.id] = responder } }
    func respond(to task: AITask, with output: Output) { respond(to: task) { _ in output } }

    var requests: [RecordedRequest] { state.withLock { $0.log } }
    var completedCount: Int { state.withLock { $0.completed } }
    var cancelledCount: Int { state.withLock { $0.cancelled } }

    /// Forget scripted behaviour and the log (a test's own reset).
    func reset() {
        let watchers = state.withLock { state -> [AsyncStream<AIAvailability>.Continuation] in
            let kept = Array(state.watchers.values)
            state = State(watchers: state.watchers)
            return kept
        }
        for watcher in watchers { watcher.yield(.available) }
    }

    // MARK: AIEngine

    func availabilityUpdates() -> AsyncStream<AIAvailability> {
        AsyncStream { continuation in
            let id = UUID()
            let current = state.withLock { state -> AIAvailability in
                state.watchers[id] = continuation
                return state.availability
            }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.watchers.removeValue(forKey: id) } }
        }
    }

    func supports(language: String) -> Bool {
        guard let languages = supportedLanguages else { return true }
        let base = language.split(separator: "-").first.map { String($0).lowercased() } ?? language.lowercased()
        return languages.contains(base)
    }

    func tokenCount(of text: String) async -> Int { AITokenBudget.estimateTokens(text) }

    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error> {
        let recorded = record(request, guided: false)
        let (delay, steps, responder) = script(for: request.task)
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                let output = responder?(recorded) ?? Self.defaultOutput(for: recorded, guided: false)
                switch output {
                case .failure(let failure):
                    if await Self.sleep(delay) { self?.finish(cancelled: true); continuation.finish(); return }
                    self?.finish(cancelled: false)
                    continuation.finish(throwing: failure)
                case .text(let text), .json(let text):
                    let words = text.split(separator: " ", omittingEmptySubsequences: false)
                    let count = min(max(1, steps), max(1, words.count))
                    for step in 1...count {
                        if await Self.sleep(delay / count) { self?.finish(cancelled: true); continuation.finish(); return }
                        let end = step == count ? words.count : max(1, words.count * step / count)
                        continuation.yield(words.prefix(end).joined(separator: " "))
                    }
                    self?.finish(cancelled: false)
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func generate(_ request: AIRequest, schema: GenerationSchema) async throws -> GeneratedContent {
        let recorded = record(request, guided: true)
        let (delay, _, responder) = script(for: request.task)
        if await Self.sleep(delay) || Task.isCancelled {
            finish(cancelled: true)
            throw CancellationError()
        }
        let output = responder?(recorded) ?? Self.defaultOutput(for: recorded, guided: true)
        finish(cancelled: false)
        switch output {
        case .failure(let failure): throw failure
        case .json(let json):
            do { return try GeneratedContent(json: json) } catch { throw AIFailure.malformedOutput }
        case .text(let text): return GeneratedContent(text)
        }
    }

    // MARK: Internals

    private func script(for task: AITask) -> (Duration, Int, Responder?) {
        state.withLock { ($0.delays[task.id] ?? $0.defaultDelay, $0.steps[task.id] ?? 1, $0.responders[task.id]) }
    }

    private func record(_ request: AIRequest, guided: Bool) -> RecordedRequest {
        let instructions = request.task.instructions + "\n\n" + AIPrompt.dataWarning
        let rendered = request.prompt.rendered
        return state.withLock { state in
            let entry = RecordedRequest(index: state.log.count, taskID: request.task.id, feature: request.feature,
                                        priority: request.priority, kind: request.kind, instructions: instructions,
                                        trusted: request.prompt.trusted, untrusted: request.prompt.untrusted,
                                        rendered: rendered,
                                        estimatedInputTokens: AITokenBudget.estimateTokens(instructions + rendered),
                                        isGuided: guided, maxResponseTokens: request.effectiveMaxTokens,
                                        language: request.language)
            state.log.append(entry)
            return entry
        }
    }

    private func finish(cancelled: Bool) {
        state.withLock { if cancelled { $0.cancelled += 1 } else { $0.completed += 1 } }
    }

    /// Sleeps `duration` (not at all for zero); true when the task was cancelled meanwhile.
    private static func sleep(_ duration: Duration) async -> Bool {
        if Task.isCancelled { return true }
        guard duration > .zero else { return false }
        do { try await Task.sleep(for: duration) } catch { return true }
        return Task.isCancelled
    }
}
