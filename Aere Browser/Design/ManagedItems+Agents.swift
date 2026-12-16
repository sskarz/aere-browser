//
//  ManagedItems+Agents.swift
//  Aere Browser
//
//  (Managing things) What the Agents side and Settings ▸ AI Agents hold. The gaps are part 5 of the audit.
//

nonisolated extension ManagedItems {
    static let agents: [ManagedItem] = [
        .init(
            name: "Project",
            found: "The Agents side of the sidebar.",
            made: "The + beside Projects, the Command Bar, or File ▸ New Project.",
            opened: "Click its row.",
            renamed: "Rename… on right-click.",
            closed: "The × on its page.",
            removed: "Delete Project… on right-click or in its ··· menu, after a sheet that lists what goes.",
            removal: .undo,
            sources: [.table("projects"), .row("ProjectRow")],
            gaps: [
                .init(need: .remove, part: 5, auditRow: "Project / thread delete"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Thread",
            found: "Its project’s threads list, and under the project in the sidebar.",
            made: "+ in the threads list, or the coordinator starts one.",
            opened: "Click its row.",
            renamed: "Rename… on right-click, or its name in the header.",
            closed: "⌘[ goes back to the coordinator.",
            removed: "Delete Thread… on right-click, and in the ⋯ of an open thread.",
            removal: .undo,
            sources: [.row("ProjectTabRowView"), .row("ProjectThreadsModel.Row"), .row("ProjectThreadsRowView")],
            gaps: [
                .init(need: .close, part: 5, auditRow: "Project thread ⌘W"),
                .init(need: .menu, part: 5, auditRow: "Thread menu"),
                .init(need: .rename, part: 5, auditRow: "Thread rename"),
                .init(need: .remove, part: 5, auditRow: "Project / thread delete"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Coordinator chat",
            found: "Its project’s page.",
            made: "The first message on a project’s page.",
            opened: "Open the project.",
            renamed: nil,
            closed: "The × on the project’s page.",
            removed: "Only with its project.",
            removal: .undo,
            sources: [],
            noSource: "One for each project, shown as the project’s page and saved in a file.",
            noRow: "It is the project’s page, and the project has the row.",
            gaps: [
                .init(need: .remove, part: 5, auditRow: "Coordinator chat")
            ]
        ),
        .init(
            name: "Agent chat",
            found: "Chats on the Agents side; Recent and History in the agent pane.",
            made: "New chat, on the Agents side or in the pane.",
            opened: "Click its row.",
            renamed: nil,
            closed: "⌘W, or Close Chat on right-click. ⇧⌘T opens it again.",
            removed: "Delete Chat… on right-click on the Agents side.",
            removal: .undo,
            sources: [.row("ChatRow"), .row("AgentPaneRecentRow")],
            gaps: [
                .init(need: .rename, part: 5, auditRow: "Plain chat rename"),
                .init(need: .menu, part: 5, auditRow: "Recent chats / History menu"),
                .init(need: .open, part: 5, auditRow: "\"New chat ⌘N\" label"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Agent chat shown as a tab",
            found: "The tab list, while the chat fills the page.",
            made: "Opening an agent chat as a page.",
            opened: "Click its row.",
            renamed: nil,
            closed: "⌘W, the × on its row, or Close Chat on right-click.",
            removed: "Closing it takes the row away; the chat stays in Recent. Delete Chat… on right-click deletes the chat too.",
            removal: .nothingLost(because: "The chat is still in Recent and History."),
            sources: [.sidebarRow("agentChat"), .row("AgentChatRowView")],
            gaps: [
                .init(need: .keys, part: 2, auditRow: "Sidebar rows")
            ]
        ),
        .init(
            name: "Report of a thread",
            found: "The coordinator’s chat. The sidebar’s inbox is hidden.",
            made: "A thread sends one when it has something to say.",
            opened: "Click its card; its thread opens.",
            renamed: nil,
            closed: nil,
            removed: "Only with its project.",
            removal: .undo,
            sources: [],
            noSource: "Saved in a file beside the project’s chats.",
            noRow: "It is a card in the coordinator’s chat.",
            gaps: [
                .init(need: .find, part: 5, auditRow: "Inbox"),
                .init(need: .remove, part: 5, auditRow: "Inbox")
            ]
        ),
        .init(
            name: "Artifact",
            found: "The Library under Artifacts; its card in the chat that made it.",
            made: "An agent makes it, or Duplicate on another one.",
            opened: "Click its card, or Open in Tab on right-click.",
            renamed: "Rename in its own ··· menu.",
            closed: "⌘W in its tab, or the × on the viewer.",
            removed: "Delete artifact… on right-click, or Delete Artifact… in its ··· menu.",
            removal: .undo,
            sources: [.table("artifacts"), .library("artifacts"), .row("ArtifactCardRow"), .row("ArtifactGridRowView")],
            gaps: [
                .init(need: .rename, part: 5, auditRow: "Artifacts"),
                .init(need: .menu, part: 5, auditRow: "Artifacts"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Version of an artifact",
            found: "The version menu on the artifact.",
            made: "Every change an agent makes.",
            opened: "Pick it in the menu.",
            renamed: nil,
            closed: nil,
            removed: "Only with its artifact, or when there are too many.",
            removal: .confirm(because: "Nothing else has what that version said."),
            sources: [.table("artifact_versions")],
            noRow: "It is a line in a menu.",
            gaps: [
                .init(need: .remove, part: 5, auditRow: "Artifact versions")
            ]
        ),
        .init(
            name: "Comment on an artifact",
            found: "A pin on the artifact, and the list beside it.",
            made: "Comment, then click a place on the artifact.",
            opened: "Click its row or its pin.",
            renamed: nil,
            closed: nil,
            removed: "× on its row; Clear takes them all.",
            removal: .undo,
            sources: [.table("artifact_comments"), .row("ArtifactCommentRowView"), .row("ArtifactCommentTray.Row")],
            gaps: [
                .init(need: .menu, part: 5, auditRow: "Agents side rows"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Folder of a project",
            found: "The project’s Context tab.",
            made: "+ Add, or drop a folder on the tab.",
            opened: "Show in Finder on right-click.",
            renamed: nil,
            closed: nil,
            removed: "Remove from project on right-click or in its ··· menu. The folder itself stays.",
            removal: .undo,
            sources: [.row("ProjectFolderRowView")],
            gaps: [
                .init(need: .undo, part: 5, auditRow: "Project folders, allowed-without-asking rules"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "What a project’s agents may do without asking",
            found: "The project’s Context tab.",
            made: "“Always allow in this project” when an agent asks.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row.",
            removal: .undo,
            sources: [.row("ProjectAllowedRowView")],
            gaps: [
                .init(need: .undo, part: 5, auditRow: "Project folders, allowed-without-asking rules"),
                .init(need: .menu, part: 5, auditRow: "Agents side rows"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Copy of a folder an agent worked in",
            found: "Nowhere, once the message about it is gone.",
            made: "Aere makes one for a thread, and keeps it when work in it wasn’t merged.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "By hand in Finder.",
            removal: .confirm(because: "Work in it that isn’t merged goes for good."),
            sources: [],
            noSource: "Folders in ~/.aere.",
            gaps: [
                .init(need: .find, part: 5, auditRow: "Own copies / kept copies (`~/.aere/copies`, `~/.aere/kept`)"),
                .init(need: .remove, part: 5, auditRow: "Own copies / kept copies (`~/.aere/copies`, `~/.aere/kept`)"),
                .init(need: .menu, part: 5, auditRow: "Own copies / kept copies (`~/.aere/copies`, `~/.aere/kept`)"),
                .init(need: .keys, part: 5, auditRow: "Own copies / kept copies (`~/.aere/copies`, `~/.aere/kept`)")
            ]
        ),
        .init(
            name: "Connection to an agent",
            found: "Settings ▸ AI Agents, “Your agents”.",
            made: "Connect, or Connect agents automatically.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Nothing in Aere takes it away.",
            removal: .confirm(because: "It changes the agent’s own settings file."),
            sources: [],
            noSource: "An entry in the agent’s own settings, with Aere’s skills beside it.",
            gaps: [
                .init(need: .remove, part: 5, auditRow: "Agent connections, Aere skills, MCP entry"),
                .init(need: .menu, part: 5, auditRow: "Agents side rows"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "ChatGPT sign-in",
            found: "Settings ▸ AI Agents, under Codex.",
            made: "Sign In.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Sign Out, pressed twice.",
            removal: .confirm(because: "You sign in again in the browser."),
            sources: [.row("AgentAccountsSectionView.Row")],
            noRow: "One line with one button, not a list.",
            gaps: [
                .init(need: .undo, part: 5, auditRow: "Activity log, ChatGPT sign-out")
            ]
        ),
        .init(
            name: "API key",
            found: "Settings ▸ AI Agents, “Your own keys”.",
            made: "Add a key.",
            opened: nil,
            renamed: "Change in its ⋯ menu.",
            closed: nil,
            removed: "Remove… in its ⋯ menu, then Remove.",
            removal: .confirm(because: "Aere can’t show the key again."),
            sources: [.row("KeyRow"), .row("KeyRowView")],
            gaps: [
                .init(need: .undo, part: 5, auditRow: "Site grants, API keys, allowed clients"),
                .init(need: .menu, part: 5, auditRow: "Site grants, API keys, allowed clients"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Site an agent may use",
            found: "Settings ▸ AI Agents, “Sites agents can use”.",
            made: "Allowing it when an agent asks, or Add.",
            opened: nil,
            renamed: "Its level and how long it lasts, on its row.",
            closed: nil,
            removed: "Remove on its row, pressed twice.",
            removal: .confirm(because: "Agents have to ask for the site again."),
            sources: [.table("agent_grants"), .row("AgentsSitesSection.Row")],
            gaps: [
                .init(need: .undo, part: 5, auditRow: "Site grants, API keys, allowed clients"),
                .init(need: .menu, part: 5, auditRow: "Site grants, API keys, allowed clients"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Agent that connects without asking",
            found: "Settings ▸ AI Agents, “Agents that connect without asking”.",
            made: "“Always” when one asks to connect.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Forget on its row, at once.",
            removal: .confirm(because: "It has to ask again the next time."),
            sources: [.row("AgentsAllowedClientsSection.Row")],
            gaps: [
                .init(need: .undo, part: 5, auditRow: "Site grants, API keys, allowed clients"),
                .init(need: .menu, part: 5, auditRow: "Site grants, API keys, allowed clients"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Agent at work",
            found: "Settings ▸ AI Agents, “Running now”; a line in the agent pane.",
            made: "An agent connects to Aere.",
            opened: "Watch on its line.",
            renamed: nil,
            closed: nil,
            removed: "Stop on its line; Revoke takes back what it was allowed to do.",
            removal: .nothingLost(because: "The agent can connect again."),
            sources: [.row("AgentsActiveSessionsSection.Row"), .row("AgentPaneExternalRow")],
            gaps: [
                .init(need: .menu, part: 5, auditRow: "Agents side rows"),
                .init(need: .keys, part: 5, auditRow: "Agents side rows")
            ]
        ),
        .init(
            name: "Activity log",
            found: "Settings ▸ AI Agents, “Activity log”.",
            made: "Aere writes down what agents do.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Clear all, pressed twice.",
            removal: .confirm(because: "Nothing else has what agents did."),
            sources: [.table("agent_audit")],
            noRow: "A record: it goes as a whole, never a line at a time.",
            gaps: [
                .init(need: .undo, part: 5, auditRow: "Activity log, ChatGPT sign-out")
            ]
        ),
    ]
}
