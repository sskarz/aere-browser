# Managing-things audit (2026-12-16, main @ 1fa9a8f)

Four read-only audit agents checked about 60 item kinds against [`managing-things.md`](managing-things.md). Plain agent
chats (right-click Close/Delete, ⌘W, ⇧⌘T, agent-side delete) are fixed separately in PR 155 and not repeated here.
Paths: `BWC` = `Aere Browser/BrowserShell/BrowserWindowController.swift`; `P/` = `Aere Browser/Agents/Projects/`;
`A/` = `Aere Browser/Agents/Artifacts/`; `S/` = `Aere Browser/Agents/Settings/`. Line numbers are from 1fa9a8f.
Rows added on 2026-12-16 while writing `ManagedItems`: the Feed Folder token, the lists in Settings, always-translated
languages, the Agents side rows, and the activity log with the ChatGPT sign-out.
Status: H = can't be done at all, M = possible but inconsistent, L = polish. Each row names the PR that fixes it.
"Done" = fixed; the last column then says how.

## Patterns behind most gaps

1. No right-click on Library rows (except Downloads, Artifacts), Settings lists, Recent agent chats, the History menu.
2. No row selection anywhere, so no ⌫ delete or Return rename (sidebar `Features/Sidebar/*` has no `keyDown`; Library
   only has Return in search, `LibraryCard.swift:863`).
3. Six copies of a "press twice to delete" button (`PasswordViews.swift:271`, `AddressViews.swift:202`,
   `PageToolCards.swift:61`, `ExtensionCards.swift:463`, `WorkspaceCards.swift:384`, `WebAppCards.swift:298`), plus
   `LibraryCard.pressDelete` (:852) and `HighlightsCards.swift:323`; three confirm popovers
   (`ArtifactDeleteConfirm` `A/ArtifactMenus.swift:185`, `ProjectThreadDeleteConfirm` `P/BWC+ProjectDelete.swift:146`,
   `ExtensionRemoveCard` `ExtensionCards.swift:271`); Undo only on folders, projects, threads, artifacts, comments.
4. Things with no screen: Reading List, highlights across pages, all-site permissions, Boosts, kept agent copies.
5. Projects and threads aren't deleted from the agent's own history.

## Agents side (PR 5, after PR 155)

| Item | Gap | St | Where / fix |
| --- | --- | --- | --- |
| Coordinator chat | Can't end or restart without deleting the project; "End the Coordinator Chat" sits in a menu nothing opens | Done | Start a New Coordinator Chat in the project menu (with “…” when it has to ask): the old one is deleted with Undo, the threads stay. The new chat’s first message makes it final |
| Agent connections, Aere skills, MCP entry | No Disconnect; `AgentConnector.swift` has no remove | Done | Disconnect… on a connected agent (⋯, right-click, ⌫); asks first, since its key is thrown away. `AgentConnectRemoval` takes out only Aere’s own `aere` entry and skills, byte for byte; a file it can’t read, or an `aere` entry that isn’t Aere’s, stays and the message says why. A skill the person changed goes to the Trash. “Remove What Aere Added…” for an agent that is only half connected. Claude Code’s own `claude mcp remove` edits its file. Connecting automatically leaves it alone |
| Plain chat rename | `AgentPaneChat.rename` saves only when `projectSpaceID != nil` (`Pane/…/AgentPaneChat.swift:1326`) | Done | Rename Chat… and Return, saved by the agent’s id (`AgentChatNames`) and shown in every list, also after a relaunch |
| Recent chats / History menu | No right-click (`AgentPaneNewChat.swift:143`, `AgentPaneController.swift:2486`) | Done | The chat menu on Recent, Earlier chats and History rows: Open Chat, Rename Chat…, Close Chat, Delete Chat; ⌫ and Return on the rows |
| Deleted chats in Earlier chats | An agent that can't delete its sessions (Antigravity) still lists a deleted chat under Earlier chats, because that list is the agent's own: “It goes from Aere” isn't true (play-test 2026-12-16) | Done | The ids of deleted chats are kept per agent (the last 1000, `AgentDeletedChats`) and left out of every list and ⇧⌘T, also after a relaunch; Undo drops them |
| Project thread ⌘W | Closes the whole project (`BWC:533`) | Done | ⌘W closes an open artifact first, then the thread (back to the project’s page), then the project |
| Thread menu | Sidebar `threadMenu` wired (`P/BWC+Projects.swift:34`) but never called by `ProjectSectionView.swift:43`; Hand to / End / Show Its Folder unreachable (`P/BWC+Projects.swift:348-398`) | Done | One menu (`BWC+ThreadMenu.swift`) in the sidebar, the threads list and the thread’s header; the dead wiring is gone |
| Thread rename | Two UIs (header in place vs `NSAlert` at `P/BWC+ProjectPage.swift:377`) | Done | Typed over in its place, from the list or the header; the alert is gone |
| Project / thread delete | Sessions stay in the agent's history (`P/ProjectDeletion.swift:358`, `finishThread` :499) | Done | At once with Undo; a question or the sheet only when Undo can’t bring it all back (at work, the background included, no saved session, files nobody committed). After the Undo the agent is asked to delete its own copies (`AgentChatRemoval`, `AgentDeleteQueue`); for one that can’t, the toast says it keeps them |
| Inbox | A deleted thread's reports stay and open nothing (`P/ProjectSpaces.swift:302`); sidebar inbox pill always hidden (`ProjectSectionView.swift:168`) | Done | A deleted thread’s reports and cards go with it, and Undo brings them back |
| Artifacts | No Rename in card menu (`A/ArtifactShelfMenu.swift:13`), transcript cards no menu; own confirm + toast (`ArtifactDeletedToast` `A/ArtifactMenus.swift:241`, replaced by the next toast `BWC+Artifacts.swift:128`) | Done | Rename… on the cards; the same menu on the cards in a chat; deleted at once with the shared Undo toast |
| Artifact versions | Can't remove one (prune only, `AereArtifacts.swift:428`) | L | Later |
| Project folders, allowed-without-asking rules | No Undo (`ProjectContextView.swift:375`, :136) | Done | Undo toast, back in the same place (`RemovedPlaces`) |
| Own copies / kept copies (`~/.aere/copies`, `~/.aere/kept`) | Listed nowhere after the toast (`ProjectDeletion.swift:339`) | Done | Settings ▸ AI Agents ▸ More ▸ Saved copies (`S/AgentsCopiesSection.swift`, `AgentSavedCopies`): Show in Finder, Remove… (always asks, says what is only in that folder, moves to the Trash); one a chat uses or an Undo needs can’t be removed |
| Site grants, API keys, allowed clients | Three confirm styles (`S/AgentsSitesSection.swift:221`, `S/Accounts/AgentKeysSection.swift:353`, `AgentsAllowedClientsSection.swift:65`) | Done | The shared question, right-click and keys on all three |
| "New chat ⌘N" label | ⌘N opens a window (`ProjectSectionView.swift:64,114`, `ShortcutBindings.swift:207`) | Done | New chat has no shortcut of its own (⌘N opens a window), so none is shown |
| Chat as a tab row | No right-click (`Features/Sidebar/SidebarView.swift:713-718`, `BWC:2338`) | Done | Open Chat, Close Chat, Delete Chat… (`agentChatTabItemMenu`), with PR 155's question and Undo |
| Agents side rows | No ⌫ / Return on projects, threads, chats, artifacts, comments, project folders, rules, keys, sites, allowed agents, connected agents, agents at work; no right-click on comments, rules, connected agents, agents at work | Done | `ItemRowKeys` / `KeyedItemView` and `ItemMenu` on every one of them. For an agent at work ⌫ is Stop (pane) or Revoke (Settings) |
| Activity log, ChatGPT sign-out | Their own "press twice" (`S/AgentsAuditSection.swift:76`, `S/Accounts/AgentAccountsSectionView.swift:267`) | Done | The shared question (Clear all…, Sign Out…) |

## Sidebar and windows (PR 2)

| Item | Gap | St | Where / fix |
| --- | --- | --- | --- |
| Paper Plane window ⌘W | Suspected: closes the main window's tab (`LittleArcWindowController.swift:31-42`, `closeTabOrFrontWindow` `Aere_BrowserApp.swift:1083-1090`, `:388-395`); no test | Done | It did close the main window's tab. ⌘W and ⇧⌘W now close the Paper Plane (`LittleArcPanel.handle`), File ▸ Close Tab too (`closeTabOrFrontWindow`); lesson #2223 |
| Sidebar rows | No ⌫ / Return / double-click rename | Done | Go to Sidebar (⌃⌘S) puts the keyboard on a marked row (`SidebarKeyboard`): arrows, Return, ⌫, ⌘↓, Space, Esc; double-click on a name renames. A click still gives the page the keyboard |
| Notes, Sketchbooks | Deleted at once, no confirm, no Undo (`NoteCommands.swift:111`, `BWC:2359`, :1931) | Done | Deleted at once with Undo and ⇧⌘T, from the sidebar and the Library; final after 8 s, at window close and at quit (`ItemDeletions`) |
| Today / pinned tabs | No rename (only AI "Shorten Title", `TidyTitlesCommands.swift:91`); pinned delete = Unpin then Close | Done | Rename Tab… and a double-click on the name; the name wins over the page's title until an empty one is typed (`TabTitleCenter.setName`, in the shortened titles' file). Pinned tabs and favorites have Delete Tab: to Tabs put away, with Undo and ⇧⌘T; a feed's rows too (part 3: they stay away) |
| Folders | Two rename UIs; rename card anchors only in `pinnedRows` (`BWC:2992`) | Done | One way: the name is typed over in the row (`SidebarRowRename`, `beginRenaming`), pinned or in Today, from the menu or a double-click; Sketchbooks too. The card is only for what has no row (Spaces, favorites) |
| Spaces | No AppCommands for new/edit/delete; the dot's menu has no Rename… and no separator before Delete Space (`BWC:2326`); no Undo (`SpaceDeleteCard` `WorkspaceCards.swift:744`, `BWC:2566`) | Done | New Space, Edit Space and Delete Space in the Command Bar and the Tools menu; Rename Space… on right-click, in the standard order. Deleting always asks, an empty Space too (`SpaceDeleteCard`) |
| Boosts | No list of all Boosts (`boosts(for:)` only used by `WebContentServices.swift:191`); delete no Undo (`BWC:2281`); no row, so no right-click and no ⌫ / Return | Done | Manage Touch-ups (`TouchUpsCard`): every site's, on/off, Edit…, Delete with Undo, right-click, keys; also from All Touch-ups… on a site's card |
| Profiles, Dock web apps | Remove only inside their manager, press twice (`WorkspaceCards.swift:470`, `WebAppCards.swift:297`) | Done | Right-click on a row: Rename…, Delete… / Open, Change Icon…, Show in Finder, Rename…, Remove…; both ask first. ⌫ and Return come with part 4 |
| Archive Tab | Not on the ⇧⌘T stack (`WindowTabs.swift:180`) | Done | On the stack; it comes back selected, in its Today folder (`ClosedItem.archivedTab`) |
| Highlights in a Paper Plane | Edit Highlight… and Show Highlights… are on the right-click menu and do nothing (`HighlightsController.decoratePageMenu`); a Dock web app's window too | Done | Left out of that menu: the card and the list open in a browser window. Remove Highlight… stays, and asks first |

Left: two windows show the same tabs and the one whose Delete is asking closes before the page has answered: "Leave this
page?" can still come up in the other window. Nothing is deleted, whatever the answer.

## Library (PR 3)

| Item | Gap | St | Where / fix |
| --- | --- | --- | --- |
| Reading List | No screen since 12-14; `ReadingList.open/setRead/delete` have no UI caller (`ReadingList.swift:134`) | Done | Its own place in the Library (`LibrarySection.readingList`) and the Reading List command. Right-click: Open, Open Saved Copy, Mark as Read / Unread, Copy Link, Remove from Reading List; ⌫, Return, Undo. The row and its saved copy go when the Undo is over |
| History visits (drawer) | No delete (`LibraryCard.swift:719-731`); `deleteHistory(host:)` has no UI caller (`AereStore.swift:1829`) | Done | Right-click: Open in New Tab, Copy Link, Delete All from This Site, Delete from History; ⌫, Return. They leave the store at once; Undo writes them back with title, visits, time, rank, search words and index entry (`takeHistory` / `restoreHistory`) |
| History ⌘Y card | × deletes at once, no menu (`HistoryCards.swift:293`) | Done | The same menu, keys and Undo (`HistoryCard.menu(for:ids:…)`, `LibraryListView`); × has Undo too |
| Tabs put away | No single delete; "Clear put-away tabs" runs at once (`LibraryCommands.swift:345`) | Done | Restore, Copy Link, Delete on right-click; ⌫, Return; Undo for one and for Clear put-away tabs (one batch in `ItemDeletions`) |
| Highlights | No list across pages (store only by page, `AereStore+Reading.swift:119`); the rows of the Highlights card have no right-click and no ⌫ / Return | Done | Its own place in the Library with the highlights of every page, and the All Highlights command; a click shows it on its page. Right-click (edit, send to note, add to Sketchbook, copy link, remove), ⌫, Return, Undo, there and on the card of one page |
| Downloads | No Move to Trash; Pause/Resume/Cancel/Retry not in menu (`LibraryCard.swift:682`); list is memory-only (`DownloadCenter.swift:69`) | Done | The list of finished downloads outlives a quit (`Finished Downloads.json`, 200, owner-only). ×, ⌫ and Move to Trash take the file to the Trash when the Undo is over (since 2026-12-29); Remove from List Only and Clear never touch it. The menu has every action the row has |
| Notes, Sketchbooks, Captures in Library | No right-click (`LibraryViews.swift:781,847,1080,1143`); two-press × instead of Undo (`LibraryCard.swift:749,929`); Captures can't be renamed | Done | Right-click in the standard order, ⌫, Return, one press with Undo (the sidebar's soft delete; a capture's files stay until it is over). Rename for Sketchbooks and captures in their place; a note's name is its first line |
| Live Folders | Feed address not editable; Undo of Delete Folder gives back a plain folder (`Workspace.swift:1586-1590`); closed feed items return on refresh (`LiveFolders.swift:393,413`) | Done | Edit Feed…; Undo of Delete Folder brings the feed back with its rows, read state and what was closed (`LiveFolderBackup`); a closed item stays away (hashes of the last 200 in `meta`, `feed_dismissed_<folder>`), Undo brings it back as the feed's |
| GitHub token of a Feed Folder | Kept in the Keychain per profile; nothing says one is saved, and only deleting the profile removes it (`LiveFolders.swift:329`) | Done | The card (New Feed Folder, Edit Feed…) says that a token is saved, never which, with Remove Token… (asks) |
| Library rows | Not keyboard selectable | Done | `LibraryListKeyboard` in every `LibraryListView`: ↓ or Tab from the search field, arrows, Return opens, ⌫ removes |
| AI history index | Only deleted by clearing history | Done | Settings ▸ AI says how many pages it has, with Delete History Index… (asks) |

## Settings and websites (PR 4)

| Item | Gap | St | Where / fix |
| --- | --- | --- | --- |
| Passwords | No Add, no Edit (`PasswordViews.swift`, `PasswordManager.swift`) | Done | Add…, Edit (site address, user name, password) after the Touch ID check; ⌫ / × / Delete ask for Touch ID too, then Undo; the deleted password waits in memory only (`RemovedLogin`), also for another try when the Keychain refuses the Undo |
| Site permissions, site data, blocking-off sites | Only for the current site (`PageToolCards.swift:103`); `notificationDecisions` (`Workspace.swift:964`), `contentBlockingDisabledOrigins` (:1007) have no UI; no website-data list | Done | Settings ▸ Websites: every site with an answer or data, searchable; change or remove each answer (Undo), delete its data, Forget This Site…. No Remove All: Clear Browsing Data does that |
| Forget This Site | Leaves camera/mic/location answers, zoom, blocking-off, Dev Mode answer (`Workspace.swift:2468-2483`) | Done | Clears every answer (camera, microphone, location, zoom, blocking, developer bar too), never-saved passwords, what agents may do there (always, or for a running session: its next call asks again; in that profile and in the hidden Agent profile, not in the person's other ones), and an accepted bad certificate. Lesson #2240 |
| Flight Paths rules | No edit, no Move Down, no Undo (`AirTrafficCard.swift:174-236`) | Done | Edit… fills the form, Move Down, Delete with Undo at its place |
| Search keywords | Delete no Undo (:196); Restore Defaults wipes custom ones with no confirm (:201, `SiteSearch.swift:198`) | Done | Delete and Restore Defaults run at once with Undo (no question needed) |
| Shortcuts | Reset All with no confirm (`ShortcutsEditorView.swift:410`) | Done | Remove, Reset and Reset All run at once with Undo |
| Filter-list URLs, "Never saved" sites | Removed at once (`ContentBlockingCard.swift:270`, `PasswordViews.swift:313`) | Done | Removed at once with Undo |
| Extensions | No right-click on manager rows; disabled extension's `chrome.storage` not wiped on remove (`ExtensionManager.swift:851-858`) (wiped since PR 1) | Done | Menu, Space (on/off) and ⌫ (the Remove question) on the manager's rows; its storage is wiped since PR 1 |
| Backups | No Delete / Show in Finder, no right-click, no ⌫ / Return (`BackupCards.swift`) | Done | Settings ▸ General ▸ Backups…: all of them with date, size and contents; Show in Finder, Move to Trash with Undo (off the list at once, to the Trash when the Undo is over). Lesson #2245 |
| Settings discoverability | Passwords, Addresses, Flight Paths, Content Blocking open only from Tools menu / Command Bar | Done | Buttons for Profiles, Backups, Extensions, Web Apps, Flight Paths, Always-Translated Languages, Passwords, Never-Saved Sites, Addresses, Filter Lists |
| Lists in Settings and its cards | No right-click and no ⌫ / Return on any row: passwords, "Never saved" sites, Flight Paths, search keywords, filter lists, extensions, profiles, Dock web apps, the site card's rows. Addresses have the right-click since PR 1, no keys; shortcuts have the keys (Return, ⌫ in the recorder), no right-click with Reset | Done | `KeyedItemView` / `KeyedItemList` on all of them, the site card included: menu, arrows, Return, ⌫, Undo |
| Always-translated languages | Can only be turned off from a page in that language (`TranslationCard.swift:98`); Settings doesn't list them, so there is no right-click and no ⌫ | Done | Settings ▸ Browsing ▸ Always-Translated Languages…, with × / ⌫ and Undo |
