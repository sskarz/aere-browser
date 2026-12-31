//
//  PermissionHistory.swift
//  AereAgentKit
//
//  (Beta 60, a8 Option A) Classifies resolved permission history entries in a chat transcript so consecutive
//  past approvals collapse into a quiet single-line Whisper Fold Line on Mac and iOS/Duo, while denials stay
//  individually visible and expanded audit rows preserve the full unclipped action and decision.
//  Active pending permission cards are never touched here.
//

import Foundation

nonisolated public enum PermissionHistory {
    public enum Decision: String, Codable, Equatable, Sendable {
        case allowed
        case denied
        case cancelled
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public var id: Int
        public var decision: Decision
        /// Full unclipped description of what was requested (for the expanded audit view).
        public var action: String
        /// Decision wording as recorded ("Allowed once", "Always allowed in this project", "Denied", etc.).
        public var answer: String
        /// Thread title for coordinator permission cards, if applicable.
        public var threadTitle: String?
        /// Thread UUID so the expanded audit view can offer "View thread".
        public var thread: UUID?
        /// Tool kind ("execute", "edit", "read", etc.), if known.
        public var toolKind: String?

        public init(id: Int, decision: Decision, action: String, answer: String,
                    threadTitle: String? = nil, thread: UUID? = nil, toolKind: String? = nil) {
            self.id = id
            self.decision = decision
            self.action = action
            self.answer = answer
            self.threadTitle = threadTitle
            self.thread = thread
            self.toolKind = toolKind
        }

        /// Full unclipped audit line for expanded views.
        public var detailLine: String {
            let trimmedAction = action.trimmingCharacters(in: .whitespacesAndNewlines)
            if let threadTitle, !threadTitle.isEmpty {
                return "\(threadTitle) · \(trimmedAction)"
            }
            return trimmedAction
        }
    }

    public static let allowedNoticePrefix = "Allowed once: "
    public static let takenBackNoticePrefix = "Taken back: "

    /// Classifies a resolved answer string into allowed, denied, or cancelled.
    public static func decision(for answer: String) -> Decision {
        let lower = answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isDenial(lower) { return .denied }
        if isCancelled(lower) { return .cancelled }
        return .allowed
    }

    /// True if `answer` represents a refusal/denial.
    public static func isDenial(_ answer: String) -> Bool {
        let lower = answer.lowercased()
        return lower.contains("denied") || lower.contains("don't allow") || lower.contains("don\u{2019}t allow")
            || lower.contains("reject") || lower.contains("declined")
    }

    /// True if `answer` represents a withdrawn or no-longer-asked permission.
    public static func isCancelled(_ answer: String) -> Bool {
        let lower = answer.lowercased()
        return lower.contains("no longer asked") || lower.contains("taken back") || lower.contains("cancelled")
            || lower.contains("canceled") || lower.contains("skipped")
    }

    /// Consecutive non-denied items fold together; denials stay individually visible so none are hidden in a group count.
    public static func shouldFold(_ item: Item, with previous: Item) -> Bool {
        item.decision != .denied && previous.decision != .denied
    }

    /// Builds an item from a resolved permission notice line (`"Allowed once: …"` or `"Taken back: …"`), preserving full action text.
    public static func item(fromNotice text: String, id: Int) -> Item? {
        if text.hasPrefix(allowedNoticePrefix) {
            let action = String(text.dropFirst(allowedNoticePrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { return nil }
            return Item(id: id, decision: .allowed, action: action, answer: "Allowed once")
        }
        if text.hasPrefix(takenBackNoticePrefix) {
            let action = String(text.dropFirst(takenBackNoticePrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { return nil }
            return Item(id: id, decision: .cancelled, action: action, answer: "Taken back")
        }
        return nil
    }

    /// Builds an item from a resolved coordinator permission card, preserving the full unclipped tool text and decision.
    public static func item(id: Int, thread: UUID?, threadTitle: String, tool: String, toolKind: String?, answer: String) -> Item {
        let shortKind = toolKind.flatMap { friendlyKind($0) }
        let trimmedTool = tool.trimmingCharacters(in: .whitespacesAndNewlines)
        let action: String
        if let shortKind, !trimmedTool.lowercased().hasPrefix(shortKind.lowercased()), !trimmedTool.hasPrefix("Wants to ") {
            action = "\(shortKind) · \(trimmedTool)"
        } else {
            action = trimmedTool
        }
        let cleanTitle = threadTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return Item(id: id, decision: decision(for: answer), action: action, answer: answer,
                    threadTitle: cleanTitle.isEmpty ? nil : cleanTitle,
                    thread: thread, toolKind: toolKind)
    }

    /// True if any item in the group was denied (used to keep denials legible in muted red).
    public static func hasDenial(in items: [Item]) -> Bool {
        items.contains { $0.decision == .denied }
    }

    /// Quiet single-line summary for a collapsed Whisper Fold Line (clipping applies to summaries ONLY).
    public static func summaryLine(for items: [Item]) -> String {
        guard !items.isEmpty else { return "" }
        if items.count == 1, let only = items.first {
            let verb: String = switch only.decision {
            case .allowed: "Allowed"
            case .denied: "Denied"
            case .cancelled: "Cancelled"
            }
            return "\(verb) \(summaryClip(only.action, limit: 80))"
        }
        let allowed = items.filter { $0.decision == .allowed }.count
        let denied = items.filter { $0.decision == .denied }.count
        let cancelled = items.filter { $0.decision == .cancelled }.count
        if denied == 0, cancelled == 0 {
            return "Allowed \(allowed) actions"
        }
        if allowed == 0, cancelled == 0 {
            return "Denied \(denied) action\(denied == 1 ? "" : "s")"
        }
        if allowed == 0, denied == 0 {
            return "Cancelled \(cancelled) action\(cancelled == 1 ? "" : "s")"
        }
        var parts: [String] = []
        if allowed > 0 { parts.append("\(allowed) allowed") }
        if denied > 0 { parts.append("\(denied) denied") }
        if cancelled > 0 { parts.append("\(cancelled) cancelled") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private static func friendlyKind(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "execute", "command", "bash", "shell": "bash"
        case "edit", "write": "edit"
        case "read": "read"
        case "delete": "delete"
        case "fetch", "network", "web": "fetch"
        case "held", "machine", "plan", "other", "": nil
        default: raw
        }
    }

    private static func summaryClip(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}
