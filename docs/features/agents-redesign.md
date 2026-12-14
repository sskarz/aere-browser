# Agents redesign (approved 2026-12-14)

Four PRs. This file grows one section per PR.

## PR 1: Settings

Settings ▸ AI Agents (`AgentsSettingsPage.swift`) now reads as the title, the master switch "Let AI agents use Aere" and
its note, then four blocks. Developer tools and Cursor are gone.

### The four blocks

1. **Your agents** (`AgentsConnectSection`, `aere.settings.agents.connect`). The subtitle
   `aere.settings.agents.connectSubtitle` reads "New chats start with the one you used last". There is one row per agent
   of the roster, in this order: Claude Code, Codex, Antigravity, GitHub Copilot and OpenCode. Each row has its logo, a
   plain-words status and its sign-in:
   - Claude Code: "✓ Ready · signs itself in — Uses your Claude plan".
   - Codex: "✓ Ready · signs in with ChatGPT", with the ChatGPT line under it (`AgentAccountsSectionView`): "ChatGPT plan ·
     Signed in as … · Sign Out".
   - Antigravity: "✓ Ready — Uses your Google account".
   - GitHub Copilot: "✓ Ready — Uses your GitHub account".
   - OpenCode: "✓ Ready · uses the keys below — N services". N is the number of rows in "Your own keys"; with no rows it
     reads "none added yet".
   - An agent that isn't on this Mac says "Not on this Mac yet" and has a **Set it up** button, which runs the same
     one-press setup as the Agent pane. An agent that is here but not set up says "On this Mac · needs a one-time setup"
     or "On this Mac · not connected to Aere yet".

   **Check again** (`aere.settings.agents.detectRefresh`) makes the launcher look for the agents again
   (`AgentPaneLaunching.forgetDetection()`). Presses while a load is running are ignored.

   The old "Agent programs on this Mac" section (`AgentsInstalledSection`) is folded into these rows and deleted. So are
   the long Claude and Copilot sign-in notes and Copilot's "can't connect for browsing" line.

   The accessibility values are unchanged (the roster's state), so Settings and the Agent pane still agree on every agent.
   Settings uses its own longer words for each state.

2. **Your own keys** (`AgentKeysSectionView`, `aere.settings.agents.keys`, file `Settings/Accounts/AgentKeysSection.swift`).
   The note reads "Optional. Only for agents that use them (today, OpenCode). Keys stay in your Mac's Keychain." It sits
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
   - **The ⋯ menu:** Change key… / Change address… / Connect again…, Check again, Remove…. Remove asks in the row
     (Remove / Keep, 6 s).
   - **What OpenCode receives at launch is unchanged.** Storage is the same `AgentCredentials` accounts, and the new
     metadata (`check`, `label`) is never read at launch.
   - **Logic:** the check code lives in `Aere AgentKit/AgentServiceCheck.swift` (`AgentKeyService`, `AgentLocalServer`,
     `AgentServiceCheck`, `AgentServiceCheckConfig`). The add / recheck logic is in `AgentCredentials` (`keyRows`,
     `addKey`, `addAddress`, `recheck`).
   - **Tests:** tests point `serviceCheckConfig` and `localServerAddresses` at `AgentServiceCheckFixture`. With the live
     config, the test host never asks the real services.
   - The old "Other AI services" part of `AgentAccountsSectionView` (part `.keys`) is deleted. That view is now only the
     ChatGPT line.

3. **What agents can do** (`aere.settings.agents.permissions`):
   - **Browse with Aere** (`AgentsBrowseRow`, `aere.settings.agents.browse`). Its button `aere.settings.agents.sitesToggle`
     reads "N sites ›" / "Hide sites" (value `shown` | `hidden`, folded each time the page is made) and unfolds the
     existing sites list (`AgentsSitesSection`). The list stays in the view tree while folded, so its count is known.
   - Use your signed-in tabs (`AgentsProfileSection`).
   - Read your history and the default for new chats (`AgentsPaneSection`).
   - The floating monitor (`AgentsMonitorSection`).

4. **▸ More** (`aere.settings.agents.moreToggle`, value `shown` | `hidden`, title "▸ More" / "▾ More"). Its summary
   (`aere.settings.agents.moreSummary`) reads "Running now · Activity log · Apps that connect without asking · Agents
   working at once".
   - It is folded by default and remembered in the same key as before, `aere.settings.agents.showAdvanced`.
   - Unfolded, it holds:
     - Connect agents automatically (`AgentsAutoConnectSection`; the switch keeps its id `aere.settings.agents.autoConnect`)
     - Running now
     - Activity log
     - Apps that connect without asking
     - Agents working at once (`AgentsRunLimitSection`, split out of `AgentsPaneSection`; the picker ids are unchanged)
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
| Your agents | `aere.settings.agents.connectSubtitle` |
| Your own keys | `aere.settings.agents.keys.*` (header comment of `AgentKeysSection.swift`) |
| What agents can do | `aere.settings.agents.browse`, `.browseNote`, `.sitesToggle` |
| More | `aere.settings.agents.moreToggle`, `.moreSummary`, `.autoConnectSection`, `.autoConnectNote`, `.runLimitSection` |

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
