//
//  AgentChatQuestionRun.swift
//  Aere AgentKit
//
//  (Question card, 2026-12-22) The questions an agent asked together (a form, or Codex's request_user_input), asked one
//  card at a time by both clients. The person may go back to an earlier one and change it; the agent gets every answer
//  together at the end, so it never sees one that was changed.
//

import Foundation

nonisolated public struct AgentChatQuestionRun: Sendable {
    public enum Step: Equatable, Sendable {
        /// `current` is asked next.
        case ask
        /// Every question has been asked: `answers` go to the agent.
        case finished
        /// The person stopped it: the agent hears that, and none of the answers.
        case cancelled
    }

    public let questions: [AgentChatQuestion]
    /// By question (nil: skipped, or not asked yet).
    public private(set) var answers: [[String]?]
    /// The questions the person has answered or skipped once.
    private var asked: Set<Int> = []
    public var askedIndices: Set<Int> { asked }
    public private(set) var index = 0

    public init(_ questions: [AgentChatQuestion]) {
        self.questions = questions
        answers = Array(repeating: nil, count: questions.count)
    }

    /// Restores an in-progress question run (validates bounds so corrupt saved state is rejected).
    public init?(questions: [AgentChatQuestion], answers: [[String]?], asked: Set<Int>, index: Int) {
        guard !questions.isEmpty, answers.count == questions.count, questions.indices.contains(index),
              asked.allSatisfy({ questions.indices.contains($0) }) else { return nil }
        self.questions = questions
        self.answers = answers
        self.asked = asked
        self.index = index
    }

    /// The question to ask now. Asked before (the person went back): it says so, with what they answered then.
    public var current: AgentChatQuestion {
        var question = questions[index]
        guard asked.contains(index) else { return question }
        question.wasAnswered = true
        // (SEC-B2) What was typed for a secret or for an MCP server's form is kept, but never shown on a card.
        if !question.hidesAnswer { question.earlierAnswer = answers[index] }
        return question
    }

    public mutating func take(_ answer: AgentChatPermissionAnswer) -> Step {
        guard questions.indices.contains(index) else { return .cancelled }
        switch answer {
        case .cancelled:
            return .cancelled
        case .back:
            index = max(0, index - 1)
            return .ask
        case .keep:
            // Only a question answered or skipped before has something to keep.
            guard asked.contains(index) else { return .ask }
        case .selected, .answered:
            answers[index] = questions[index].labels(for: answer)
            asked.insert(index)
        }
        guard index + 1 < questions.count else { return .finished }
        index += 1
        return .ask
    }
}
