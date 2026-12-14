//
//  ProjectSkill.swift
//  Aere Browser
//
//  (Project Spaces, step 3, 2026-12-13) The "Aere projects" skill: a `SKILL.md` (agent skill format) that tells an
//  agent how a project's tools work (the Lead's list/start/message/read and every thread's `report`). Aere writes it
//  to the agent's own skills folder when a project gets a Lead with that agent, next to the "aere" skill Connect
//  writes, and rewrites it only when its text changed. It holds no key and changes no setting: the agent reads it like
//  any other skill (owner rule: Aere provides UI, skill and MCP, never changes how a harness behaves).
//

import Foundation

nonisolated enum ProjectSkill {
    static let folderName = "aere-projects"
    /// (Tests) The home folder the skill goes under, instead of the real one.
    nonisolated(unsafe) static var homeOverride: URL?

    /// The skills folder of `kind` under the home folder (nil: Aere doesn't know where that agent reads skills).
    static func relativeFolder(for kind: AgentPaneAgentKind) -> String? {
        switch kind {
        case .claude: ".claude/skills/\(folderName)"
        case .codex: ".agents/skills/\(folderName)"
        case .antigravity: ".gemini/skills/\(folderName)"
        case .copilot: nil
        case .opencode: ".config/opencode/skills/\(folderName)"
        }
    }

    static let text = """
    ---
    name: aere-projects
    description: Work as the Lead (or a thread) of an Aere project. Use when Aere's MCP server offers list_threads, start_thread, message_thread, read_thread or report, to split a project's work across several agents and report back to the person.
    ---

    # Aere projects

    In Aere, a Space with a folder is a project. Each agent chat in it is a **thread**. One chat may be the project's **Lead**: it plans the work and hands parts of it to threads. The person sees every thread in Aere's sidebar, with its state and the tabs it opened, and answers every permission question themselves.

    ## If you are the Lead (you have start_thread)

    - `list_threads`: the threads, their ids (t1, t2…), state, where each works and its latest report.
    - `start_thread(agent, task, workplace?)`: starts another agent on a self-contained task. Each folder works the way the person set it up (its own copy, a worktree on its own branch, or the folder itself); `workplace` `own_copy` or `project_folder` overrides that. Write the task so it can be done without this conversation: goal, files, how to check it, and to call `report` when done.
    - `message_thread(thread, text)`: a follow-up. It shows as "From the Lead". A busy thread gets it when it's ready.
    - `read_thread(thread, last?)`: the thread's latest messages, to check its progress.
    - `report(text)`: tell the person something (it goes to the project's Needs you list).

    Good habits: start few threads (there's a limit, and each costs the person's attention and their Mac's memory); give each one a clear, separate piece of work so they don't edit the same files; check on them with `read_thread` rather than repeating instructions; you can't answer a thread's permission questions, so tell the person when one waits. Threads' branches are theirs: the person decides what gets merged.

    ## If you are a thread (you only have report)

    Do your task. When you finish, get blocked, or need a decision, call `report` with one or two sentences: what you did, where (branch or files), and what's next. You can't start or message other threads.

    """

    /// Writes the skill for `kind` under `home` unless it's already there with this text. Returns where (nil: none).
    @discardableResult
    static func install(for kind: AgentPaneAgentKind, home given: URL? = nil) -> String? {
        let home = given ?? homeOverride ?? FileManager.default.homeDirectoryForCurrentUser
        guard let relative = relativeFolder(for: kind) else { return nil }
        let file = home.appendingPathComponent(relative, isDirectory: true).appendingPathComponent("SKILL.md")
        let existing = try? String(contentsOf: file, encoding: .utf8)
        if existing == text { return file.path }
        // (Review) Only Aere's own skill is replaced; a file someone else wrote there is kept (with a backup).
        let ours = existing?.hasPrefix("---\nname: aere-projects\n") ?? true
        do {
            // (Review) `write` makes the folders itself, below home only (a symlinked skills folder can't lead out).
            try AgentConnectFiles.write(Data(text.utf8), to: file, home: home, backup: !ours, insideHome: true)
            return file.path
        } catch {
            AgentPaneLog.notice("couldn't write the Aere projects skill for \(kind.rawValue): \(error.localizedDescription)")
            return nil
        }
    }
}
