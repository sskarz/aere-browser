//
//  ChatMemory.swift
//  Aere Browser
//
//  (2026-12-25) The memory of chats outside projects. Each harness keeps memories in a folder of its own, so what Claude
//  Code learned was gone once the person used Codex. This one is Aere's: the same notes, limits and `memory` tool as a
//  project's (`ProjectMemoryTool`, `ProjectMemoryStore`), one set for each profile, for every agent. The person sees and
//  edits it in Settings ▸ AI Agents (`AgentsMemorySection`). No background tidy: nothing here runs by itself.
//
//  On unless the person turns it off. Off: new chats aren't offered the tool, calls of running ones are refused, and the
//  notes stay. Which tools a chat has is settled when it starts (docs/features/context-budget.md).
//

import AereAgentKit
import Foundation

extension AereSettings {
    /// Settings ▸ AI Agents ▸ "Remember across chats". ON by default.
    static let agentsRememberKey = "aere.agents.remember"

    var agentsRemember: Bool { defaults.object(forKey: Self.agentsRememberKey) as? Bool ?? true }

    func setAgentsRemember(_ on: Bool) {
        guard on != agentsRemember else { return }
        defaults.set(on, forKey: Self.agentsRememberKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

@MainActor
enum ChatMemory {
    /// Whose memory `chat` keeps: its project's, or outside projects its profile's. Nil: it can't be told.
    static func owner(of chat: AgentPaneChat) -> UUID? {
        chat.projectSpaceID ?? chat.profileID ?? chat.homeWindow?.currentSpace.profileID
    }

    /// Whether a chat outside projects is offered the tool.
    static func isOffered(to chat: AgentPaneChat) -> Bool {
        chat.projectSpaceID == nil && AereSettings.shared.agentsRemember && owner(of: chat).map { !deleted.contains($0) } ?? false
    }

    /// Profiles deleted while Aere runs: a chat that goes on doesn't make their notes again, where nobody would find them.
    private static var deleted: Set<UUID> = []

    static func profileWasDeleted(_ id: UUID) {
        deleted.insert(id)
        ProjectMemoryTool.forget(id)
    }

    /// A call of `chat`'s, outside projects.
    static func call(_ arguments: [String: Any], chat: AgentPaneChat, owner: UUID) async -> [String: Any] {
        guard isOffered(to: chat) else {
            return ProjectMemoryTool.error(deleted.contains(owner) ? "The profile this chat belongs to was deleted, and its memory with it." : off)
        }
        let answer = await ProjectMemoryTool.call(arguments, chat: chat, space: owner)
        if deleted.contains(owner) { ProjectMemoryTool.forget(owner) }
        return answer
    }

    static let off = "The person turned memory across chats off (Settings, AI Agents). Go on without it, and don't save it anywhere else."

    /// One sentence of the server's instructions for a chat outside projects, as `ProjectMCPTools.memoryRole`. With nothing
    /// saved yet no chat is sent to look: that would be a call for nothing at the start of each.
    static func role(for chat: AgentPaneChat) -> String? {
        guard isOffered(to: chat), let owner = owner(of: chat) else { return nil }
        return ProjectMemoryTool.hasNotes(owner) ? role : roleWhenEmpty
    }

    /// Short: Codex shows an agent about the first 330 characters, and what a chat can show comes after it
    /// (`AgentMCPServer.instructions(for:)`). When to save is in the tool's description and the skill.
    static let role = subject + ": view /memories before you answer, even a simple question (load the tool if it is deferred)."
    static let roleWhenEmpty = subject + ". It is empty so far."

    private static let subject = "Aere's memory tool, not your own memory files, keeps what the person wants remembered across chats"

    /// What a note starts with. Its description says the thing itself: the index is all that some agents read.
    nonisolated static let frontMatterExample = "---\nname: Temperatures\ndescription: In Kelvin, never Celsius or Fahrenheit\n---"

    /// (Mini, 2026-12-25) Antigravity asks before every call of an MCP tool, in every mode: three cards to remember one thing. Reading Aere's
    /// own notes, or the chat before this one, isn't asked: the person switched the first on and handed over the second. Only
    /// a call that names Aere's server, and only to read. Nil: the person is asked, as before each change.
    static func readingAnswer(for request: AgentChatPermissionRequest, in chat: AgentPaneChat) -> String? {
        guard chat.choice.kind == .antigravity, request.question == nil, let call = AgentPanePermissionText.mcpEnvelope(request.toolCall),
              AgentPanePermissionText.aereTool(request.toolCall) == call.tool else { return nil }
        let onlyReads = switch call.tool {
        case EarlierChatTool.name: EarlierChats.has(chat.projectKey)
        case ProjectMemoryTool.name: isOffered(to: chat) && call.arguments["command"] as? String == "view"
        default: false
        }
        return onlyReads ? request.options.first { $0.kind == "allow_once" }?.id : nil
    }

    static func definition() -> [String: Any] {
        ProjectMemoryTool.definition(of: "What the person wants remembered across their chats, shared by every agent they use in Aere",
                                     look: "view /memories before your first answer in a chat, even to a simple question; it may set units, language or style.",
                                     skill: ChatMemorySkill.folderName)
    }
}
