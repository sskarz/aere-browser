//
//  ProjectMemoryTidy+Tools.swift
//  Aere Browser
//
//  (Project memory, part 3) What the tidy's MCP session may call: `memory` on its staged copy (signed "tidy"), and two
//  read-only views of the project's chats, `list_chats` and `search_chats` (Claude Code's dreaming greps its transcripts
//  for specific terms rather than reading them whole). Only a tidy session is offered these; what they return is fenced
//  as data.
//

import AereAgentKit
import Foundation

extension ProjectMemoryTidy {
    static let maxQueryCharacters = 200
    static let maxHits = 30
    nonisolated static let snippetCharacters = 240

    static func definition(_ name: String) -> [String: Any] {
        let (description, properties, required): (String, [String: Any], [String]) = switch name {
        case "list_chats":
            ("List this project's chats (the coordinator and its threads) changed since the last tidy, newest first: "
                + "each one's id, agent, title, when it last changed and how many messages it has. since: an ISO date "
                + "to look further back.",
             ["since": ["type": "string"]], [])
        default:
            ("Search this project's chats for words (all of them, any case). Returns matching messages, shortened, with "
                + "the chat and who wrote it (the person or an agent). Search for specific terms; never read whole chats. "
                + "chat: one chat's id from list_chats.",
             ["query": ["type": "string"], "chat": ["type": "string"]], ["query"])
        }
        var input: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { input["required"] = required }
        return ["name": name, "description": description, "inputSchema": input,
                "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]]
    }

    /// A tool call of the tidy session `run`.
    static func call(_ name: String, arguments: [String: Any], run: Run) async -> [String: Any] {
        guard current === run, run.stopped == nil else { return error("This tidy has stopped.") }
        switch name {
        case ProjectMemoryTool.name:
            return await ProjectMemoryTool.call(arguments, root: run.staged, by: run.author, space: run.project, isStaged: true)
        case "list_chats":
            var since = run.since ?? .distantPast
            if let raw = arguments["since"] as? String, !raw.isEmpty {
                guard let date = Self.date(raw) else { return error("since needs an ISO date, like 2026-12-01.") }
                since = date
            }
            return text(listChats(in: run.project, since: since))
        case "search_chats":
            let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return error("search_chats needs query: the words to look for.") }
            guard query.count <= maxQueryCharacters else { return error("The query is too long (at most \(maxQueryCharacters) characters).") }
            let chat = (arguments["chat"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
            return text(searchChats(in: run.project, query: query, chat: chat?.isEmpty == true ? nil : chat))
        default:
            return error("The memory tidy can use only memory, list_chats and search_chats.")
        }
    }

    // MARK: The chats

    /// One chat as the tidy sees it.
    struct ChatText {
        var id: String
        var agent: String
        var title: String
        var updatedAt: Date
        /// (who, text): "the person", "the agent", "the coordinator"…
        var messages: [(who: String, text: String)]
    }

    /// The project's chats: open ones as they are now, the rest as saved.
    static func chats(in project: UUID) -> [ChatText] {
        var found: [ChatText] = []
        var seen = Set<UUID>()
        for chat in ProjectSpaces.allChats where chat.projectSpaceID == project {
            seen.insert(chat.projectKey)
            let id = chat.isCoordinator ? "coordinator" : ProjectSpaces.threadID(of: chat) ?? "thread"
            let saved = ProjectChatStore.records(in: project).first { $0.key == chat.projectKey }
            found.append(ChatText(id: id, agent: chat.choice.displayName, title: chat.title ?? "",
                                  updatedAt: saved?.updatedAt ?? Date(),
                                  messages: messages(ProjectChatStore.stored(chat.entries))))
        }
        for record in ProjectChatStore.records(in: project) where !seen.contains(record.key) {
            let id = record.role == .coordinator ? "coordinator" : "t\(record.number ?? 0)"
            found.append(ChatText(id: id, agent: AgentPaneLauncher.displayNames[record.kind] ?? record.kind.rawValue,
                                  title: record.title ?? "", updatedAt: record.updatedAt, messages: messages(record.entries)))
        }
        return found.sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func messages(_ entries: [ProjectChatRecord.Entry]) -> [(who: String, text: String)] {
        entries.compactMap { entry in
            switch entry.type {
            case "user":
                let who = entry.from == nil ? "the person"
                    : entry.from == AgentPaneChat.forwardedSource ? "the person (forwarded)" : entry.from.map(AgentPaneChat.plainSource) ?? "an agent"
                return (who, entry.text)
            case "agent": return ("the agent", entry.text)
            default: return nil
            }
        }
    }

    static func listChats(in project: UUID, since: Date) -> String {
        let all = chats(in: project)
        let shown = all.filter { $0.updatedAt >= since }
        guard !shown.isEmpty else {
            return all.isEmpty ? "This project has no chats yet." : "No chat changed since the last tidy (\(all.count) older; pass since to see them)."
        }
        let lines = shown.map { chat in
            let person = chat.messages.filter { $0.who.hasPrefix("the person") }.count
            return "- \(chat.id) · \(chat.agent) · \(chat.title.isEmpty ? "untitled" : chat.title) · changed "
                + "\(stamp(chat.updatedAt)) · \(chat.messages.count) messages (\(person) from the person)"
        }
        return "Chats changed since \(since == .distantPast ? "the start" : stamp(since)), newest first:\n"
            + AgentBridgeFormat.untrusted(lines.joined(separator: "\n"))
    }

    static func searchChats(in project: UUID, query: String, chat only: String?) -> String {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        var hits: [String] = []
        var total = 0
        for chat in chats(in: project) where only == nil || chat.id.lowercased() == only {
            for message in chat.messages.reversed() {
                let lowered = message.text.lowercased()
                guard words.allSatisfy(lowered.contains) else { continue }
                total += 1
                guard hits.count < maxHits else { continue }
                hits.append("- \(chat.id) (\(stamp(chat.updatedAt))) · \(message.who): \(snippet(message.text, around: words[0]))")
            }
        }
        guard !hits.isEmpty else { return "Nothing in this project's chats matches \"\(query)\"." }
        let more = total > hits.count ? " (\(total) in all; the first \(hits.count) shown, newest first: search for something narrower)" : ""
        return "Messages matching \"\(query)\"\(more):\n" + AgentBridgeFormat.untrusted(hits.joined(separator: "\n"))
    }

    /// The text around the first match, on one line.
    nonisolated static func snippet(_ text: String, around word: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard flat.count > snippetCharacters else { return flat }
        let lowered = flat.lowercased()
        let start: String.Index
        if let range = lowered.range(of: word) {
            let offset = max(0, lowered.distance(from: lowered.startIndex, to: range.lowerBound) - snippetCharacters / 3)
            // (Lower-casing can change the length of a few characters: clamped.)
            start = flat.index(flat.startIndex, offsetBy: min(offset, max(0, flat.count - snippetCharacters)))
        } else {
            start = flat.startIndex
        }
        let end = flat.index(start, offsetBy: snippetCharacters, limitedBy: flat.endIndex) ?? flat.endIndex
        let middle = String(flat[start..<end])
        return (start == flat.startIndex ? "" : "…") + middle + (end == flat.endIndex ? "" : "…")
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func date(_ raw: String) -> Date? {
        let full = ISO8601DateFormatter()
        if let date = full.date(from: raw) { return date }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        return day.date(from: raw)
    }

    private static func text(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]]]
    }

    private static func error(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": true]
    }
}
