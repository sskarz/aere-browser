//
//  RemoteHostCard.swift
//  AereAgentKit
//
//  (Linux host, 2026-12-23) Aere's cards as a machine without the app writes them (docs/features/linux-host.md). A card travels as
//  the Mac app's own `AgentPaneCard` in JSON (`RemoteEntry.card`), and that type can't come along to Linux: it hangs on half
//  the app. These are the kinds a Linux host shows, spelled the same, so the Mac reads and draws them as its own.
//
//  RemoteHostCardUnitTests reads each of them as the app's type, so the two can't drift apart unnoticed.
//

import Foundation

nonisolated public struct RemoteHostCard: Encodable, Equatable, Sendable {
    public enum Kind: Encodable, Equatable, Sendable {
        case threadStarted(thread: UUID, label: String, agent: String, title: String)
        case asked(thread: UUID, name: String, text: String)
        case reportedBack(at: Date)
        case report(thread: UUID?, from: String, text: String)
        case ended(thread: UUID?, from: String, text: String, how: String)
        /// `answer` nil: it still waits.
        case permission(thread: UUID, threadTitle: String, requestID: String, tool: String, toolKind: String, offersAlways: Bool, answer: String?)
        case question(thread: UUID, threadTitle: String, requestID: String, question: AgentChatQuestion, answer: String?)
        /// In the chat that asked: what the person answered, once all was asked.
        case answered(agent: String, answers: [Answered])
    }

    /// `words` empty and not skipped: an answer that is never shown.
    public struct Answered: Encodable, Equatable, Sendable {
        public var topic: String
        public var words: [String]
        public var isSkipped: Bool
        public init(topic: String, words: [String], isSkipped: Bool) {
            self.topic = topic
            self.words = words
            self.isSkipped = isSkipped
        }
    }

    /// (Plan card) The `toolKind` of a card about a plan to approve. It is answered in its thread only: there the whole plan can be
    /// read, and the agent's answers differ in what they allow next ("use auto mode", "manually approve edits").
    public static let planKind = "plan"
    /// Of a card about something the thread's agent held back by itself (`AgentChatHeld`).
    public static let heldKind = RemoteCard.heldKind
    /// `AgentChatPermissionRequest.machine`.
    public static let machineKind = "machine"

    public var id: UUID
    public var kind: Kind

    public init(id: UUID = UUID(), _ kind: Kind) {
        self.id = id
        self.kind = kind
    }

    public var json: String {
        let encoder = JSONEncoder()
        // The same card is always the same text: a change is found by comparing.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// For an app that can't draw it.
    public var words: String {
        switch kind {
        case .threadStarted(_, let label, _, let title): "Started \(label) · \(title)"
        case .asked(_, let name, let text): "Wrote to \(name): \(text)"
        case .reportedBack: "Reported back"
        case .report(_, let from, let text): "\(from): \(text)"
        case .ended(_, let from, let text, let how): "\(how) · \(from): \(text)"
        case .permission(_, let title, _, let tool, _, _, let answer): "\(title) asks: \(tool)" + (answer.map { " · \($0)" } ?? "")
        case .question(_, let title, _, let question, let answer): "\(title) asks: \(question.text)" + (answer.map { " · \($0)" } ?? "")
        case .answered(_, let answers):
            answers.map { "\($0.topic): " + ($0.isSkipped ? "Skipped" : $0.words.isEmpty ? "Answered (not shown)" : $0.words.joined(separator: " · ")) }.joined(separator: "\n")
        }
    }

    /// The card as a line of a chat.
    public func entry(id entryID: Int) -> RemoteEntry {
        var entry = RemoteEntry(id: entryID, kind: "card", text: words)
        entry.card = json
        return entry
    }
}

extension RemoteStep {
    /// What an agent has to do, as it says it.
    public nonisolated static func all(_ entries: [AgentChatPlanEntry]) -> [RemoteStep]? {
        entries.isEmpty ? nil : entries.prefix(50).map { entry in
            let state: String? = switch entry.status {
            case .pending: nil
            case .inProgress: now
            case .completed: done
            }
            return RemoteStep(String(entry.content.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)), state: state)
        }
    }
}

extension AgentTaskItem {
    /// Converts `AgentChatPlanEntry` items (Mac & Linux) into shared `AgentTaskItem` rows, preserving native IDs and details.
    public nonisolated static func fromPlan(_ entries: [AgentChatPlanEntry]) -> [AgentTaskItem] {
        var seen: Set<String> = []
        return entries.prefix(maxItems).enumerated().compactMap { index, entry in
            let title = cleanLine(entry.content)
            guard !title.isEmpty else { return nil }
            let status: Status = switch entry.status {
            case .pending: .pending
            case .inProgress: .inProgress
            case .completed: .completed
            }
            let baseID = entry.id.flatMap { $0.isEmpty ? nil : boundedID($0) } ?? "plan-\(index + 1)"
            let id = uniqueID(baseID, seen: &seen)
            let detail = entry.activeForm.map { cleanLine($0, limit: maxDetailCharacters) }.flatMap { $0.isEmpty ? nil : $0 }
            return AgentTaskItem(id: id, title: title, status: status, detail: detail)
        }
    }

    /// Converts shared `AgentTaskItem` rows back into `AgentChatPlanEntry` items losslessly (preserving ID and detail).
    public nonisolated static func toPlanEntries(_ items: [AgentTaskItem]) -> [AgentChatPlanEntry] {
        items.prefix(maxItems).map { item in
            let status: AgentChatPlanEntry.Status = switch item.status {
            case .pending: .pending
            case .inProgress: .inProgress
            case .completed: .completed
            }
            return AgentChatPlanEntry(id: item.id, content: cleanLine(item.title), status: status, activeForm: item.detail)
        }
    }

    /// Normalizes a native task/plan `AgentChatToolCall` (when its JSON input is present) into `[AgentTaskItem]`.
    public nonisolated static func normalize(toolCall: AgentChatToolCall, existing: [AgentTaskItem] = []) -> [AgentTaskItem]? {
        guard !toolCall.isByHelper, toolCall.status != .failed else { return nil }
        return normalize(toolName: toolCall.title, jsonInput: toolCall.input ?? toolCall.detail, output: toolCall.output, existing: existing)
    }
}
