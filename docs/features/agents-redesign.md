# Agents redesign (approved 2026-12-14)

Four PRs. This file grows one section per PR.

## PR 1: Settings

Settings ▸ AI Agents (`AgentsSettingsPage.swift`) now reads as the title, the master switch "Let AI agents use Aere" and
its note, then four blocks. Developer tools and Cursor are gone.

### The four blocks

1. **Your agents** (`AgentsConnectSection`, `aere.settings.agents.connect`). There is one row per agent
   of the roster, in this order: Claude Code, Codex, Antigravity, GitHub Copilot and OpenCode. Each row has its logo, a
   plain-words status and its sign-in:
   - Claude Code: "✓ Ready · your Claude plan".
   - Codex: "✓ Ready · your ChatGPT sign-in", with the ChatGPT line under it (`AgentAccountsSectionView`): "ChatGPT plan ·
     Signed in as … · Sign Out".
   - Antigravity: "✓ Ready · your Google account".
   - GitHub Copilot: "✓ Ready · your GitHub account".
   - OpenCode: "✓ Ready · N accounts" with a line per account under it (`OpenCodeAccountsView`: "OpenAI  me@example.com
     [Sign Out…]") and **Add account…**; plus "· N services below" with rows in "Your own keys". Without an account:
     "✓ Ready · your keys below · N services", or "none yet".
   - An agent that isn't on this Mac says "Not on this Mac yet" and has a **Set it up** button, which runs the same
     one-press setup as the Agent pane. An agent that is here but not set up says "Needs a one-time setup"
     or "Not connected yet".
   - **Connecting** has no preview card. A press is the go-ahead, and it also installs Aere's skill. In the Release app a
     connected agent without the skill gets it by itself, once per launch (`installMissingSkills`). When Agents are turned
     off or the connector is replaced while connecting, nothing is written ("Settings changed while connecting …").

   **Check again** (`aere.settings.agents.detectRefresh`) makes the launcher look for the agents again
   (`AgentPaneLaunching.forgetDetection()`). Presses while a load is running are ignored.

   The old "Agent programs on this Mac" section (`AgentsInstalledSection`) is folded into these rows and deleted. So are
   the long Claude and Copilot sign-in notes and Copilot's "can't connect for browsing" line.

   The accessibility values are unchanged (the roster's state), so Settings and the Agent pane still agree on every agent.
   Settings uses its own longer words for each state.

2. **Your own keys** (`AgentKeysSectionView`, `aere.settings.agents.keys`, file `Settings/Accounts/AgentKeysSection.swift`).
   The note reads "For OpenCode. Kept in your Keychain." It sits
   next to the **+ Add a service** menu (`.keys.add`). The table has these columns: Service · Key or address · Used by ·
   Status · ⋯. Only services the person added get a row; an empty table is one line (`.keys.empty`).
   - The menu offers:
     - OpenRouter, connected in the browser.
     - Anthropic, OpenAI and Google Gemini, by pasting a key.
     - Ollama and LM Studio, as "found on this Mac", only while they answer at their usual addresses.
     - Other, any OpenAI-style address.
   - There is one address in all, because that is all OpenCode gets.
   - **Checked before saving.** The add card (`.keys.card`) asks the service before anything is stored:
     - Anthropic `GET /v1/models` with `x-api-key`.
     - OpenAI `GET /v1/models` with a bearer key.
     - Gemini `GET /v1beta/models` with `x-goog-api-key`. A 400 `API_KEY_INVALID` counts as refused.
     - OpenRouter `GET /api/v1/key`, also for the key its browser sign-in mints.
     - For an address: Ollama's `/api/tags`, then `/v1/models`.

     The card says why a key or address wasn't saved:
     - the key's shape (no request is made)
     - "… refused this key, so it wasn't saved"
     - "Nothing answers at that address yet"
   - **Statuses:** "✓ Works", "✓ 3 models found", "Key was refused", "Not running" and "Couldn't check".
     - A key's status is the one its last check stored (listing metadata `check`). Reading the key again may ask the
       person to confirm, so it is checked again only from ⋯ ▸ Check again.
     - An address is asked again each time the table loads.
   - **Masking:** keys show as "sk-ant-…4f2a". OpenRouter's sign-in shows "Connected"; an address shows itself.
   - **Secrecy:** no key is ever in a label, value, help or tooltip, and the field is cleared when the card closes.
   - **The ⋯ menu:** Change key… / Change address… / Connect again…, Check again, Remove…, also on right-click and with ⌫. Remove
     asks with the shared question (`ItemDeleteConfirm`).
   - **What OpenCode receives at launch is unchanged.** Storage is the same `AgentCredentials` accounts, and the new
     metadata (`check`, `label`) is never read at launch.
   - **Logic:** the check code lives in `Aere AgentKit/AgentServiceCheck.swift` (`AgentKeyService`, `AgentLocalServer`,
     `AgentServiceCheck`, `AgentServiceCheckConfig`). The add / recheck logic is in `AgentCredentials` (`keyRows`,
     `addKey`, `addAddressOutcome`, `recheck`).
   - **Tests:** tests point `serviceCheckConfig` and `localServerAddresses` at `AgentServiceCheckFixture`. With the live
     config, the test host never asks the real services.
   - The old "Other AI services" part of `AgentAccountsSectionView` (part `.keys`) is deleted. That view is now only the
     ChatGPT line.

3. **What agents can do** (`aere.settings.agents.permissions`):
   - **Browse with Aere** (`AgentsBrowseRow`, `aere.settings.agents.browse`). Its button `aere.settings.agents.sitesToggle`
     reads "N sites ›" / "Hide sites" (value `shown` | `hidden`, folded each time the page is made) and unfolds the
     existing sites list (`AgentsSitesSection`). The list stays in the view tree while folded, so its count is known.
   - Use your signed-in tabs (`AgentsProfileSection`).
   - Read your history (`AgentsPaneSection`) and "Answer your other projects"
     (`aere.settings.agents.projectAnswers`, off; [project-to-project.md](project-to-project.md)).
   - New chats start in: each agent's usual permission mode (`AgentsNewChatsSection`).
   - The floating monitor (`AgentsMonitorSection`).

4. **▸ More** (`aere.settings.agents.moreToggle`, value `shown` | `hidden`, title "▸ More" / "▾ More"). The search
   finds it by what is folded in it.
   - It is folded by default and remembered in the same key as before, `aere.settings.agents.showAdvanced`.
   - Unfolded, it holds:
     - Connect agents automatically (`AgentsAutoConnectSection`; the switch keeps its id `aere.settings.agents.autoConnect`)
     - Running now
     - Activity log
     - Apps that connect without asking
     - Saved copies (`AgentsCopiesSection`, managing things part 5): the folders in `~/.aere/copies` and `~/.aere/kept`, with
       Show in Finder and Remove… (always asks, says how many files aren't committed, moves to the Trash)
   - While folded, these sections are out of the view tree and load nothing.

### Removed

- **Developer tools** (`AgentsConsoleSection`). The setting under it, `AereSettings.agentsConsoleCapture`, stays: it is on
  by default and the driver still reads it. Someone who had switched it off before this change can no longer switch it
  back on from Settings.
- **Cursor**, everywhere:
  - the roster (`AereAgent`)
  - the connector targets (`AgentConnectTarget`)
  - its file `~/.cursor/mcp.json`
  - the Agent pane's "can't chat" row (`AgentPaneChooserNoChatRow`)
  - the Command Bar's "@cursor" row (`.agentCantChat`)
  - Hand to / Add a Lead (`addNoChatAgents`)
  - onboarding
  - its logo
  - its tests

  Stored data stays harmless:
  - An old `cursor` target value no longer decodes (`AgentConnectTarget(rawValue: "cursor") == nil`). Nothing decodes it
    from storage, and a status list simply skips it.
  - A key Aere once gave Cursor stays a known client in `AgentClientTokens`, so a Cursor that still runs the `aere`
    helper meets the usual consent card. Aere never writes `~/.cursor/mcp.json` again.
- **Cursor is now "Grok Build".** Its CLI has an `agent acp` mode, so it could come back later as an ACP chat agent in
  the Agent pane, the same way GitHub Copilot and OpenCode came.
- Gemini CLI stays a decode-only connector target (`.geminiCLI`, not in `allCases`). The connector tests that used
  Cursor's JSON file now use it (`~/.gemini/settings.json`).

### Ids

New ids:

| Block | Ids |
|---|---|
| Your own keys | `aere.settings.agents.keys.*` (header comment of `AgentKeysSection.swift`) |
| What agents can do | `aere.settings.agents.browse`, `.sitesToggle` |
| More | `aere.settings.agents.moreToggle`, `.autoConnectSection` |

Removed ids:

- `aere.settings.agents.installed`, `.detectStatus`, `.detectNote`, `.detected.<program>`
- `aere.settings.agents.console`, `.consoleCapture`, `.consoleNote`
- `aere.settings.agents.advancedToggle`, `.apiKeys`
- `aere.settings.agents.accounts.caption`, `.claudeNote`, `.copilotNote`, `.openCodeNote`
- `aere.settings.agents.account.<openrouter|openrouterKey|anthropic|openai|gemini|local>.*`
- `aere.settings.agents.limit.<agent>`
- `aere.agentPane.agent.cursor`, `aere.menu.handTo.cursor`

### Tests

- `AgentSettingsE2ETests+KeysTable.swift`:
  - add, check, refuse, change, check again, remove (Keep, and the timeout)
  - Gemini's 400
  - Ollama found and its models counted
  - an address that stopped answering
  - an OpenRouter sign-in with its minted key checked
  - hostile and rapid input
  - nothing while Agents are off
- `AgentSettingsE2ETests+FourBlocks.swift`:
  - block order
  - More folded by default, out of the tree and remembered across a relaunch
  - the sites fold
  - OpenCode's count
  - snapshots `agents-redesign-pr1-page-{light,dark}`
- `AgentServiceCheckFixture.swift`: the local stand-ins for the check endpoints and for Ollama / LM Studio.
- Updated tests:
  - The page ids test.
  - Detection: the detector is now tested directly. "Check again" is tested through the launcher's `detectionRuns`.
  - Connect, chat setup, onboarding and agent lists: Cursor is gone, and Settings has its new words.
  - The credentials UI tests now cover only the ChatGPT line.

### Screenshots

`docs/screenshots/agents-redesign/pr1/`, rendered by the test host at 2x with a fake connector and the check fixture
(`testFourBlocksInOrderWithMoreFoldedAndRemembered`, `testKeysTableAddCheckRefuseAndRemove`):

- `page-light.png`: the page, More folded, two keys added.
- `page-dark.png`: the page in dark, More unfolded.
- `keys-refused-light.png`: the add card after Anthropic refused a key.
- `keys-rows-light.png`: Anthropic, Gemini and Ollama ("✓ 3 models found").

The play-test in the running Dev app could not be done in this round: the request for screen access timed out (nobody at
the Mac), and Ollama / LM Studio were not running on the build Mac. The same flows (a refused fake key, Ollama found,
remove, fold / unfold More, onboarding without Cursor) are covered by the tests above and `AgentSettingsE2ETests+Wiring`.

### Review fixes (PR 91, 2026-12-14)

- **Stale checks.** After any successful add, change or connect-again, that service's live check is cleared, so a stale
  "Key was refused" doesn't stick.
- **Profiles.** Live checks and "checking" marks are cleared when the table loads another profile. "Check again" and
  Remove compare the load and the profile after each wait, so rows of an earlier profile never land in the table.
- **OpenRouter.** The key OpenRouter just minted is kept unless OpenRouter itself refuses it. A check that couldn't
  finish (busy, offline) saves it with "Couldn't check", so it isn't left live on OpenRouter with no copy in Aere.
- **"Save anyway".**
  - Only 401, and Gemini's `API_KEY_INVALID` (400 or 403), count as refused.
  - Any other 403 is a problem ("…didn't let it list models"), so restricted OpenAI project keys and Gemini keys can
    still be saved.
  - Any check that couldn't tell shows **Save anyway** (`aere.settings.agents.keys.cardSaveAnyway`). A refused key,
    a wrong shape or nothing answering never does.
- **Off the main actor.** `AgentServiceCheck.check(key:)`, `check(address:)`, `runningLocalServers` and `fetch` are
  `@concurrent`. Answers are read in 64 KB chunks off the main actor.
- **Closing the card** while a check runs saves nothing (`Task.isCancelled` is checked before the store is written).
- **Tests never ask this Mac.** Under the XCTest host / `--ui-testing` with no fixture installed, `check(address:)` is
  `.notRunning` and `runningLocalServers()` is `[]`, so a real Ollama on the build Mac changes no test.
- **A key for "Other".** An OpenAI-style address may carry an optional key (`aere.settings.agents.keys.addressKey`) for
  servers such as vLLM or LiteLLM.
  - It is sent as a bearer token only over https or to this Mac (`AgentServiceCheck.maySendKey(to:)`).
  - It is kept as the local-model credential's secret, with `hasKey = 1` in its listing.
  - OpenCode gets it in `AERE_LOCAL_MODEL_KEY`, named in the inline config's provider `env` list, OpenCode's
    documented way to give a custom provider its key.
  - An address saved without a key reads no secret and gives OpenCode exactly the config it got before.
  - A keyed address is checked again only from ⋯ ▸ Check again, because reading the key may ask the person to confirm.
- **Cursor's keys.** Keys Aere once gave Cursor are revoked at each launch (`AgentClientTokens.revokeRetiredTargets()`),
  with their "Always" answers. Cursor's own files are not touched.
- **"Set it up" for Antigravity.** An agent whose presence came from the connector, and that Aere can still install,
  now offers "Set it up" like the others (`AereAgentRoster.merge`). An agent Aere can't install says "Not on this Mac
  yet · install it, then press Check again".
- **Layout and words.** "Check again" sits at the page's right edge, with "+ Add a service" and the table. The More
  summary now starts with "Connect automatically".
- **Tests:**
  - in `AgentSettingsE2ETests+KeysTable.swift`:
    - `testKeysTableSaveAnywayStaleChecksAndCancel`
    - `testKeysTableKeepsProfilesApart`
    - `testKeysTableOtherAddressWithAKey`
    - `testKeysChecksAskNothingOnThisMacWithoutAFixture`
  - in `+FourBlocks.swift`: `testRetiredCursorKeysAreDroppedAndAntigravityCanBeSetUp`

## PR 2: Agent chip

The agent is a chip in the composer, not a first step. There is no chooser screen
(`AgentPaneChooser.swift` became `AgentPaneNewChat.swift`; the hero card, rows, "Set it up" / "Sign in" and the
"Work in" card are gone).

### The new chat box

- Opening the pane (or New Chat) shows **"What should we work on?"** (`aere.agentPane.heading`) over the composer,
  placeholder "Ask a question, or describe a job…" ("…for <project>" in a project Space). Return sends.
- **A new chat starts at once** with the default agent: the one used last (`AgentPaneLastAgent`), else the first ready
  agent in roster order (`AgentPaneAgentPicking.defaultChoice`). The empty chat *is* the box, so the model chip can
  be live and attachments work before the first message. It is disposable: closing the pane, New Chat or picking
  another agent / folder ends it (its own copy with it).
- **Chip row** (`AgentPaneComposerCard`; it wraps onto more lines when narrow):
  - `aere.agentPane.agentChip`: the agent's logo and name.
  - `aere.agentPane.modelChip`: read live from the agent; "Default model" while it starts; hidden when the agent
    offers no models. Never a hard-coded name.
  - `aere.agentPane.permissions` (permission level) and `aere.agentPane.options` (thinking level), both read live.
  - (2026-12-16, owner's ask) That's all: exactly four chips (agent, model, permissions, thinking). No folder or
    own-copy chips. A project's folders, and whether each thread gets its own copy, are set in the project's Context
    tab / Edit project sheet (like Claude Projects). Outside a project the line under
    the message box has them *(2026-12-25; it was + ▸ Folder)*: [agent-chats-and-folders.md](agent-chats-and-folders.md). Changing
    either starts the new chat again there.
- **Recent** under the box (`aere.agentPane.recent`, rows `aere.agentPane.recent.<n>`; "Recent in <project>" in a
  project): this window's other chats with their state ("Working · 4 min", "Ready to review ✓", "Needs you…"), then
  saved chats (`AgentPaneRecentChats`, `aere.agentPane.recentChats`, ids and titles only; the sidebar's Chats has them all) whose agent
  is ready, the one used last first, five at most. Outside projects only the chats of the window's profile. A click reopens the chat; the top row replaces "Keep going" (the pane no longer
  reopens the last chat by itself).

### The agent menu

- Before the first message: **"Pick an agent"**. Only ready agents, each with its logo, name and a plain line
  ("Last used · ready", "Ready · your ChatGPT sign-in", "Ready", "Your keys or a local model"), footnote "Add
  more in Settings ▸ AI Agents." Items keep
  `aere.agentPane.agent.<kind>`.
- Not installed, can't chat, or just said it isn't signed in (`AgentPaneSignInMemory`, cleared when Settings ▸ AI
  Agents loads or a chat with it starts; not when the pane looks again, so New Chat doesn't retry it): not listed.
  Setup lives only in Settings and onboarding. (Nightly review) Its Settings row says "Signed out"
  with "Sign in…", which opens the agent's own sign-in in Aere's sign-in sheet (2026-12-16,
  `agent-sign-in-sheet-2026-12-16.md`; it used to open Terminal).
- **No agent ready:** one quiet line, "Add an agent in Settings ▸ AI Agents."
  (`aere.agentPane.noAgent`), opening Settings ▸ AI Agents (`AgentPaneController.openAgentSettings()`). A project's
  first-run card says the same (`aere.project.noAgent`).
- **Signed out at start:** the transcript says "<Agent> isn't signed in. Sign in from Settings ▸ AI Agents, then start
  a new chat." with a link (`aere.agentPane.notice.<id>.settings`). Aere never opens Terminal to sign in.

### Switch agent (mid-chat)

(2026-12-27) Now it goes on in the same chat, with one line and nothing asked:
[earlier-chat-and-memory.md](earlier-chat-and-memory.md#another-agent-takes-over). Until then:

- After the first message the chip's menu is **"Switch agent"**: the current agent says "This chat", the others
  "Continue in a new chat".
- Picking one starts a new chat in the same folder (and branch, for an own copy) whose first message is Hand to's
  summary (`BrowserWindowController.handOffNote(for:)`), shown in the transcript as Aere's message "From your chat
  with <agent>". Nothing is injected into how the agent runs. The old chat stays in the strip.
  (2026-12-25) The rest of the old chat it looks up with the `earlier_chat` tool, as after Hand to and for a coordinator's new
  agent: [earlier-chat-and-memory.md](earlier-chat-and-memory.md).

### Project Spaces

- On a project's page the new chat is the project's thread and works in its folder ("Recent in <project>").
- The "isn't set up yet. Open the Agent pane to set it up." notices now say "isn't ready yet. Add it in Settings ▸ AI
  Agents." and don't open the pane.

### Tests

- New `AgentPaneE2ETests+AgentChip.swift`: chip defaults to the agent used last; menu lists only ready agents (a
  not-installed and a signed-out agent don't appear); zero-ready line opens Settings; switching mid-chat starts a new
  chat with the summary and keeps the old one; model chip hidden when the agent offers none.
- `+Setup.swift`: `testSignedOutAgentSaysToSignInFromSettings` replaces the Terminal sign-in test; the pane's
  install / one-press setup tests are gone with the UI. `+Chooser.swift` is deleted. `+AgentLists.swift`
  compares Settings (every agent) with the menu (ready agents only).
- Tests that drove the chooser use `panePickAgent(_:window:)` (waits for the auto-started chat, picks another agent
  in the chip's menu if needed).
- Screenshots: `docs/screenshots/agents-redesign/pr2/` (new chat box, agent menu, no agent ready, switch agent; light
  and dark).

### Review fixes (same PR)

- A reopened chat (history, Recent) is never the "new chat box", so a project Space no longer swaps it for a new
  thread while its replay loads.
- A new chat box that had to wait (a project's folder, a folder check) doesn't start once the pane closed, the window
  closed, or another chat was picked meanwhile (`mayStillStart`).
- Reopening from Recent, starting a project thread or "@agent" replaces an empty box with nothing typed
  (`replaceEmptyNewChat`); "@agent" holds the box's own start meanwhile (`holdNewChatBox`).
- Switch agent from an own copy shares the copy: the last of the two chats to end cleans it up.
- Leaving the Agents side ends the empty box instead of leaving it running off screen.

### Second review (PR 93)

- A new chat box (no message yet, a failed start too) is never a thread: no row, no number, not in `list_threads`
  or the Inbox. A thread is numbered when its first message goes (`ProjectSpaces.numberIfNeeded`). Any chat that
  starts on screen replaces the box, whatever its Space; a chat started out of sight at the 8-chat limit closes an
  empty box to make room.
- Signed-out agents are remembered in memory only and forgotten whenever the agents are looked for again or
  Settings ▸ AI Agents opens.
- Failed empty boxes close wherever empty chats close (the pane's ×, New Chat, leaving the Agents side).
- (Until 2026-12-27) Switch agent shows Hand to's editable note sheet ("Continue in a new chat with …"), with the one-time provider
  line. From an own copy the new chat gets its own copy, started from the earlier chat's branch
  (`AgentChatWorkplace.copyStartPoint`); with uncommitted changes the two share the copy and the earlier chat rests.
- Files added to the box survive it starting again (agent, folder or copy change).
- Test state (Recent, agent used last, signed-out agents, the switch line) is reset in
  `AgentPaneServices.resetForTests()`.
- Not done: making the own copy only at the first message. The agent's working folder is fixed when its session
  starts, so the box would have to start again on send; left for later.

### Open

- Opening the pane starts an agent process (and, in own-copy mode, a git worktree) before anything is typed. Both go
  away with the empty chat.
- Not play-tested in the real app yet (screen access pending): see the PR 2 report for what to try by hand.

## PR 3: Projects as labels

Projects stop being Spaces. A project is a label of a profile, like Claude Projects: a name, an icon, the folders
agents may work in, and a coordinator agent. Every Space shows the same projects on its Agents side.

### The project

- `AereProject` (`Agents/Projects/AereProjects.swift`): id, name, icon, folders, coordinator, archived, "show threads
  that finished". Stored in AereStore's `projects` table (schema v31, `AereStore+Projects.swift`), per profile.
- Icon: one of 12 hand-drawn stamps (star, rocket, leaf, bolt, heart, flag, book, pencil, flask, globe, moon, spiral)
  in one of 6 inks (red, blue, moss, ochre, plum, ink), stuck on a little crooked like a sticker; or any picture
  dropped in (kept as a PNG of at most 128 pt). `ProjectStamps.swift` draws them, light and dark.
- Folders: a path and a mode. Git folders default to "Each thread gets its own copy" (or "Work right in it"); plain
  folders always work right in them. No folders is fine: threads share an empty scratch folder for the project
  (next to the copies folder, `scratch/<name>-<id>`).
- Coordinator: the agent the Lead uses; defaults to the agent used last. Threads can use any agent. PR 4 turns the
  project page into the coordinator's chat.

### The Agents side

Every Space has the Tabs | Agents switch (⌘J flips it). The Agents side lists:

- "+ New chat ⌘N": a chat outside projects.
- PROJECTS with +: each project's stamp and name, and a red count while a thread needs the person. The open project
  shows its ··· menu and, under its row, what the old project section showed: its folders, "Needs you · N", + (a new
  thread), the Lead, the threads with their tabs, the first-run card, and finished threads when asked for.
  "Archived · N" at the end brings archived projects back.
- CHATS: chats outside projects (open ones, then recent ones), with the agent's logo, title and how long ago.

Clicking a project opens its page: the chat box (placeholder "…for <project>"; its folders are set in
the project's settings, not in the chat box). Clicking the open project again stays on its coordinator (2026-12-16: it used
to go back to plain chats). The project a Space has open is remembered per Space (`aere.projects.openIn`).

The two sides (`ProjectSides.swift`, `BrowserWindowController+ProjectSides.swift`; built 2026-12-13 for project Spaces so that
agents' tabs don't clutter the person's own):

- The side is remembered per Space (`aere.projects.side`). A Space with no entry shows Tabs, so an update never hides
  anyone's tabs. A private window has no sides.
- **Tabs side:** the tabs agents opened sit in one virtual "Agent tabs" folder at the top of Today, each listed once, unless
  the person put one in Pinned, Favorites or a folder. Showing a tab of one's own (new tab, ⌘1…9, Command Bar) flips to Tabs.
- **Agents side:** a chat fills the window (`ProjectDeskView`, `aere.project.desk`), with "Pages it opened" in a column beside it.
  Leaving the side puts the view away; chats keep running.
- **Something needs the person while Tabs shows:** a red count on the switch's Agents half, and a card
  (`aere.project.answerCard`) that opens the thread. No other number is shown there.
- In the Command Bar, `@claude fix the login test` outside a project also offers "Start a project for this task…".
- A git folder with no commits yet has nothing to copy: its threads work right in it, and a notice says so.

Tests: `AgentPaneE2ETests+ProjectFlipSide.swift`.

### New project

From + by Projects, the Command Bar ("New Project"), File ▸ New Project…, the + menu by the Space dots, or folders
dropped on the sidebar (a folder that already has its project opens that project). The sheet
(`ProjectSheet.swift`): "New project", the name, the 12
stamps and 6 colours ("or drop in any picture"), "Folders agents can work in" with + Add folder (each row: name,
parent path · git / plain folder, the mode menu, ×), the note about scratch folders, the coordinator menu ("The one
you used last. Threads can use any agent."), Cancel and Create project. Only the name is required.

The ··· menu: Rename and change icon…, Folders… (both open the same sheet, editing), Change coordinator agent…,
Show threads that finished, Mute this project, Archive project. (Agent experience PR A replaced it with Rename…, Change
Icon…, Folders…, Mute Notifications and Archive: see `agent-experience-page.md`.)

### Several folders

A thread of a project with two or more folders gets a **workbench**: `<copies>/workbench/<project>/<thread>/`, with a
git worktree for each own-copy folder and a link for each work-in-it folder. The agent works in the workbench.
Agents that advertise ACP `sessionCapabilities.additionalDirectories` also get the real folders (the copies and
the linked folders) in `session/new` and `session/load`; others, Codex included, just get the workbench. Nothing
else about how an agent runs changes. A thread keeps the folders it began with, whatever leaves the project later, also over a
relaunch of Aere (`ProjectChatRecord.realFolders`, 2026-12-29; original layout and copy modes in `ProjectChatRecord.workbenchLayout`, 2026-12-31, lesson 2640). If a finished thread's workbench was removed, reopening recreates it at the exact saved path only from `workbenchLayout` — never from today's project folders or modes. Legacy records missing `workbenchLayout`, or threads missing one of their original folders, reopen without folders and show a notice. Closing the thread removes the workbench (asking first if a copy has
uncommitted changes), but not after a relaunch: then the launch sweep does. It removes workbenches left behind, the way it removes copies, and only ever
removes the links, never the folders they point at.

### Moving project Spaces over

At launch, once per store: every Space with a folder (schema v30 `spaces.project_folder`) becomes a project with
the Space's name, its folder (own copy for a git project, as before), a star stamp in the Space's colour, and the
Lead's agent (or the one used last) as coordinator. The project keeps the Space's id, so threads, reports, muting
and the Lead carry over. The Space stays an ordinary Space and opens its Agents side on the project. The folder is
cleared only after the project is saved, so running it again changes nothing.

Removed: "Make This a Project…" and "Stop Being a Project". "New Project from a Folder…" is now "New Project…".

### Ids

`aere.agents.newChat`, `aere.agents.newProject`, `aere.agents.project.<n>`, `aere.project.menu` (···),
`aere.agents.archived`, `aere.agents.chat.<n>`, `aere.agents.finished.<n>`; menu items `aere.menu.project.rename`,
`.folders`, `.coordinator(.<agent>)`, `.showFinished`, `.archive`, `.unarchive.<id>`, `aere.menu.muteProject`; the
sheet `aere.projectSheet` with `.name`, `.stamp.<shape>`, `.color.<colour>`, `.picture`, `.addFolder`,
`.folder.<n>(.mode/.remove)`, `.coordinator`, `.cancel`, `.create`.

### Tests

`AgentPaneE2ETests+Projects.swift`: a project with a name only (scratch folder), with two folders and a picture
(saved and read back), the ··· menu (rename, folders, coordinator, finished threads, archive and back), project
Spaces moved over once (run twice), a two-folder thread's workbench (worktree and link; removed on close), the sweep
removing a workbench (and only the link), `additionalDirectories` only for a fake ACP agent that advertises it, and
the Agents side with Projects and Chats in an ordinary Space (⌘J there). The older project tests now make
projects with `paneMakeProject` (the project takes the Space's id, as a moved-over one does).

### Screenshots

`docs/screenshots/agents-redesign/pr3/`: the Agents side with a two-folder project's thread, the New project sheet
(empty, and with two folders and a picture), and the project page with its ··· button, light and dark. The ··· menu
itself is a system menu and is not captured offscreen; its items are listed above.

### Review fixes (own review)

- A workbench of own copies only is reported removed (removing the last copy had already taken the empty folder).
- The launch sweep never follows a link, checks again that no chat works in a workbench right before removing its
  copies and links, and removes a workbench's links only when the workbench itself goes (a kept one still reaches
  its folders).
- A project Space whose folder is missing at move-over time keeps the own-copy default.
- Scratch folders are named by the project's id, so renaming keeps them.
- `start_thread` with `workplace: project_folder` works right in every folder of a several-folder project.

### Second review (PR 96)

- Moving project Spaces over clears a Space's folder only once its project's row is read back from the store (a
  failed save is tried again at the next launch).
- Projects are loaded once per store by identity; a new store (a relaunch in the same process) starts from its own
  rows.
- Saved chats carry their profile: Chats on the Agents side lists only the window profile's (older records, which
  have none, aren't listed there).
- The Command Bar lists the profile's projects again ("Open project", with the stamp): by name, and all of them for
  "project".
- Workbenches: a folder meant to get its own copy that can't (no longer git, no commits) is linked and the chat says
  so; a folder inside a bigger git project gets a copy of the whole project, the agent is told the folder inside it
  (and the chat says so); entry names never start with "."; empty folders are removed with `rmdir` only.
- `additionalDirectories` leaves out doubles, the working folder itself and folders that are gone.
- Whether a project's folder is there is checked off the main thread for the sidebar (a slow or unplugged disk can't
  stall the window).
- A dropped picture is read as a 128 px thumbnail off the main thread (files over 64 MB refused); nothing is decoded
  while dragging over.
- The launch sweep keeps the workbenches of recent threads; Folders… looks at each folder again (one that became a
  git project can get its own copy).

### Open

- Downgrading below schema 31 isn't supported: an older Aere would see none of the projects, and moved-over Spaces
  would no longer be projects there.
- Projects of a deleted profile stay in memory until the next launch (they're never listed; the store drops them).
- Not play-tested in the real app yet.

## PR 4: Coordinator

2026-12-14. The Lead becomes the project's **coordinator**, and a project's page becomes one continuous chat with it.
Supersedes `project-lead.md`.

### The coordinator chat

- Clicking a project opens its coordinator chat. There is no Lead row, no "Add a Lead" and no chooser. The header shows
  the project's stamp, its name and a `···` button (`aere.coordinator.menu`, the project's menu). Under it is the line
  "Coordinator · <agent>", then the project's folders as chips (`aere.coordinator.folder.N`), then the "How the
  coordinator works" chip (`aere.coordinator.mode`). The composer says "Message the coordinator…" and keeps its agent
  chip and permission pill.
- The chat is made on the first message, with the project's coordinator agent. It works in the project's first folder
  (or the scratch folder when the project has none). After that it is the same chat for good: opening the project
  again shows it.
- **Saved transcripts.** Every project chat (the coordinator and each thread) keeps a small JSON record in
  `Project Chats/` in Aere's storage. A record holds the agent, the session id, the folder, the title, the thread
  number, whether the thread is resolved, and up to 200 entries (each up to 20,000 characters, cards included). Past
  200, the oldest go and the chat starts with "Earlier messages aren't kept…". The records are read off the main
  thread at launch; a project opened before that's done waits for it, so it never gets a second coordinator. Deleting
  a project deletes its records, its "without asking" rules and its coordinator mode.
- **On relaunch**, the coordinator chat reopens its agent session (ACP `session/load`, or Codex's resume) and shows the
  saved transcript. If the agent can't reopen sessions, or that session is gone, the saved transcript still shows,
  with the notice "…carries on in a new session, starting from a summary." The agent then gets a summary of the chat
  so far as its first message, sent from "Aere · a summary of this chat so far" and at most 5,000 characters. A saved
  chat with no session id at all carries on from the summary too.
- **Changing the coordinator agent** (the project menu's "Change coordinator agent…"; since Agent experience PR A, the
  composer's agent chip): a coordinator that has been
  talked to carries on with the other agent from a summary, as Switch agent does. A chat that hasn't been talked to
  just restarts. When the coordinator isn't running, the change applies the next time the project opens.
- **Lead → Coordinator migration.** No stored setting or database column ever held "Lead": the project's coordinator
  agent column came in PR 3. What does carry the old name is the `aere-projects` skill file that Aere installed into
  each agent's skills folder. At launch, Aere rewrites only an installed `aere-projects/SKILL.md` whose text differs
  from the new one (`ProjectSkill.migrateInstalled`). Everything visible now says "coordinator".

### The threads panel

- When a project is open, a panel sits to the right of the chat. It has two tabs, "Threads" and a dimmed
  "Context · later", and a search field (`aere.threads.search`).
- Its groups are **Needs you · n**, **Working · n**, **Idle · n** and **Resolved · n** (Resolved starts folded).
  Headings are `aere.threads.group.*`; each heading's accessibility value is its count.
- A row (`aere.threads.row.N`) shows the agent's logo, the title, a status line, the time since it last changed, and
  a "!" stamp when it needs you. Clicking a row opens that thread; "Back to the coordinator" (`aere.threads.back`)
  returns. A thread that went to sleep when Aere quit is reopened from its record, keeping its number and history.
  Resolved threads are ones the person ended.
- **Ink ring.** When a row moves into Needs you, it slides in with a small overshoot, a red ring draws around it
  (~0.8 s) and a "!" stamp presses in. This plays once per question and then stays. Under Reduce Motion the ring and
  stamp simply appear.
- A **+** at the top of the panel (`aere.threads.newThread`) starts a thread.
- **The sidebar lists no threads.** A project's row shows only its stamp, its name, the needs-you count and `···`;
  the folder line, the "Needs you" pill and the + under it are gone. On the project's page the chat-chip strip at the
  top of the pane is hidden too: the panel replaces it. On the Tabs side, the Agents half shows a red count and the
  answer card, as before.

### Cards in the coordinator chat

Cards are entries that the person sees; none of them is sent to the agent.

- (2026-12-16) A started thread, a report and an ended thread are drawn as one quiet line, not a chip or card: see
  "Passing notes" in `agent-experience-page.md`.
- **A thread started**: a chip with the thread's label and title. Clicking it opens the thread.
- **Report**: what a thread reported with `report`.
- **Needs you · <thread>**: a thread's permission question. Its buttons are Allow once, Always allow in this project,
  Deny and View thread. Answering in any place (the card, the thread, or the Tabs side's answer card) clears every
  copy, and the card then says what happened ("Allowed once", "Allowed", "Denied", "No longer asked (its turn
  ended)").
  - Only the person answers. The coordinator has no tool that answers.
  - **No hidden text.** What an agent receives from another agent is exactly what the bubble shows (one function,
    `AgentPaneChat.sentText`, makes both). Aere starts it with its own line, "From the coordinator (an agent, not the
    person):" or "From thread t2 (an agent, not the person):", so provenance doesn't depend on the sending agent. The
    row has its own style (left-aligned, flat paper, accessibility label "From the coordinator" / "From thread t2").
  - "Always allow in this project" answers the agent **allow once** (it never picks the agent's own `allow_always`,
    which the agent would keep and Aere couldn't take back) and remembers a rule in Aere only. Taking the rule back
    works at once.
  - Only some questions offer it: reading, searching and editing (a rule per kind), Aere's own project memory (`aere:memory`)
    and safe project coordination tools (`aere:project`, `"Use this project’s Aere tools"` — never `project_setup`, never
    cross-project `message_thread(project:)`, never `resolve_thread(stop: true)`, never browser or external MCP tools, and
    `goesFurther` is always checked first), or running one command (the rule
    is that exact command plus the folder it runs in, e.g. "Run `npm test` in /…"). The command must come from a
    structured field of the tool's input (`command`, `cmd`, or `CommandLine`); a free-text reason (Codex's approval requests) never counts, and an input
    with anything beyond the command, its folder (`cwd` string), a description (string), a timeout (number), and Antigravity's benign metadata (`WaitMsBeforeAsync` number,
    `toolSummary` string, `NotificationTimeoutSeconds` number, or `BypassSandbox: false`) gets no rule (`BypassSandbox: true` and `IsDaemon`
    are always asked). Fetching, deleting, moving, switching modes and anything unclassified are always asked. The card
    offers the button only when the rule would hold for that very question (and on a chat's own `AgentPanePermissionCard`
    alongside every option the harness itself offers, in both coordinators and threads).
  - A kind rule answers on its own only when every file the tool works on (its locations, or the path in its input)
    is in the project's folders or the chat's own folder, links followed and `..` refused; a call naming no file is
    asked. It also holds only while the chat's latest message is the person's (not one from another agent). A command rule
    answers that exact command in that folder. The notice in the chat says which rule answered.
    A command rule holds only where Aere knows that the command runs in the chat's folder (`ProjectShellPlace`), and rules for
    changes and commands don't hold in a chat that only reads or plans. Where Aere can't tell, the person is asked.
    All standing rules (`read`, `search`, `edit`, exact commands, `aere:memory`, and `aere:project`) apply equally in both
    the coordinator and threads once explicitly granted, and can be revoked at once.
  - These standing answers are listed, and can be taken back, under the project menu's "Things threads may do
    without asking…" (`aere.menu.project.allowed`); since 2026-12-26 in the project's settings
    (`aere.context.allowed`).
- **Plan**: from `propose_threads`. One row per proposed thread, each with Start, plus Start all. Nothing starts until
  the person presses one. A started row shows its thread label.

### Tools

| Who | Tools |
| --- | --- |
| Coordinator | `list_threads`, `read_thread`, `start_thread`, `message_thread`, `read_reports`, `propose_threads`, `resolve_thread` (2026-12-18: resolves or reopens a thread on request, as the person's Resolve; a thread at work only with `stop`) |
| Thread | `list_threads`, `read_thread`, `message_thread`, `ask_coordinator`, `report` |

- **How the coordinator works**: it always has both `start_thread` and `propose_threads`; it starts threads itself and
  shows a plan card only when the person asks to see the plan or pick what starts. (The old "Starts threads" / "Plans
  first" choice was removed in Agent experience PR A.) The tool list depends only on the chat's role, so it never
  changes mid-session (context-budget.md).
- **The role, in the MCP server's `instructions`** (2026-12-14; reordered and strengthened 2026-12-17). Over a
  project chat's own connection, `initialize` answers one fixed paragraph for the chat's role FIRST, then the browser
  instructions (`ProjectMCPTools.coordinatorRole` / `threadRole`, from `AgentMCPServer.instructions(for:)`). The
  coordinator's says it plans and hands out the work and threads do it: one thread per independent part (a mockup and
  a build, several sites), all started in the same turn, with the reports combined for
  the person; work whose steps depend on each other goes to one thread; only a quick answer, a few lookups in the
  project's files (2026-12-26) or one small edit it does itself, because a thread is a
  whole agent of its own ([context-budget.md](context-budget.md)); it proposes threads only when the person asks to decide first. A thread's says to do its piece
  and `report`. Both say to read the aere-projects skill first. It is part of Aere's MCP answer, like the tool
  descriptions: no prompt is sent, and nothing the person or a page wrote is in it. Outside a project the instructions
  are unchanged. `start_thread` and `propose_threads` say when to use them in the same words; the skill's coordinator
  section opens "You plan and hand out the work; threads do it." Its description opens "MANDATORY FIRST STEP in an
  Aere project chat, that is when your MCP tools include start_thread or report", because what each harness shows
  differs (probed 2026-12-17 with tools/context-budget/role-probe.mjs): Antigravity shows only skill descriptions
  (server instructions and tool schemas are files it must open), Codex only the start of the instructions, Claude
  Code all of it. Why: an Antigravity coordinator asked to find game nights across many stores searched them all
  itself (2026-12-14), and one asked to mock up and build a feature read a plugin's "MANDATORY: Execute FIRST" skill
  instead of ours and built it itself (2026-12-17, bugs-and-lessons 2326).
- **Codex's role note** (2026-12-17, Sanskar's pick "Codex project chats only"). Codex 0.178 shows the server's
  instructions cut off inside one tool namespace's description and finds Aere's tools only by searching; with the role
  there it built the feature itself 21 of 21 times, whatever the wording (`role-probe.mjs act`). So a Codex project
  chat, and only that, also gets a fixed two-sentence note (`ProjectMCPTools.coordinatorNote` / `threadNote`) as the
  thread's `developerInstructions` on `thread/start` and `thread/resume` (`AgentChatSessionOptions.roleNote`). Those
  replace the person's own `developer_instructions`, so Aere reads them with `config/read` for the folder and sends
  the note followed by theirs, word for word; if the config can't be read, no note is sent. Delegated 3 of 3 with it.
  Every other agent keeps the no-injected-prompts rule; the background memory tidy gets no note (bugs-and-lessons 2327).
  Codex through the `codex-acp` adapter (when installed) has no such field and gets no note.
- **Guardrails on agents messaging each other:**
  - At most 3 messages a minute from one sender.
  - An exact repeat is dropped.
  - After 6 messages between threads with nothing from the person, threads may not message again until the person
    writes. The coordinator itself isn't stopped. (2026-12-24) Two projects' coordinators are: after 6 messages between
    them, both ways together ([project-to-project.md](project-to-project.md)).
  - A message to a busy thread waits until its turn ends (at most 5 wait).
  - Every attempt counts, including one to a thread that was asleep. If it can't be delivered (or the woken
    thread's agent can't start), that thread goes back to sleep; a message that didn't get through may be sent again.
- The `aere-projects` skill was rewritten. It has a routing rule (what goes to a thread, what the coordinator does
  itself, when to ask the person), a section each for the coordinator and threads, and the limits above.

### Parity

The same chat, cards, tools and skill work for Claude Code, Codex, Antigravity, OpenCode and Copilot. Reopening a
session needs the agent to support it; otherwise the chat carries on from a summary. The skill goes to each agent's
own skills folder (Copilot: `~/.copilot/skills/aere-projects`).

### Tests

`AgentPaneE2ETests+ProjectCoordinator.swift`:
- The coordinator chat: tools, cards, `ask_coordinator`, reports, and the threads panel's open and back.
- Surviving a simulated relaunch, both reopened and from a summary.
- The panel's groups, search, and the ink ring (plays once; the Reduce Motion path).
- Permission answers clearing everywhere, with only the person able to answer, and the standing answers.
- The plan card's Start and Start all (Plans first was removed in Agent experience PR A).
- The rate limit, the duplicate drop, the 6-exchange stop, and queued messages.
- (PR 97 review) No hidden text (the prompt equals the bubble), allow-once with an Aere-only exact-command rule and
  its revoke, which kinds may be allowed, kind rules refused outside the project or after an agent's message, and the
  sidebar showing only the project's row.

Screenshots are in `docs/screenshots/agents-redesign/pr4/`.
