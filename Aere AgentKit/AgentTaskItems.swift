//
//  AgentTaskItems.swift
//  AereAgentKit
//
//  Normalized task checklist model shared across Mac, Linux, and iPhone/Duo.
//  Reads only each harness's existing native task/plan events (Claude Code TodoWrite/TaskCreate/TaskUpdate,
//  Codex update_plan / turn/plan/updated, Antigravity update_steps, OpenCode todowrite) with zero extra prompts or tokens.
//

import Foundation

/// One task item in a thread's live checklist.
nonisolated public struct AgentTaskItem: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Equatable, Sendable {
        case pending
        case inProgress
        case completed
    }

    public var id: String
    public var title: String
    public var status: Status
    public var detail: String?

    public static let maxItems = 50
    public static let maxIDCharacters = 64
    public static let maxTitleCharacters = 200
    public static let maxDetailCharacters = 300

    public init(id: String, title: String, status: Status, detail: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
    }

    /// Progress summary for the pinned top pill and overflow menu.
    public struct Progress: Equatable, Sendable {
        public var done: Int
        public var total: Int
        public var current: AgentTaskItem?

        public var isComplete: Bool { total > 0 && done == total }
        public var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
        public var countText: String { "\(done)/\(total)" }
        public var menuSubtitle: String { "\(done) of \(total) \(total == 1 ? "task" : "tasks") done" }
    }

    public static func progress(in items: [AgentTaskItem]) -> Progress {
        let done = items.filter { $0.status == .completed }.count
        let current = items.first { $0.status == .inProgress } ?? items.first { $0.status != .completed }
        return Progress(done: done, total: items.count, current: current)
    }

    /// Clean single-line text clipped to `limit`.
    public static func cleanLine(_ text: String, limit: Int = maxTitleCharacters) -> String {
        let joined = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard joined.count > limit else { return joined }
        return String(joined.prefix(limit))
    }

    /// Bounds an ID while adding a deterministic FNV-1a suffix when truncated to avoid collisions.
    public static func boundedID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "task" }
        guard trimmed.count > maxIDCharacters else { return trimmed }
        var hash: UInt64 = 14695981039346656037
        for byte in trimmed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let suffix = "-\(String(hash & 0xFFFF_FFFF, radix: 16))"
        let prefixLen = max(1, maxIDCharacters - suffix.count)
        return String(trimmed.prefix(prefixLen)) + suffix
    }

    /// Guarantees uniqueness within a checklist so SwiftUI and VoiceOver rows never collide.
    public static func uniqueID(_ candidate: String, seen: inout Set<String>) -> String {
        if seen.insert(candidate).inserted { return candidate }
        var n = 2
        while true {
            let suffix = "-\(n)"
            let base = String(candidate.prefix(max(1, maxIDCharacters - suffix.count)))
            let next = base + suffix
            if seen.insert(next).inserted { return next }
            n += 1
        }
    }

    /// Keeps wire payloads bounded with guaranteed unique IDs.
    public static func fitted(_ items: [AgentTaskItem]) -> [AgentTaskItem]? {
        guard !items.isEmpty else { return nil }
        var seen: Set<String> = []
        return items.prefix(maxItems).map { item in
            let id = uniqueID(boundedID(item.id), seen: &seen)
            let title = cleanLine(item.title, limit: maxTitleCharacters)
            let detail = item.detail.flatMap { raw -> String? in
                let cleaned = cleanLine(raw, limit: maxDetailCharacters)
                return cleaned.isEmpty ? nil : cleaned
            }
            return AgentTaskItem(id: id, title: title, status: item.status, detail: detail)
        }
    }

    /// Converts legacy `RemoteStep` values (from an older Mac host) into `[AgentTaskItem]`.
    public static func fromRemoteSteps(_ steps: [RemoteStep]) -> [AgentTaskItem] {
        steps.prefix(maxItems).enumerated().compactMap { index, step in
            let title = cleanLine(step.text)
            guard !title.isEmpty else { return nil }
            let status: Status = switch step.state {
            case RemoteStep.done: .completed
            case RemoteStep.now: .inProgress
            default: .pending
            }
            return AgentTaskItem(id: "step-\(index + 1)", title: title, status: status)
        }
    }

    /// Converts `[AgentTaskItem]` to legacy `[RemoteStep]` so older iPhone builds keep working.
    public static func toRemoteSteps(_ items: [AgentTaskItem]) -> [RemoteStep]? {
        guard !items.isEmpty else { return nil }
        return items.prefix(maxItems).map { item in
            let state: String? = switch item.status {
            case .pending: nil
            case .inProgress: RemoteStep.now
            case .completed: RemoteStep.done
            }
            return RemoteStep(cleanLine(item.title), state: state)
        }
    }

    // MARK: Native harness normalization

    /// Normalizes a status string emitted by Claude Code, Codex, Antigravity, OpenCode, or ACP.
    /// Returns `nil` for removed/cancelled entries that should be dropped.
    public static func parseStatus(_ raw: String?) -> Status? {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "completed", "complete", "done", "skipped":
            return .completed
        case "in_progress", "inprogress", "in-progress", "active", "running":
            return .inProgress
        case "deleted", "cancelled", "canceled":
            return nil
        default:
            return .pending
        }
    }

    /// Normalizes ACP `plan` update entries (`content`, `status`, optional `id`/`activeForm`).
    public static func normalize(planEntries: [[String: Any]]) -> [AgentTaskItem] {
        var seen: Set<String> = []
        return planEntries.prefix(maxItems).enumerated().compactMap { index, entry in
            guard let rawTitle = (entry["content"] as? String) ?? (entry["step"] as? String) ?? (entry["title"] as? String) else {
                return nil
            }
            let title = cleanLine(rawTitle)
            guard !title.isEmpty else { return nil }
            guard let status = parseStatus(entry["status"] as? String) else { return nil }
            let baseID = stringID(entry["id"]).map(boundedID) ?? "plan-\(index + 1)"
            let id = uniqueID(baseID, seen: &seen)
            let detail = (entry["activeForm"] as? String).map { cleanLine($0, limit: maxDetailCharacters) }
            return AgentTaskItem(id: id, title: title, status: status, detail: detail?.isEmpty == true ? nil : detail)
        }
    }

    /// Normalizes a native task/plan tool call when it matches one of the 4 harnesses' formats:
    /// - Claude Code: `TodoWrite`, `TaskCreate`, `TaskUpdate`
    /// - Codex: `update_plan`
    /// - Antigravity: `update_steps`
    /// - OpenCode: `todowrite`
    /// Returns `nil` if the tool call is not a recognized task/plan update (explicit unrelated tool names are never inferred by shape).
    public static func normalize(toolName: String?, rawInput: [String: Any], output: String? = nil, existing: [AgentTaskItem] = []) -> [AgentTaskItem]? {
        guard let key = canonicalToolName(toolName, rawInput: rawInput) else { return nil }
        switch key {
        case "todowrite":
            guard let todos = rawInput["todos"] as? [[String: Any]] else { return nil }
            return normalizeList(todos, textKeys: ["content", "title", "step"], idPrefix: "todo")
        case "update_steps":
            guard let steps = rawInput["steps"] as? [[String: Any]] else { return nil }
            return normalizeList(steps, textKeys: ["title", "content", "step"], idPrefix: "step")
        case "update_plan":
            guard let plan = rawInput["plan"] as? [[String: Any]] else { return nil }
            return normalizeList(plan, textKeys: ["step", "content", "title"], idPrefix: "plan")
        case "taskcreate":
            let rawTitle = (rawInput["subject"] as? String)
                ?? (rawInput["title"] as? String)
                ?? (rawInput["content"] as? String)
                ?? (rawInput["description"] as? String)
            guard let rawTitle else { return nil }
            let title = cleanLine(rawTitle)
            guard !title.isEmpty else { return nil }
            let status = parseStatus(rawInput["status"] as? String) ?? .pending
            let detail = (rawInput["activeForm"] as? String).map { cleanLine($0, limit: maxDetailCharacters) }
            let rawID = extractedTaskID(from: output) ?? stringID(rawInput["id"]) ?? nextProvisionalID(in: existing)
            let id = boundedID(rawID)
            var next = existing
            let item = AgentTaskItem(id: id, title: title, status: status, detail: detail?.isEmpty == true ? nil : detail)
            if let idx = next.firstIndex(where: { $0.id == item.id }) {
                next[idx] = item
            } else {
                next.append(item)
            }
            return Array(next.prefix(maxItems))
        case "taskupdate":
            guard let rawID = stringID(rawInput["taskId"] ?? rawInput["task_id"] ?? rawInput["id"]) else { return nil }
            let id = boundedID(rawID)
            var next = existing
            let rawStatus = rawInput["status"] as? String
            if let rawStatus, parseStatus(rawStatus) == nil {
                // Deleted/cancelled task: remove it from the active checklist.
                next.removeAll { $0.id == id }
                return next
            }
            let updatedTitle = ((rawInput["subject"] as? String) ?? (rawInput["title"] as? String) ?? (rawInput["content"] as? String))
                .map { cleanLine($0) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let updatedDetail = (rawInput["activeForm"] as? String)
                .map { cleanLine($0, limit: maxDetailCharacters) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let updatedStatus = rawStatus.flatMap(parseStatus)
            if let idx = next.firstIndex(where: { $0.id == id }) {
                if let updatedTitle { next[idx].title = updatedTitle }
                if let updatedStatus { next[idx].status = updatedStatus }
                if let updatedDetail { next[idx].detail = updatedDetail }
                return next
            } else if let updatedTitle {
                next.append(AgentTaskItem(id: id, title: updatedTitle, status: updatedStatus ?? .pending, detail: updatedDetail))
                return Array(next.prefix(maxItems))
            }
            return nil
        default:
            return nil
        }
    }

    /// Parses a JSON string input (such as `AgentChatToolCall.input ?? detail`) and normalizes it.
    public static func normalize(toolName: String?, jsonInput: String?, output: String? = nil, existing: [AgentTaskItem] = []) -> [AgentTaskItem]? {
        guard let jsonInput, let data = jsonInput.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return normalize(toolName: toolName, rawInput: object, output: output, existing: existing)
    }

    // MARK: Private helpers

    /// Shared canonical task tool name resolver (matches known names or falls back to unambiguous shape only when `toolName` is empty).
    public static func canonicalToolName(_ toolName: String?, rawInput: [String: Any]) -> String? {
        if let raw = toolName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let lower = raw.lowercased()
            // Match bare names or prefixed MCP/ACP titles (e.g. "todowrite", "TodoWrite", "default_api:update_steps").
            let tail = lower.split(whereSeparator: { ":./ ".contains($0) }).last.map(String.init) ?? lower
            for known in ["todowrite", "taskcreate", "taskupdate", "update_steps", "update_plan"] {
                if lower == known || tail == known || lower.hasPrefix(known + " ") {
                    return known
                }
            }
            // Explicit unrelated tool name: never fall back to input-shape inference.
            return nil
        }
        // Only infer by unambiguous shape when no tool name was supplied.
        if rawInput["todos"] is [[String: Any]] { return "todowrite" }
        if rawInput["steps"] is [[String: Any]] { return "update_steps" }
        if rawInput["plan"] is [[String: Any]] { return "update_plan" }
        if rawInput["taskId"] != nil || rawInput["task_id"] != nil { return "taskupdate" }
        return nil
    }

    private static func normalizeList(_ rawItems: [[String: Any]], textKeys: [String], idPrefix: String) -> [AgentTaskItem] {
        var seen: Set<String> = []
        return rawItems.prefix(maxItems).enumerated().compactMap { index, raw in
            let rawText = textKeys.compactMap { raw[$0] as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard let rawText else { return nil }
            let title = cleanLine(rawText)
            guard !title.isEmpty else { return nil }
            guard let status = parseStatus(raw["status"] as? String) else { return nil }
            let baseID = stringID(raw["id"]).map(boundedID) ?? "\(idPrefix)-\(index + 1)"
            let id = uniqueID(baseID, seen: &seen)
            let detail = (raw["activeForm"] as? String).map { cleanLine($0, limit: maxDetailCharacters) }
            return AgentTaskItem(id: id, title: title, status: status, detail: detail?.isEmpty == true ? nil : detail)
        }
    }

    private static func stringID(_ value: Any?) -> String? {
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = value as? Int { return String(n) }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    /// Uses a separate provisional namespace (`tmp-N`) with overflow protection so synthetic IDs never collide with real harness IDs.
    private static func nextProvisionalID(in existing: [AgentTaskItem]) -> String {
        let taken = Set(existing.map(\.id))
        var n = 1
        while taken.contains("tmp-\(n)") {
            if n == Int.max { return "tmp-\(UUID().uuidString.prefix(8))" }
            n += 1
        }
        return "tmp-\(n)"
    }

    /// Extracts Claude Code's created task id from `TaskCreate` output (JSON `{"id":"3"}` or `"Task #3 created"`).
    private static func extractedTaskID(from output: String?) -> String? {
        guard let output, !output.isEmpty else { return nil }
        if let data = output.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let id = stringID(obj["id"] ?? obj["taskId"]) {
            return id
        }
        if let range = output.range(of: #"(?i)\btask\s*#?(\d+)\b"#, options: .regularExpression) {
            let match = String(output[range])
            let digits = match.filter(\.isNumber)
            if !digits.isEmpty { return digits }
        }
        return nil
    }
}
