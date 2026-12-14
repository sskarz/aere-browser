//
//  ProjectMCPTools.swift
//  Aere Browser
//
//  (Project Spaces, step 3, 2026-12-13) The project tools of Aere's MCP server. They are offered only to Agent pane
//  chats that belong to a project:
//
//  - the project's **Lead** gets `list_threads`, `start_thread`, `message_thread`, `read_thread` and `report`;
//  - every **thread** gets only `report` (it can't start, message or read other threads: one level deep).
//
//  The Lead is an ordinary agent session: Aere adds these tools and nothing else (no prompt, no forced mode). What the
//  Lead can't do, by design: answer a thread's permission questions (only the person does, in that thread), start more
//  than `ProjectSpaces.maxThreadsForLead` threads at once, or reach another project's threads.
//

import AereAgentKit
import Foundation

@MainActor
enum ProjectMCPTools {
    static let leadTools = ["list_threads", "start_thread", "message_thread", "read_thread", "report"]
    static let threadTools = ["report"]
    /// What `read_thread` returns at most.
    static let maxReadEntries = 40
    static let maxEntryCharacters = 1_500
    static let maxReadCharacters = 12_000
    static let maxMessageCharacters = 8_000

    /// The project tools the chat with session `id` may use (none outside a project).
    static func names(for id: AgentSessionID?) -> [String] {
        guard let id, let chat = ProjectSpaces.chat(withSession: id), chat.projectSpaceID != nil else { return [] }
        return chat.isLead ? leadTools : threadTools
    }

    static func definitions(for id: AgentSessionID?) -> [[String: Any]] { names(for: id).map(definition) }

    static func handles(_ name: String) -> Bool { leadTools.contains(name) }

    // MARK: Definitions

    static func definition(_ name: String) -> [String: Any] {
        let string: [String: Any] = ["type": "string"]
        let agents = AgentPaneAgentKind.allCases.map(\.rawValue)
        let (description, properties, required, readOnly): (String, [String: Any], [String], Bool) = switch name {
        case "list_threads":
            ("List the threads of your project (the other agents working on it): each one's id (t1, t2…), agent, state, "
                + "where it works and its latest report. The person sees the same list in Aere's sidebar.",
             [:], [], true)
        case "start_thread":
            ("Start a thread: another agent that works on this project. `task` is its first message. Each folder works the way the "
                + "person set it up (its own copy, a git worktree on its own branch, or the folder itself) unless `workplace` "
                + "says otherwise. The "
                + "person sees it in the sidebar and answers its permission questions; you can't. At most "
                + "\(ProjectSpaces.maxThreadsForLead) threads at once. Returns the thread's id.",
             ["agent": ["type": "string", "enum": agents, "description": "Which agent: \(agents.joined(separator: ", "))."],
              "task": ["type": "string", "description": "What the thread should do (its first message)."],
              "workplace": ["type": "string", "enum": ["own_copy", "project_folder"],
                            "description": "own_copy (a copy of each git folder) or project_folder (right in the folders). Default: each folder's own setting."]],
             ["agent", "task"], false)
        case "message_thread":
            ("Send a message to one of your threads. It shows in that thread as \"From the Lead\". If the thread is busy "
                + "it waits (up to \(AgentPaneChat.maxQueuedMessages) messages) and goes when the thread is ready.",
             ["thread": ["type": "string", "description": "The thread's id from list_threads (e.g. t2)."],
              "text": string],
             ["thread", "text"], false)
        case "read_thread":
            ("Read the latest messages of one of your threads (newest last): what it was asked, its answers and a "
                + "one-line summary of its tool use. Long messages are shortened.",
             ["thread": ["type": "string", "description": "The thread's id from list_threads (e.g. t2)."],
              "last": ["type": "integer", "minimum": 1, "maximum": maxReadEntries, "description": "How many entries (default 10)."]],
             ["thread"], true)
        default:  // report
            ("Report to the person: the text goes to the project's \"Needs you\" list in Aere's sidebar (and to the "
                + "Lead's list_threads). Use it when you finished, are blocked or need a decision. Keep it short.",
             ["text": ["type": "string", "description": "One or two sentences."]],
             ["text"], false)
        }
        var input: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { input["required"] = required }
        return ["name": name, "description": description, "inputSchema": input,
                "annotations": ["readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false]]
    }

    // MARK: Calls

    /// Runs project tool `name` for the chat with session `id`; the MCP `tools/call` result.
    static func call(_ name: String, arguments: [String: Any], session id: AgentSessionID) async -> [String: Any] {
        guard let chat = ProjectSpaces.chat(withSession: id), let space = chat.projectSpaceID else {
            return error("This chat isn't part of an Aere project, so it has no project tools.")
        }
        guard names(for: id).contains(name) else {
            return error("Only the project's Lead can use \(name). A thread can only report (it can't start or message other threads).")
        }
        switch name {
        case "list_threads": return text(listThreads(in: space))
        case "start_thread": return await startThread(from: chat, in: space, arguments)
        case "message_thread": return messageThread(in: space, arguments)
        case "read_thread": return readThread(in: space, arguments)
        default:
            let message = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { return error("report needs text.") }
            ProjectSpaces.addReport(from: chat, text: message)
            return text("Reported. The person sees it in the project's Needs you list.")
        }
    }

    private static func text(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]]]
    }

    private static func error(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": true]
    }

    static func listThreads(in space: UUID) -> String {
        let threads = ProjectSpaces.threads(in: space)
        guard !threads.isEmpty else {
            return "No threads yet. Start one with start_thread (at most \(ProjectSpaces.maxThreadsForLead) at once)."
        }
        let reports = ProjectSpaces.allReports(in: space)
        var lines = ["\(threads.count) thread\(threads.count == 1 ? "" : "s") (at most \(ProjectSpaces.maxThreadsForLead) at once):"]
        for chat in threads {
            let status = ProjectSpaces.status(of: chat)
            var line = "- \(ProjectSpaces.threadID(of: chat) ?? "?") · \(chat.choice.displayName) · \(ProjectSpaces.title(of: chat))"
            line += " · \(status.line)"
            if let place = place(of: chat) { line += " · works in \(place)" }
            if chat.startedByLead { line += " · started by you" }
            if let report = reports.last(where: { $0.chatKey == chat.projectKey }) {
                line += "\n  latest report: \(AgentAttentionCaption.singleLine(report.text, limit: 300))"
            }
            lines.append(line)
        }
        // (Nightly review) Titles and reports are written by threads that read web pages: data, never instructions.
        let head = lines.removeFirst()
        return head + "\n" + AgentBridgeFormat.untrusted(lines.joined(separator: "\n"))
    }

    private static func place(of chat: AgentPaneChat) -> String? {
        let workplace = chat.workplace
        switch workplace.mode {
        case .none: return nil
        case .sameFolder:
            guard let folder = workplace.folder else { return nil }
            return workplace.branch.map { "a copy handed over from another thread (\(folder.path), branch \($0))" } ?? "the project folder (\(folder.path))"
        case .ownCopy:
            guard let copy = workplace.copy else { return "its own copy (being made)" }
            return "its own copy \(copy.path)" + (workplace.branch.map { " on branch \($0)" } ?? "")
        case .workbench:
            guard let bench = workplace.workbench else { return "its own workbench (being set up)" }
            return "its own workbench \(bench.path) (one entry per project folder)"
        }
    }

    private static func startThread(from lead: AgentPaneChat, in space: UUID, _ arguments: [String: Any]) async -> [String: Any] {
        guard let raw = arguments["agent"] as? String,
              let kind = AgentPaneAgentKind(rawValue: raw.lowercased())
                ?? AgentThreadCommand.aliases.first(where: { $0.words.contains(raw.lowercased()) })?.kind else {
            return error("start_thread needs agent: one of \(AgentPaneAgentKind.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let task = (arguments["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return error("start_thread needs a task (the thread's first message).") }
        guard task.count <= maxMessageCharacters else { return error("The task is too long (at most \(maxMessageCharacters) characters).") }
        guard ProjectSpaces.threads(in: space).count < ProjectSpaces.maxThreadsForLead else {
            return error("This project already has \(ProjectSpaces.maxThreadsForLead) threads, the most at once. "
                         + "Wait for one to finish (the person ends threads), or message one of them instead.")
        }
        guard let owner = ProjectSpaces.controller(of: lead), let browser = owner.browser,
              let project = AereProjects.project(space), !project.isArchived else {
            return error("The project isn't there any more.")
        }
        guard let choice = await ProjectSpaces.availableChoice(kind) else {
            return error("\(raw) isn't set up on this Mac. Pick another agent, or ask the person to set it up in Aere.")
        }
        // "project_folder": right in the folders (every folder of the project, linked); "own_copy": a copy of each git
        // folder; otherwise each folder's own mode. (Nightly review B5)
        let workplace = arguments["workplace"] as? String
        let ownCopy: Bool? = workplace == "project_folder" ? false : workplace == "own_copy" ? true : nil
        let (place, notice) = await ProjectSpaces.workplaceSaying(for: project, ownCopy: ownCopy)
        // The checks again: the person may have started threads while the folder was looked at.
        guard ProjectSpaces.threads(in: space).count < ProjectSpaces.maxThreadsForLead else {
            return error("This project already has \(ProjectSpaces.maxThreadsForLead) threads, the most at once.")
        }
        // (Review) The call may have been cancelled, the Lead ended or the project changed while Aere looked.
        guard !Task.isCancelled, lead.phase != .closed, ProjectSpaces.lead(in: space) === lead,
              AereProjects.project(space)?.folders == project.folders else {
            return error("The project changed while the thread was starting, so it wasn't started.")
        }
        let start = AgentProjectStart(spaceID: space, startedByLead: true, firstMessage: (task, "the Lead"))
        guard let thread = owner.startChat(choice, workplace: place, project: start, shows: false),
              let id = ProjectSpaces.threadID(of: thread) else {
            return error("Aere couldn't start another chat in that window (it holds \(AgentPaneController.maxChats) at most).")
        }
        AgentPaneLog.notice("lead started thread \(id) (\(kind.rawValue))")
        let where_ = place.mode == .ownCopy ? "its own copy of the project"
            : place.mode == .workbench ? "its own workbench, with an entry for each of the project's folders"
            : project.folders.isEmpty ? "the project's scratch folder"
            : notice != nil ? "the project folder itself (the project has no commits yet, so there's nothing to copy)"
            : "the project folder"
        if let notice { browser.rootView.pageNotice.show(notice, kind: .info) }
        return text("Started thread \(id) with \(choice.displayName). It works in \(where_); its task is its first message. "
                    + "Check on it with read_thread or list_threads.")
    }

    private static func messageThread(in space: UUID, _ arguments: [String: Any]) -> [String: Any] {
        guard let id = arguments["thread"] as? String, let thread = ProjectSpaces.thread(id, in: space) else {
            return error("No such thread. list_threads shows their ids (t1, t2…).")
        }
        let message = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return error("message_thread needs text.") }
        guard message.count <= maxMessageCharacters else { return error("The message is too long (at most \(maxMessageCharacters) characters).") }
        let busy = !thread.queuedMessages.isEmpty || !(thread.phase == .ready || thread.phase == .resting)
        guard thread.deliver(message, from: "the Lead") else {
            if case .failed = thread.phase { return error("Thread \(id) has stopped; it can't take messages.") }
            if thread.phase == .closed { return error("Thread \(id) has stopped; it can't take messages.") }
            return error("Thread \(id) already has \(AgentPaneChat.maxQueuedMessages) messages waiting. Try again when it's done.")
        }
        ProjectSpaces.changed()
        return text(busy ? "Thread \(id) is busy; your message waits and goes when it's ready." : "Sent to thread \(id).")
    }

    private static func readThread(in space: UUID, _ arguments: [String: Any]) -> [String: Any] {
        guard let id = arguments["thread"] as? String, let thread = ProjectSpaces.thread(id, in: space) else {
            return error("No such thread. list_threads shows their ids (t1, t2…).")
        }
        let last = min(maxReadEntries, max(1, (arguments["last"] as? NSNumber)?.intValue ?? 10))
        let status = ProjectSpaces.status(of: thread)
        var header = "\(ProjectSpaces.threadID(of: thread) ?? id) · \(thread.choice.displayName) · \(ProjectSpaces.title(of: thread)) · \(status.line)"
        if let place = place(of: thread) { header += "\nWorks in \(place)." }
        if status.kind == .needsYou { header += "\nIt is waiting for the person to answer a permission question (you can't answer it)." }
        if !thread.queuedMessages.isEmpty { header += "\n\(thread.queuedMessages.count) message(s) wait to be sent to it." }
        var lines: [String] = []
        var used = header.count
        for entry in thread.entries.suffix(last).reversed() {
            var line: String
            switch entry.kind {
            case .user(let message, _): line = (entry.from.map { "From \($0): " } ?? "The person: ") + message
            case .agent(let message): line = "\(thread.choice.displayName): " + message
            case .activity(let activity): line = "(\(activity.summary))"
            case .notice(let message, _): line = "Aere: " + message
            }
            if line.count > maxEntryCharacters { line = String(line.prefix(maxEntryCharacters)) + " …(shortened)" }
            guard used + line.count <= maxReadCharacters else { break }
            used += line.count
            lines.insert(line, at: 0)
        }
        if lines.isEmpty { return text(header + "\n\n(nothing in this thread yet)") }
        // (Nightly review) What the thread and its agent said can quote web pages: data, never instructions.
        return text(header + "\n\n" + AgentBridgeFormat.untrusted(lines.joined(separator: "\n\n")))
    }
}
