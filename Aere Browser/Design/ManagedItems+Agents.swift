//
//  ManagedItems+Agents.swift
//  Aere Browser
//
//  (Managing things) What the Agents side and Settings ▸ AI Agents hold. (Part 5 of the audit closed the gaps but one.)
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
            removed: "Delete Project… on right-click or in its ··· menu, or ⌫: at once, or after a sheet that lists what goes when Undo can’t bring it all back.",
            removal: .undo,
            sources: [.table("projects"), .row("ProjectRow")]
        ),
        .init(
            name: "Thread",
            found: "Its project’s threads list, and under the project in the sidebar.",
            made: "+ in the threads list, or the coordinator starts one.",
            opened: "Click its row.",
            renamed: "Rename… on right-click or Return: its name is typed over in the list or the header.",
            closed: "⌘W, ⌘[ or Close Thread goes back to the coordinator.",
            removed: "Delete Thread on right-click and in the ⋯ of an open thread, or ⌫.",
            removal: .undo,
            sources: [.row("ProjectTabRowView"), .row("ProjectThreadsModel.Row"), .row("ProjectThreadsRowView")]
        ),
        .init(
            name: "Coordinator chat",
            found: "Its project’s page.",
            made: "The first message on a project’s page.",
            opened: "Open the project.",
            renamed: nil,
            closed: "The × on the project’s page.",
            removed: "Start a New Coordinator Chat in the project’s menu, or with its project.",
            removal: .undo,
            sources: [],
            noSource: "One for each project, shown as the project’s page and saved in a file.",
            noRow: "It is the project’s page, and the project has the row."
        ),
        .init(
            name: "Agent chat",
            found: "Chats on the Agents side; Recent and History in the agent pane.",
            made: "New chat, on the Agents side or in the pane.",
            opened: "Click its row.",
            renamed: "Rename Chat… on right-click, or Return.",
            closed: "⌘W, or Close Chat on right-click. ⇧⌘T opens it again.",
            removed: "Delete Chat on right-click, on the Agents side and in Recent and History, or ⌫.",
            removal: .undo,
            sources: [.row("ChatRow"), .row("AgentPaneRecentRow")]
        ),
        .init(
            name: "Agent chat shown as a tab",
            found: "The tab list, while the chat fills the page.",
            made: "Opening an agent chat as a page.",
            opened: "Click its row.",
            renamed: "Rename Chat… on right-click.",
            closed: "⌘W, the × on its row, or Close Chat on right-click.",
            removed: "Closing it takes the row away; the chat stays in Recent. Delete Chat… on right-click deletes the chat too.",
            removal: .nothingLost(because: "The chat is still in Recent and History."),
            sources: [.sidebarRow("agentChat"), .row("AgentChatRowView")]
        ),
        .init(
            name: "Report of a thread",
            found: "The coordinator’s chat.",
            made: "A thread sends one when it has something to say.",
            opened: "Click its card; its thread opens.",
            renamed: nil,
            closed: nil,
            removed: "With its thread or its project; Undo brings it back.",
            removal: .undo,
            sources: [],
            noSource: "Saved in a file beside the project’s chats.",
            noRow: "It is a card in the coordinator’s chat."
        ),
        .init(
            name: "Artifact",
            found: "The Library under Artifacts; its card in the chat that made it.",
            made: "An agent makes it, or Duplicate on another one.",
            opened: "Click its card, or Open in Tab on right-click.",
            renamed: "Rename… on right-click and in its own ··· menu.",
            closed: "⌘W in its tab, or the × on the viewer.",
            removed: "Delete Artifact on right-click and in its ··· menu, or ⌫.",
            removal: .undo,
            sources: [.table("artifacts"), .library("artifacts"), .row("ArtifactCardRow"), .row("ArtifactGridRowView")]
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
            removed: "× on its row, Remove Comment on right-click, or ⌫; Clear takes them all.",
            removal: .undo,
            sources: [.table("artifact_comments"), .row("ArtifactCommentRowView"), .row("ArtifactCommentTray.Row")]
        ),
        .init(
            name: "Folder of a project",
            found: "The list in the project’s Context tab, and Folders in its settings.",
            made: "+ in the Context tab, Add… in the settings, or drop a folder on the tab.",
            opened: "Show in Finder on right-click.",
            renamed: nil,
            closed: nil,
            removed: "Remove from Project on right-click or in its ··· menu, or ⌫. The folder itself stays.",
            removal: .undo,
            sources: [.row("ProjectFolderRowView"), .row("ProjectContextListRowView")]
        ),
        .init(
            name: "Instructions of a project",
            found: "At the top of the project’s Context tab.",
            made: "Click there: the project’s settings open, with a box to write them in.",
            opened: "Click them: they open in the project’s settings.",
            renamed: nil,
            closed: nil,
            removed: "Delete Instructions on right-click, or ⌫. They go with their project.",
            removal: .undo,
            sources: [],
            noSource: "Kept in a file beside the project’s kit, and shown as a sheet at the top of the Context tab (`ProjectInstructionsSheetView`)."
        ),
        .init(
            name: "Plugin of a project (tools and skills from a marketplace)",
            found: "Its picture in the project’s Context tab, and Tools and skills in the project’s settings.",
            made: "Marketplace in either: pick one, then Add to Project.",
            opened: "Click it, or Details… on right-click or in its ··· menu: what is in it, its keys, and Update when there is a new version.",
            renamed: nil,
            closed: nil,
            removed: "Remove from Project on right-click or in its ··· menu, or ⌫. Its keys leave the Keychain with it, and it goes with its project. Turn Off keeps it.",
            removal: .undo,
            sources: [.row("ProjectPluginRowView")]
        ),
        .init(
            name: "Marketplace the person added",
            found: "Marketplaces… in the marketplace.",
            made: "Another Marketplace… in that menu takes a GitHub repository.",
            opened: "Pick it in that menu: only its plugins show.",
            renamed: nil,
            closed: nil,
            removed: "Remove owner/name in that menu. What projects have from it stays.",
            removal: .undo,
            sources: [],
            noSource: "Kept in marketplaces.json beside the projects’ kits; a line of the marketplace’s menu.",
            noRow: "It is a line of a menu."
        ),
        .init(
            name: "Tool of a project (an MCP server only its chats use)",
            found: "Its picture in the project’s Context tab, and Tools and skills in the project’s settings.",
            made: "+ in the Context tab, or the marketplace, then Your Own Tool…: Set Up a Tool… takes its name, the command it runs or its web address, and its keys. Move Here takes one from the agents’ own settings.",
            opened: "Click it, or Edit… on right-click or in its ··· menu: it opens in the tool card.",
            renamed: "In the tool card.",
            closed: nil,
            removed: "Remove from Project on right-click or in its ··· menu, or ⌫. Its keys leave the Keychain with it, and it goes with its project. Turn Off keeps it. One that was moved here can move back.",
            removal: .undo,
            sources: [.row("ProjectToolRowView")]
        ),
        .init(
            name: "Sign-in to a tool of a project",
            found: "On the row of the tool, or of the plugin that brought it, in the project’s settings: “signed in”, or a Sign In button. In the Context tab a red mark on its picture leads there.",
            made: "Sign In on the row, or Add and Sign In in the tool card: the service’s own page opens in a tab. Each project has its own.",
            opened: nil,
            renamed: "Sign In Again… on right-click or in its ··· menu, for another account.",
            closed: nil,
            removed: "Sign Out on right-click or in its ··· menu; Cancel on the row stops one that is under way. It also goes with the tool, with its project, and when the tool gets another address.",
            removal: .nothingLost(because: "Signing in again brings it back."),
            sources: [],
            noSource: "It is kept in the Keychain and shows as a part of its tool’s row.",
            noRow: "It is a part of its tool’s row, whose menu and keys are the tool’s."
        ),
        .init(
            name: "Skill of a project (one only its chats use)",
            found: "Its picture in the project’s Context tab, and Tools and skills in the project’s settings.",
            made: "+ in the Context tab, or the marketplace, then Skill Folder…: pick the folder that holds its SKILL.md.",
            opened: "Click it, or Open on right-click or in its ··· menu: its SKILL.md opens in your editor. Show in Finder shows its files.",
            renamed: "By the name in its SKILL.md.",
            closed: nil,
            removed: "Remove from Project on right-click or in its ··· menu, or ⌫: it goes to the Trash, and for good with its project. Turn Off keeps it.",
            removal: .undo,
            sources: [.row("ProjectSkillRowView")]
        ),
        .init(
            name: "What a project’s agents may do without asking",
            found: "Allowed in the project’s settings.",
            made: "“Always allow in this project” when an agent asks.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row, Remove Permission on right-click, or ⌫.",
            removal: .undo,
            sources: [.row("ProjectAllowedRowView")]
        ),
        .init(
            name: "Note in a project’s memory",
            found: "The list in the project’s Context tab, and Memory in its settings (the index first, then the notes).",
            made: "+ in the Context tab or New Note in the settings, or an agent of the project saves one with its memory tool.",
            opened: "Click its row, Open on right-click, or ⌘↓: it opens in the note card.",
            renamed: "Rename… on right-click, or Return.",
            closed: nil,
            removed: "× on its row, Delete Note on right-click, or ⌫ (the index can only be shortened). “Forget…” in the settings removes them all after asking, and the memory goes with its project.",
            removal: .undo,
            sources: [.row("ProjectMemoryRowView")]
        ),
        .init(
            name: "Note agents remember across chats",
            found: "Settings ▸ AI Agents ▸ What agents can do, “N notes ›” beside “Remember across chats” (the index first, then the notes).",
            made: "New Note… there, or an agent in a chat outside projects saves one with its memory tool.",
            opened: "Click its row, Open on right-click, or ⌘↓: it opens in the note card.",
            renamed: "Rename… on right-click, or Return.",
            closed: nil,
            removed: "× on its row, Delete Note on right-click, or ⌫ (the index can only be shortened). “Forget Everything…” removes them all after asking, and the notes go with their profile.",
            removal: .undo,
            sources: [],
            noSource: "Kept as files beside the projects’ memories, and shown with the same row as a project’s notes (`ProjectMemoryRowView`)."
        ),
        .init(
            name: "Copy of a folder an agent worked in",
            found: "Settings ▸ AI Agents ▸ More, “Saved copies”.",
            made: "Aere makes one for a thread, and keeps it when work in it wasn’t merged.",
            opened: "Show in Finder on its row, on right-click, or Return.",
            renamed: nil,
            closed: nil,
            removed: "Remove… on its row, on right-click, or ⌫: it goes to the Trash.",
            removal: .confirm(because: "Files and commits that are only in it are nowhere else."),
            sources: [.row("AgentsCopiesSection.Row")]
        ),
        .init(
            name: "Connection to an agent",
            found: "Settings ▸ AI Agents, “Your agents”.",
            made: "Connect, or Connect agents automatically.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Disconnect… in its ⋯ menu, on right-click, or ⌫; Remove What Aere Added… when only part of it is left.",
            removal: .confirm(because: "The agent’s key is thrown away and what it is doing in Aere from outside stops."),
            sources: [],
            noSource: "An entry in the agent’s own settings, with Aere’s skills beside it."
        ),
        .init(
            name: "Agent's MCP server",
            found: "Settings ▸ AI Agents, “Tools & skills” on the agent's row (or /mcp in its chat).",
            made: "+ Add a server…: it shows what it runs, then the agent's own command adds it.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Remove on its line, Remove… on right-click, or ⌫, then Remove. One from the person's account or a plugin says where it is removed instead.",
            removal: .confirm(because: "It lives in the agent's own settings: the agent's own command removes it, and only adding it again brings it back."),
            sources: [],
            noSource: "In the agent's own settings, read and changed through its own command line (or its config file)."
        ),
        .init(
            name: "Agent's skill",
            found: "Settings ▸ AI Agents, “Tools & skills” on the agent's row.",
            made: "Add a skill… copies a folder with a SKILL.md into the agent's skills folder.",
            opened: "Show in Finder, Return or a double-click.",
            renamed: nil,
            closed: nil,
            removed: "Move to Trash on its line or on right-click, or ⌫. Aere's own skill goes with Disconnect.",
            removal: .undo,
            sources: [],
            noSource: "A folder in the agent's own skills folder."
        ),
        .init(
            name: "ChatGPT sign-in",
            found: "Settings ▸ AI Agents, under Codex.",
            made: "Sign In.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Sign Out…, then Sign Out.",
            removal: .confirm(because: "You sign in again in the browser."),
            sources: [.row("AgentAccountsSectionView.Row")],
            noRow: "One line with one button, not a list."
        ),
        .init(
            name: "OpenCode account",
            found: "Settings ▸ AI Agents, under OpenCode.",
            made: "Add account… on OpenCode's row.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Sign Out… on its line, on right-click, or ⌫.",
            removal: .confirm(because: "You sign in again in the browser."),
            sources: [.row("OpenCodeAccountsView.Row")]
        ),
        .init(
            name: "API key",
            found: "Settings ▸ AI Agents, “Your own keys”.",
            made: "Add a key.",
            opened: nil,
            renamed: "Change in its ⋯ menu.",
            closed: nil,
            removed: "Remove… in its ⋯ menu, on right-click, or ⌫.",
            removal: .confirm(because: "Aere can’t show the key again."),
            sources: [.row("KeyRow"), .row("KeyRowView")]
        ),
        .init(
            name: "Site an agent may use",
            found: "Settings ▸ AI Agents, “Sites agents can use”.",
            made: "Allowing it when an agent asks, or Add.",
            opened: nil,
            renamed: "Its level and how long it lasts, on its row.",
            closed: nil,
            removed: "Remove… on its row, on right-click, or ⌫.",
            removal: .confirm(because: "Agents have to ask for the site again."),
            sources: [.table("agent_grants"), .row("AgentsSitesSection.Row")]
        ),
        .init(
            name: "Agent that connects without asking",
            found: "Settings ▸ AI Agents, “Agents that connect without asking”.",
            made: "“Always” when one asks to connect.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Forget… on its row, on right-click, or ⌫.",
            removal: .confirm(because: "It has to ask again the next time."),
            sources: [.row("AgentsAllowedClientsSection.Row")]
        ),
        .init(
            name: "Agent at work",
            found: "Settings ▸ AI Agents, “Running now”; a line in the agent pane.",
            made: "An agent connects to Aere.",
            opened: "Watch on its line.",
            renamed: nil,
            closed: nil,
            removed: "Stop on its line; Revoke takes back what it was allowed to do. Both on right-click, or ⌫.",
            removal: .nothingLost(because: "The agent can connect again."),
            sources: [.row("AgentsActiveSessionsSection.Row"), .row("AgentPaneExternalRow")]
        ),
        .init(
            name: "Another Mac",
            found: "Settings ▸ Your Machines; its name on the Agents side of the sidebar, over its projects.",
            made: "Connect in Settings ▸ Your Machines, open on both Macs. A machine that isn’t found: Use an Address… there.",
            opened: "Click one of its projects or chats in the sidebar.",
            renamed: "Rename… in its Options menu, or on right-click in the sidebar.",
            closed: "⌘W or ⌘[ on its project’s page.",
            removed: "Remove… in its Options menu, or on right-click in the sidebar.",
            removal: .confirm(because: "It has to be connected again. Macs that were connected with Connect forget each other; projects and chats stay where they are."),
            sources: [],
            noSource: "Kept in this Mac’s settings; its rows are the ones every Settings page has.",
            noRow: "Its row has an Options menu, and the same menu is on right-click in the sidebar."
        ),
        .init(
            name: "Project on another machine",
            found: "The Agents side of the sidebar, under the machine’s name.",
            made: "New Project… with that machine picked, or the + at its name.",
            opened: "Click it.",
            renamed: "Rename… on right-click.",
            closed: "⌘W or ⌘[ on its page.",
            removed: "Remove Project… on right-click.",
            removal: .confirm(because: "Its chats and its threads’ own copies go from that machine. The folder and its branches stay."),
            sources: [],
            noSource: "Kept on that machine; its row is the one projects on this Mac have.",
            noRow: "Its menu is on right-click in the sidebar."
        ),
        .init(
            name: "Mac that may open this one’s projects",
            found: "Settings ▸ Your Machines, “Can Open This Mac”.",
            made: "It asks, and you press Allow.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Remove… on its row.",
            removal: .confirm(because: "It is cut off at once and has to be allowed again."),
            sources: [],
            noSource: "Kept in this Mac’s settings; its rows are the ones every Settings page has.",
            noRow: "A line with one button."
        ),
        .init(
            name: "Activity log",
            found: "Settings ▸ AI Agents, “Activity log”.",
            made: "Aere writes down what agents do.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Clear all…, then Clear.",
            removal: .confirm(because: "Nothing else has what agents did."),
            sources: [.table("agent_audit")],
            noRow: "A record: it goes as a whole, never a line at a time."
        ),
    ]
}
