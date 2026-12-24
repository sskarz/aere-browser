//
//  AppleFoundationEngine.swift
//  Aere Browser
//
//  (M16a) Apple's on-device language model (FoundationModels), the app's only real backend.
//    • ON-DEVICE ONLY: `SystemLanguageModel` alone. Never Apple's server-side model, never the command-line tool,
//      never a plug-in or network model (`tools/ai-guard.sh` fails the build if those names appear under
//      `Aere Browser/`).
//    • One fresh `LanguageModelSession` per request (no transcript is shared between pages or tabs).
//    • Greedy sampling by default; `maximumResponseTokens` from the task.
//    • Untrusted data is rendered by `AIPrompt.rendered` (delimited, escaped, the task last); the task's
//      instructions carry `AIPrompt.dataWarning`.
//    • Both Apple error families map to `AIFailure`: macOS 26 `LanguageModelSession.GenerationError` and macOS 27
//      `LanguageModelError`, `SystemLanguageModel.Error`, `LanguageModelSession.Error` (behind `#available`).
//  Never constructed under the XCTest host or `--ui-testing` unless the opt-in real-model test asks for it
//  (`AERE_REAL_AI=1` and `--ai-engine=apple`).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Foundation
import FoundationModels
import Observation
import os

nonisolated final class AppleFoundationEngine: AIEngine, @unchecked Sendable {
    private let models = OSAllocatedUnfairLock(initialState: [String: SystemLanguageModel]())

    init() {}

    // MARK: Availability

    var availability: AIAvailability { Self.map(SystemLanguageModel.default.availability) }

    static func map(_ availability: SystemLanguageModel.Availability) -> AIAvailability {
        switch availability {
        case .available: .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: .unavailable(.deviceNotEligible)
            case .appleIntelligenceNotEnabled: .unavailable(.appleIntelligenceOff)
            case .modelNotReady: .unavailable(.modelNotReady)
            @unknown default: .unavailable(.modelNotReady)
            }
        @unknown default: .unavailable(.modelNotReady)
        }
    }

    /// `SystemLanguageModel` is `Observable`: re-armed tracking, no timers.
    func availabilityUpdates() -> AsyncStream<AIAvailability> {
        AsyncStream { continuation in
            continuation.yield(self.availability)
            let watcher = Watcher(engine: self, continuation: continuation)
            watcher.arm()
            continuation.onTermination = { _ in watcher.stop() }
        }
    }

    private final class Watcher: @unchecked Sendable {
        private let engine: AppleFoundationEngine
        private let continuation: AsyncStream<AIAvailability>.Continuation
        private let stopped = OSAllocatedUnfairLock(initialState: false)

        init(engine: AppleFoundationEngine, continuation: AsyncStream<AIAvailability>.Continuation) {
            self.engine = engine
            self.continuation = continuation
        }

        func stop() { stopped.withLock { $0 = true } }

        func arm() {
            guard !stopped.withLock({ $0 }) else { return }
            withObservationTracking {
                _ = SystemLanguageModel.default.availability
            } onChange: { [self] in
                // `onChange` runs before the new value is visible: read it on the next turn, then watch again.
                Task {
                    await Task.yield()
                    guard !self.stopped.withLock({ $0 }) else { return }
                    self.continuation.yield(self.engine.availability)
                    self.arm()
                }
            }
        }
    }

    // MARK: Model facts

    /// (M16b) The opt-in quality tests pack requests as if the window were this small (4,096 tokens, the macOS 26
    /// size) on a Mac whose model has more. Never set outside tests.
    nonisolated(unsafe) static var contextSizeCap: Int?

    var contextSize: Int { min(SystemLanguageModel.default.contextSize, Self.contextSizeCap ?? .max) }

    func supports(language: String) -> Bool {
        let base = language.split(separator: "-").first.map { String($0).lowercased() } ?? language.lowercased()
        return SystemLanguageModel.default.supportedLanguages.contains { $0.languageCode?.identifier.lowercased() == base }
    }

    func tokenCount(of text: String) async -> Int {
        if #available(macOS 26.4, iOS 26.4, *) {
            if let exact = try? await SystemLanguageModel.default.tokenCount(for: text) { return exact }
        }
        return AITokenBudget.estimateTokens(text)
    }

    // MARK: Requests

    private func model(for task: AITask) -> SystemLanguageModel {
        let key = "\(task.useCase)-\(task.permissiveGuardrails)"
        if task.useCase == .general, !task.permissiveGuardrails { return .default }
        return models.withLock { cache in
            if let known = cache[key] { return known }
            let model = SystemLanguageModel(useCase: task.useCase == .general ? .general : .contentTagging,
                                            guardrails: task.permissiveGuardrails ? .permissiveContentTransformations : .default)
            cache[key] = model
            return model
        }
    }

    private func session(for request: AIRequest) -> LanguageModelSession {
        LanguageModelSession(model: model(for: request.task),
                             instructions: request.task.instructions + "\n\n" + AIPrompt.dataWarning)
    }

    private func options(for request: AIRequest) -> GenerationOptions {
        switch request.task.sampling {
        case .greedy: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: request.effectiveMaxTokens)
        case .varied: GenerationOptions(temperature: 0.7, maximumResponseTokens: request.effectiveMaxTokens)
        }
    }

    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let session = self.session(for: request)
                    let responses = session.streamResponse(to: request.prompt.rendered, options: self.options(for: request))
                    for try await snapshot in responses { continuation.yield(snapshot.content) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.failure(from: error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func generate(_ request: AIRequest, schema: GenerationSchema) async throws -> GeneratedContent {
        do {
            let session = session(for: request)
            let response = try await session.respond(to: request.prompt.rendered, schema: schema,
                                                     includeSchemaInPrompt: true, options: options(for: request))
            return response.content
        } catch {
            throw Self.failure(from: error)
        }
    }

    // MARK: Errors

    /// Both Apple error families, as `AIFailure`. Only error TYPES and cases are kept, never their messages (which
    /// can quote the prompt).
    static func failure(from error: Error) -> AIFailure {
        if let failure = error as? AIFailure { return failure }
        if error is CancellationError { return .cancelled }
        if #available(macOS 27.0, iOS 27.0, *) {
            if let error = error as? LanguageModelError {
                switch error {
                case .contextSizeExceeded: return .tooLong
                case .rateLimited(let info): return .busy(retryAfter: info.resetDate)
                case .guardrailViolation: return .blockedBySafety
                case .refusal: return .refused
                case .unsupportedLanguageOrLocale(let info): return .unsupportedLanguage(info.languageCode.identifier)
                case .timeout: return .timedOut
                case .unsupportedCapability, .unsupportedGenerationGuide, .unsupportedTranscriptContent:
                    return .failed("unsupported")
                @unknown default: return .failed("LanguageModelError")
                }
            }
            if let error = error as? SystemLanguageModel.Error {
                switch error {
                case .assetsUnavailable: return .unavailable(.modelNotReady)
                @unknown default: return .failed("SystemLanguageModel.Error")
                }
            }
            if let error = error as? LanguageModelSession.Error {
                switch error {
                case .concurrentRequests: return .busy(retryAfter: nil)
                default: return .failed("LanguageModelSession.Error")
                }
            }
        }
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return .tooLong
            case .assetsUnavailable: return .unavailable(.modelNotReady)
            case .guardrailViolation: return .blockedBySafety
            case .unsupportedGuide: return .failed("unsupportedGuide")
            case .unsupportedLanguageOrLocale: return .unsupportedLanguage("")
            case .decodingFailure: return .malformedOutput
            case .rateLimited, .concurrentRequests: return .busy(retryAfter: nil)
            case .refusal: return .refused
            @unknown default: return .failed("GenerationError")
            }
        }
        return .failed(String(describing: type(of: error)))
    }
}
