//
//  AIEngine.swift
//  Aere Browser
//
//  (M16a) The seam between Aere and a language model. Two backends exist: `AppleFoundationEngine` (Apple's on-device
//  model; the app) and `FakeAIEngine` (the XCTest host and `--ui-testing`; never the real model). Nothing else may
//  be added without the owner's say: AI is on-device only (never Apple's server-side model, never the command-line
//  tool, never a network model provider; `tools/ai-guard.sh` fails the build otherwise).
//
//  Features don't talk to an engine; they go through `AIService`, which applies consent, incognito, power rules, the
//  queue and metrics.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Foundation
import FoundationModels

nonisolated protocol AIEngine: AnyObject, Sendable {
    /// What the model can do right now (never the user's Settings switch; the service adds that).
    var availability: AIAvailability { get }
    /// The current availability first, then every change, with no polling. Ends when the engine goes away.
    func availabilityUpdates() -> AsyncStream<AIAvailability>
    /// The model's context window in tokens (4,096 on macOS 26).
    var contextSize: Int { get }
    /// Whether the model supports text in `language` (a BCP 47 code, "fr" or "zh-Hant").
    func supports(language: String) -> Bool
    /// Exact where the system can count (macOS 26.4+), an estimate (`AITokenBudget.estimateTokens`) otherwise.
    func tokenCount(of text: String) async -> Int
    /// Free text as growing snapshots (each is the whole text so far, not a delta). Cancelling the consuming Task
    /// ends the loop WITHOUT throwing: check `Task.isCancelled` after the loop. Failures finish the stream with an
    /// `AIFailure`.
    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error>
    /// Guided output for `schema` (a `@Generable` type's `generationSchema`). Features decode with `T(content)`;
    /// `AIService.generate(_:as:)` does that and maps a decoding error to `.malformedOutput`. Throws `AIFailure`.
    func generate(_ request: AIRequest, schema: GenerationSchema) async throws -> GeneratedContent
}
