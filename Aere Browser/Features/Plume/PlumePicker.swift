//
//  PlumePicker.swift
//  Aere Browser
//
//  (Plume step 2, 2026-12-18) When the spoken name doesn't clearly match one item on the page ("press next" with two
//  "Next" links, "log in" on a page whose button says "Sign in", a misheard word), Apple's on-device model picks one
//  from a short numbered list of the page's items, or says none fits. Through `AIService` like every AI feature
//  (consent, the switches, the queue, power rules; never in private windows). The items are page data: they go in a
//  data block, never in the instructions. A guided answer (one number), checked against the list.
//
//  No model (Apple Intelligence off, not ready, busy, too slow) is not an error: the controller falls back to the
//  best word match when it is close enough, else says it couldn't find the item.
//

import Foundation
import FoundationModels

/// The model's whole answer.
@Generable
nonisolated struct PlumePickAnswer {
    @Guide(description: "The number of the page item the person means, or 0 when none of them fits.", .range(0...30))
    var item: Int
}

extension AITask {
    static let plumePick = AITask(id: "plumePick",
        instructions: "You are a helpful assistant inside a web browser, running on the user's Mac. The person said out "
            + "loud which button or link on the page they want to press; the words came from speech recognition and "
            + "may be slightly wrong. Pick the numbered page item they most likely mean, or 0 when none fits.",
        maxResponseTokens: 20)
}

/// What the model picked.
enum PlumePick: Equatable {
    case item(PlumePageItem)
    /// The model looked and none fits.
    case noneFits
    /// No model answer (off, not ready, busy, failed, too slow).
    case noAnswer
}

@MainActor
enum PlumePicker {
    /// How long Plume waits for the model before giving up on it.
    static var timeout: TimeInterval = 6

    /// Asks the on-device model which of `items` (at most 30) the spoken `target` names.
    static func pick(_ target: String, from items: [PlumePageItem]) async -> PlumePick {
        let choices = Array(items.prefix(30))
        guard !choices.isEmpty else { return .noneFits }
        let service = AereAppController.shared.aiService
        guard service.refusal(for: .voiceControl, isIncognito: false) == nil else { return .noAnswer }
        let list = choices.enumerated().map { "\($0.offset + 1). \($0.element.listLine)" }.joined(separator: "\n")
        let spoken = String(target.prefix(120)).replacingOccurrences(of: "\"", with: "'")
        let request = AIRequest(feature: .voiceControl, task: .plumePick,
                                prompt: AIPrompt("The person said to press \"\(spoken)\". Which numbered page item do "
                                                 + "they mean? Answer 0 if none fits.",
                                                 untrusted: [AIUntrustedBlock(label: "page items", text: list)]),
                                deadline: Date().addingTimeInterval(timeout))
        do {
            let answer: PlumePickAnswer = try await service.generate(request)
            guard answer.item != 0 else { return .noneFits }
            guard choices.indices.contains(answer.item - 1) else { return .noAnswer }
            return .item(choices[answer.item - 1])
        } catch {
            return .noAnswer
        }
    }
}
