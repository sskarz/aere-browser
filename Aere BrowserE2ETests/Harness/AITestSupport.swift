@testable import Aere_Browser
import AppKit
import Foundation
import FoundationModels
import XCTest

/// (M16a) Helpers for tests of the on-device AI layer. The session's `AIService` runs `FakeAIEngine`; nothing here
/// ever reaches the real model (see `RealAIE2ETests` for the opt-in one).
extension AereE2ETestCase {
    var ai: AIService { AereAppController.shared.aiService }
    var fakeAI: FakeAIEngine { ai.fake! }
    var simulatedPower: SimulatedAIPowerSource { ai.power as! SimulatedAIPowerSource }

    /// Switches "Use on-device AI" on (and optionally a feature on / off) in this session's settings.
    func enableAI(_ on: Bool = true, features: [AIFeature: Bool] = [:]) {
        AereSettings.shared.setAIEnabled(on)
        for (feature, value) in features { AereSettings.shared.setAIFeature(feature, value) }
    }

    /// A request with one untrusted block.
    func aiRequest(_ task: AITask = .summary, feature: AIFeature = .summarise, priority: AIPriority = .userVisible,
                   text: String = "A short made-up page about gardens.", incognito: Bool = false, language: String? = nil,
                   deadline: Date? = nil, kind: AIWorkKind? = nil) -> AIRequest {
        AIRequest(feature: feature, task: task,
                  prompt: AIPrompt("Summarise the page.", untrusted: [AIUntrustedBlock(label: "page", text: text)]),
                  priority: priority, kind: kind, isIncognito: incognito, language: language, deadline: deadline)
    }

    /// The failure a request ends with, or nil when it succeeded.
    func aiFailure(_ operation: () async throws -> Void) async -> AIFailure? {
        do {
            try await operation()
            return nil
        } catch let failure as AIFailure {
            return failure
        } catch is CancellationError {
            return .cancelled
        } catch {
            XCTFail("Unexpected error type \(type(of: error))")
            return .failed("other")
        }
    }
}
