//
//  AgentChatQuestion.swift
//  AereAgentKit
//
//  An agent's question to the person, and what they answer. In a file of its own because the iPhone app is built with it too
//  (docs/features/iphone-app.md): only Foundation here.
//

import Foundation

/// (Decision cards) One question an agent asks the person, with its choices.
nonisolated public struct AgentChatQuestion: Sendable, Equatable, Codable {
    public struct Choice: Sendable, Equatable, Codable {
        public var label: String
        public var detail: String?
        public init(label: String, detail: String? = nil) {
            self.label = label
            self.detail = detail
        }

        /// (Question card) Agents mark the choice they advise in its label ("Postgres (Recommended)"): a card shows that
        /// as a tag. The answer is always the whole label.
        public var isRecommended: Bool { Self.withoutRecommended(label) != nil }
        /// The label as a card shows it, without that mark.
        public var shownLabel: String { Self.withoutRecommended(label) ?? label }

        private static func withoutRecommended(_ label: String) -> String? {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            for mark in ["(recommended)", "[recommended]"] where trimmed.lowercased().hasSuffix(mark) {
                let rest = trimmed.dropLast(mark.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return rest.isEmpty ? nil : rest
            }
            return nil
        }
    }

    public static let skipID = "skip"
    /// At most this many choices are shown (the agent's own tools allow 2-4; forms may have more).
    public static let maxChoices = 8

    /// A short title ("Library", "Auth method"), if the agent gave one.
    public var header: String?
    public var text: String
    public var options: [Choice]
    /// Several choices may be picked.
    public var multiSelect: Bool
    /// The person may write their own answer (always so when there are no choices).
    public var allowsOther: Bool
    /// (2026-12-27) A message the person writes while the question is up can be the answer to it: it isn't a command for the agent.
    /// ("/usr/local is fine" is none.)
    public static func canBeAnswer(_ message: String) -> Bool {
        guard message.hasPrefix("/") else { return true }
        return message.dropFirst().prefix { !$0.isWhitespace }.contains("/")
    }
    /// The answer is a secret (typed into a field that hides it, and never shown in a card).
    public var isSecret: Bool
    /// (Review R3-4 / SEC-B2) Who really asks, when it isn't the agent itself: the MCP server of a Codex
    /// `mcpServer/elicitation/request` form (one line). Cards name it, and its answers are never shown on them.
    public var source: String?
    /// (Question card) The person answered or skipped this one before and went back to it: they can keep that answer.
    public var wasAnswered: Bool {
        get { answeredBefore ?? false }
        set { answeredBefore = newValue ? true : nil }
    }
    /// What they answered then, for the card to show (nil: skipped, not answered yet, or an answer that is never shown).
    public var earlierAnswer: [String]?
    /// Optional: cards saved before this was kept don't have it.
    private var answeredBefore: Bool?
    /// (Agents set up their project) A yes makes this change to the project. Its card shows all of it, and only a card that does may
    /// say yes (`AgentPaneChat.approveChange`): every other way to answer a question can only say no.
    public var change: AgentProjectChange?

    /// (SEC-B2) What the person answers is never shown again: a secret, or an MCP server's form (it may ask for a token).
    public var hidesAnswer: Bool { isSecret || source != nil }

    /// One before it in the same form, to go back to.
    public var canGoBack: Bool { positionIndex > 0 }
    /// Nothing comes after it in the same form.
    public var isLast: Bool { positionIndex + 1 >= positionCount }

    /// An answer's labels as a card shows them (without "(Recommended)").
    public func shown(_ labels: [String]) -> [String] {
        labels.map { label in options.first { $0.label == label }?.shownLabel ?? label }
    }

    /// Which of `n` questions this is ("2 of 3"), when the agent asked several at once.
    public var position: (index: Int, count: Int)? {
        get { positionCount > 1 ? (positionIndex, positionCount) : nil }
        set { positionIndex = newValue?.index ?? 0; positionCount = newValue?.count ?? 1 }
    }
    private var positionIndex = 0
    private var positionCount = 1

    public init(header: String? = nil, text: String, options: [Choice], multiSelect: Bool = false, allowsOther: Bool = false,
                isSecret: Bool = false) {
        self.header = header.flatMap { $0.isEmpty ? nil : $0 }
        self.text = text
        self.options = Array(options.prefix(Self.maxChoices))
        self.multiSelect = multiSelect && !options.isEmpty
        self.allowsOther = allowsOther || options.isEmpty
        self.isSecret = isSecret
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.header == rhs.header && lhs.text == rhs.text && lhs.options == rhs.options && lhs.multiSelect == rhs.multiSelect
            && lhs.allowsOther == rhs.allowsOther && lhs.isSecret == rhs.isSecret && lhs.positionIndex == rhs.positionIndex
            && lhs.positionCount == rhs.positionCount && lhs.source == rhs.source
            && lhs.wasAnswered == rhs.wasAnswered && lhs.earlierAnswer == rhs.earlierAnswer
            && lhs.change == rhs.change
    }

    /// (SEC-B2) Text with characters that don't show on a card (format, control, private-use or unassigned characters:
    /// bidi controls, zero-width and tag characters) could make a question read differently from what it says. The
    /// same rule as `ask_person` (`ProjectMCPTools.hidesText`): line breaks, tabs and the emoji joiner are fine.
    public static func hidesText(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            if scalar == "\n" || scalar == "\t" || scalar.value == 0x200D { return false }
            // Left-to-right / right-to-left marks and the soft hyphen are common in ordinary text (names, RTL
            // languages) and hide nothing on their own: a question with them is still asked.
            if [0x200E, 0x200F, 0x00AD].contains(scalar.value) { return false }
            switch scalar.properties.generalCategory {
            case .format, .control, .privateUse, .unassigned, .surrogate: return true
            default: return false
            }
        }
    }

    /// (SEC-B2) Any of the question's words (its text, header and choices) hides text.
    public var hidesAnyText: Bool {
        ([text, header ?? ""] + options.flatMap { [$0.label, $0.detail ?? ""] }).contains(where: Self.hidesText)
    }

    /// The labels an answer stands for: a choice's label, or the words given (nil: skipped or cancelled).
    public func labels(for answer: AgentChatPermissionAnswer) -> [String]? {
        switch answer {
        case .selected(let optionID):
            guard optionID.hasPrefix("choice."), let index = Int(optionID.dropFirst(7)), options.indices.contains(index) else { return nil }
            return [options[index].label]
        case .answered(let words):
            let clean = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return clean.isEmpty ? nil : clean
        case .back, .keep, .cancelled:
            return nil
        }
    }
}

nonisolated public enum AgentChatPermissionAnswer: Sendable, Equatable {
    case selected(optionID: String)
    /// (Decision cards) A question answered with several choices or the person's own words (labels, or typed text).
    case answered([String])
    /// (Question card) Back to the question before this one in the same form.
    case back
    /// (Question card) On to the next question, leaving this one as it was answered before.
    case keep
    /// The card was dismissed, the turn cancelled or the chat closed.
    case cancelled
}
