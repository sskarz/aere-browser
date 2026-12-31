//
//  ManagedItems+NotManaged.swift
//  Aere Browser
//
//  (Managing things) The tables and row types that are not something a person manages, each with the reason.
//

nonisolated extension ManagedItems {
    static let notManagedTables: [NotManaged] = [
        .init(source: .table("sidebar_items"), reason: "The order of the sidebar: one line for each tab, folder, note and Sketchbook, which have their own entries."),
        .init(source: .table("windows"), reason: "Which windows were open, to open them again at launch. Closing a window takes its line away."),
        .init(source: .table("meta"), reason: "Aere’s own notes about its data file."),
        .init(source: .table("history_fts"), reason: "The search index of History. A page’s words go with the page."),
        .init(source: .table("notes_fts"), reason: "The search index of notes. A note’s words go with the note."),
        .init(source: .table("sync_records"), reason: "What this Mac and the person’s iCloud last agreed on. The tabs, Spaces and settings in it have their own entries. What is open on the other devices is theirs: it goes when it is closed there, or with Open tabs in Settings ▸ Sync, and is in no backup. Delete… there clears all of it."),
        .init(source: .table("sync_state"), reason: "Whether sync is on, and where it left off. Settings ▸ Sync changes it."),
        .init(source: .table("privacy_report"), reason: "Counts of blocked trackers, kept 30 days. They go with Clear History… and Forget This Site."),
    ]

    static let notManagedRows: [NotManaged] = [
        .init(source: .row("ProjectAgentItemRowView"), reason: "A switch for this project. The plugin, server or skill itself is the agent’s (Agent's plugin, Agent's MCP server, Agent's skill, command or helper agent)."),
        .init(source: .row("RemoteSettingsKitRow"), reason: "A plugin, tool, skill, or agent item inside a remote Mac’s project settings card. It is hosted on that Mac and toggled or removed there."),
        .init(source: .row("ProjectMovableToolRowView"), reason: "An agent’s own server in the “Add a tool” card, to move into the project. The server itself is the agent’s (Agent's MCP server)."),
        .init(source: .row("SettingsRowView"), reason: "A line of Settings: a setting with its switch, menu or button."),
        .init(source: .row("ProjectModelsView.Row"), reason: "A setting of the project: the coordinator’s model or the threads’, changed from its button’s menu."),
        .init(source: .row("RemoteFolderRow"), reason: "A folder on another machine, to work in. The folder is that machine’s own."),
        .init(source: .row("RemotePlaceTile"), reason: "A choice of the New project sheet: which machine. The machine has its own entry (Another Mac)."),
        .init(source: .row("AgentPaneRowView"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneUserRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneAgentRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneActivityRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneMediaTile"), reason: "A picture, video or sound in a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneNoticeRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneCardRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPanePermissionHistoryRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentQuestionArtifactRow"), reason: "A linked artifact chip inside a question card. The artifact has its own entry."),
        .init(source: .row("AwaySummaryRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AwayBulletRowView"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneAnswersRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentProjectChangeRow"), reason: "A part of a chat’s transcript: what its agent changed about the project, with Undo. The project’s settings list them all."),
        .init(source: .row("ProjectNoteLineRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneRelayRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneWaitingRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPickUpRow"), reason: "A part of a chat’s transcript. It goes with the chat."),
        .init(source: .row("AgentPaneMenuRow"), reason: "A choice in one of the agent pane’s own menus."),
        .init(source: .row("AgentPaneQueue.Row"), reason: "A message written while the agent works, waiting above the box. Its row has Edit (back into the box) and ×; it leaves once the agent reads it."),
        .init(source: .row("QueuedMessageRowView"), reason: "A message written while the agent works, waiting above the box. Its row has Edit (back into the box) and ×; it leaves once the agent reads it."),
        .init(source: .row("AgentsBrowseRow"), reason: "A line of Settings that shows or hides the list of sites."),
        .init(source: .row("AgentsUsageRow"), reason: "A line of Settings that opens the plan usage and cumulative tokens page."),
        .init(source: .row("AgentsMemoryRow"), reason: "A line of Settings with a switch, which also shows or hides the notes."),
        .init(source: .row("AgentsOnboardingRow"), reason: "A step of the welcome screens."),
        .init(source: .row("AgentsOnboardingRowView"), reason: "A step of the welcome screens."),
        .init(source: .row("OnboardingBrowserTile"), reason: "A browser to import from, on the welcome screens."),
        .init(source: .row("AgentsSideRowView"), reason: "The shared look of rows on the Agents side; projects and chats have their own entries."),
        .init(source: .row("LibraryRowView"), reason: "The shared look of rows in the Library; downloads, pages and tabs put away have their own entries."),
        .init(source: .row("DownloadsMenuLibraryRow"), reason: "The way to the whole Library, below the newest downloads. The downloads have their own entry."),
        .init(source: .row("GlyphItemRowView"), reason: "The shared look of a note’s and a Sketchbook’s row."),
        .init(source: .row("WindowTabRowView"), reason: "The shared look of the rows of an agent chat and of Learn Aere, opened as tabs."),
        .init(source: .row("PressableRowView"), reason: "The shared behaviour of rows that can be pressed."),
        .init(source: .row("LibraryHeaderCell"), reason: "A heading between rows."),
        .init(source: .row("ChipRowView"), reason: "A choice between a few chips on a card, such as a Space’s profile."),
        .init(source: .row("CommandBarRowView"), reason: "An answer in the Command Bar. What it opens has its own entry."),
        .init(source: .row("SuggestionRowView"), reason: "A password or an address offered under a field. Both have their own entries."),
        .init(source: .row("RecommendedExtensionRowView"), reason: "An extension Aere suggests, not yet added."),
        .init(source: .row("PasswordImportConflictRow"), reason: "A question during an import: keep the old password or take the new one."),
        .init(source: .row("PinnedRow"), reason: "What one line of the sidebar is drawn from."),
        .init(source: .row("ClosedItems.Row"), reason: "What ⇧⌘T and Undo put back when a folder was deleted."),
        .init(source: .row("SpacePreviewPreparation.Row"), reason: "What the picture of the next Space is drawn from."),
        .init(source: .row("WorkspaceTidy.Row"), reason: "Where a tab was before Tidy Tabs moved it."),
        .init(source: .row("BrowserImportFormats.Row"), reason: "A line read from another browser’s bookmarks."),
        .init(source: .row("PrivacyReportRow"), reason: "A line read from the Privacy Report’s counts."),
        .init(source: .row("SQLiteRow"), reason: "A line read from the data file."),
    ]
}
