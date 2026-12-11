# M18 Agentic browsing: plan (2026-12-10)

**Status:** plan only; nothing is built.

**Research behind it:**
- [`docs/research/agents-in-the-browser-2026-12-10.md`](../research/agents-in-the-browser-2026-12-10.md)
- [`docs/research/agents-plan-assessment-2026-12-10.md`](../research/agents-plan-assessment-2026-12-10.md)

**Goal:** you connect the coding agents you already use to Aere, talk to them inside the browser, and let them do browser tasks in clearly marked tabs. The design aims to be fast, light on tokens, and safe by default.

**Out of scope for now (owner, 2026-12-10):**
- mods and agent-made customization;
- agent-made extensions;
- a mod registry;
- whole-Mac computer use.

## Owner decisions (2026-12-10)

1. **Separate module.** Agents are their own feature area, separate from the on-device AI features (M16). Settings ▸ AI stays "on this Mac only". Agents get their own **Settings ▸ Agents** tab and are off by default. Rule P1 (nothing leaves the Mac) still applies to `Features/AI/`. It doesn't apply to Agents, which say on screen which provider they send to.
2. **Logged out by default.** Agent tabs use a separate **Agent profile**. A switch, "Let agents use my signed-in sessions", allows using your real profile. It is off by default. Turning it on shows a consent card that states the agent acts as you on the sites you grant, and the answer is saved with a timestamp. Even when it's on, each site still needs its own grant.
3. **Gemini by API key only.** Aere never launches `agy` (Antigravity's CLI) or a Gemini CLI that is signed in with a Google consumer account. A Google staff reply (Oct 2026) says a third-party app driving `agy` with a user's Pro/Ultra login is "not permitted under consumer plans, and it can get your users' Google accounts suspended". This is the difference from Claude: Anthropic's terms explicitly allow running the user's own, unmodified `claude`, signed in by itself; Google's don't.
   - Antigravity can still use Aere: you run `agy` yourself and add Aere's MCP server to its config. That is your own tool calling a local tool, which needs no login from Aere.
   - `agy -p` is also reported to hang without a terminal, and it has no ACP mode.
4. **Page console capture is allowed,** within limits:
   - it runs only in **agent tabs**;
   - logs are kept in memory only, in a capped ring buffer (200 entries / 64 KB per tab);
   - nothing is written to disk;
   - the script is removed when the tab leaves agent control.
   - This becomes the third page-world script, and it gets its own line in the architecture doc.

## Architecture

```
 Claude Code · Codex · Gemini CLI · Cursor · Antigravity · Copilot          Aere's Agent pane (phase 5)
      │ stdio MCP            │ shell                                          │ ACP / codex app-server
      ▼                      ▼                                                ▼
   aere mcp            aere <command>        (one helper binary, Contents/Helpers/aere)    AereAgentKit.framework
      └──────────┬───────────┘                                                (ACP client, Codex client, OAuth,
                 │ Unix socket <storage root>/Agents/aere.sock (0600, code-signature check)   credentials)
                 ▼
          AgentBridge (app) ── AgentSession (one per connection or pane chat)
                 │
   ┌─────────────┼─────────────────┬──────────────────┬──────────────────────┐
 Perception    Actions           Waits             Sessions + safety       Developer data
 (aere-agent   (AgentInput:      (navigation,      (Agent profile, agent   (console ring,
  world:        NSEvent click/   DOM quiet,        tabs + marking, grants,  errors, resource
  snapshot,     type/keys,       painted)          navigation policy,       timing; agent
  refs, diff,   value-set for                      approval cards, audit    tabs only)
  text, find)   select/date,                       log, take over)
                uploads, dialogs)
```

**Where the code lives:**

| Part | Location | Why |
|---|---|---|
| Driver, bridge, sessions, safety, Settings ▸ Agents, the pane's UI | `Aere Browser/Agents/` (new top-level folder in the app target, **not** under `Features/AI/`) | Needs app types (`Workspace`, `WebKitTab`). Contains no model-provider code, so `ai-guard.sh` is unaffected. |
| Talking to models and agents: ACP client, `codex app-server` client, OpenAI / OpenRouter OAuth, `AgentCredentialStore` | **`AereAgentKit`**, a new framework target in `Aere AgentKit/` | Keeps provider names (`model_provider`, …) out of `Aere Browser/`, so `ai-guard.sh` keeps protecting the on-device code. Has no app types; the app supplies protocols. |
| `aere` helper (MCP server over stdio + CLI) | New command-line target `aere`, embedded at `Contents/Helpers/aere` | One binary for both front doors. It only relays to the app's socket. |
| New guard | `tools/ai-guard.sh` gains: `Aere Browser/Features/AI/` must not reference `Agents/` types or `import AereAgentKit` | Keeps on-device AI and cloud agents apart. |

**Reserved numbers:**
- schema **v29** (`agent_grants`, `agent_audit`);
- lessons **#1450–#1549**;
- E2E slots: 1 (driver), 2 (sessions and safety), 3 (front doors / settings).

## Phases

The usual working style applies: build → overseer review → adversarial QA, with E2E tests for each phase and docs kept current.

### Phase 0: groundwork (Lead, small)

1. Record the decisions above in `docs/current-state.md` and the architecture doc.
2. Schema v29:
   - `agent_grants(profile_id, origin, level 'read'|'act', scope 'folder', expires_at, created_at)`;
   - `agent_audit(id, profile_id, session_id, agent, at, tool, origin, action, decision, grant_scope)`, kept 30 days.
3. Targets: `AereAgentKit` (framework) and `aere` (tool), with the same Swift settings as the app. Embed the helper and sign it with the app.
4. Identity: `AereBuildIdentity.agentKeychainServicePrefix` and `agentSocketPath`. Dev, Release and each test slot get their own socket and Keychain prefix.
5. Update `ai-guard.sh` with the new rule.
6. Settings key namespace `aere.agents.*`: master switch off, "use signed-in sessions" off.

### Phase 1: agent driver, in-process (the core; can run in parallel with Phase 4)

**Perception (`Agents/Driver/`)**
- An `AgentPageFeature` registered through `AerePageFeatures`. It runs in its own content world, `aere-agent`, installed in all frames, but only for agent tabs or tabs an agent session was given.
- The snapshot engine is a port of Playwright's `roleUtils`, `ariaSnapshot`, distiller and `snapshotDiff` (Apache-2.0, credited in `THIRD_PARTY_NOTICES.md`).
- **Aere's format** (see the assessment doc), one line per node:
  - ids encode the role (`b7` button, `a9` link, `t14` textbox, `L12` folded list);
  - ids are stable for the document's life; the ref map is `WeakRef`s in the isolated world, which the page can't see;
  - repeated items fold to `N items, showing k (more: Lx)`;
  - long text is cut with a `more` ref;
  - open modals scope the snapshot;
  - unnamed controls get hints (`hint=icon:trash in:"Blue mug"`);
  - snapshots have revisions (`r7`), and the reply is a diff when it is smaller than the full snapshot.
- Modes: `overview` (default), `interactive`, `text`. Subtree reads by ref; `find(query)` searches text or regex.
- Frames: each frame says hello and the native side keeps its `WKFrameInfo`. Frame refs get a prefix (`f2b4`). Cross-origin frames are offset by the rect the parent reports.
- Page text reuses `AIPageText`. Screenshots use `takeSnapshot`, scaled to ≤ 1,280 px or cropped to a ref, with optional numbered boxes drawn natively.

**Actions (`Agents/Driver/AgentInput.swift`)**
- Move `clickDirectly`, `pressKey` / `typeKeys` and `visibleCenter` from the E2E harness into the app.
- Before each click, a probe in the agent world scrolls the element into view, rejects disabled, inert or hidden targets, and hit-tests the point. If something covers it, the reply names it: "covered by b12 'Accept cookies'".
- **Click:** a real `NSEvent` at the element's point.
- **Type:** click to focus, ⌘A, `insertText` for the text, and the last character as a real key press so autocomplete reacts.
- **`<select>`, date and time inputs:** set the value and dispatch `input` / `change`. Their native pickers are never opened.
- **Uploads:** through `openPanelResponder`, only from folders the user granted.
- **Dialogs:** through `TabWebState.pendingPrompt`.
- **Downloads:** always ask.

**Waits and replies**
- A wait finishes on whichever comes first:
  - a navigation commit or finish;
  - 80 ms with no DOM changes (counting only the first style change per element), capped at 800 ms for in-page updates and 3 s for navigations;
  - the page has painted (`_doAfterNextPresentationUpdate:`, guarded).
- Every action replies with an effect line plus a diff, e.g. `ok click b7 → nav … (412 ms)` followed by `r8 Δ …`.
- Errors say what to do next: a stale ref names the nearest match; a covered element names what covers it.
- `batch(steps[])` stops at the first failure and returns one diff at the end.

**Developer data (agent tabs only)**
- Console: the page-world ring buffer from decision 4.
- JS errors: `error` / `unhandledrejection` events, caught from the agent world.
- Requests: resource timing from `PerformanceObserver` (address, type, duration, status where the engine supports it).

**Speed:** the next snapshot is computed while the model is still thinking. It only reads the page, so it's safe.

**Tests**
- Class `AgentDriverE2ETests` against `LocalHTTPFixtureServer`: forms, lists, modals, iframes, shadow DOM, contenteditable, select/date, uploads, dialogs.
- An offline **coverage test**: each fixture lists its critical elements and texts, and the default snapshot must keep 100 % of them. It needs no model and runs fast in CI.
- `AGENT-METRIC` lines: snapshot time and size at 1k / 10k / 50k nodes, click-to-handler latency, settle time.

### Phase 2: agent sessions and safety (after Phase 1's driver API exists)

**Agent profile**
- A dedicated profile with its own data store (`WKWebsiteDataStore(forIdentifier:)`), created when agents are first switched on. It is hidden from the normal profile switcher and labelled "Agent".
- **Agent tabs** belong to an "Agents" Space in that profile, unthrottled in the background (never put to sleep while a task runs; `inactiveSchedulingPolicy = .none` or an ordered-back agent window).
- When the "use signed-in sessions" switch is on, a session may open its tabs in the user's current profile instead, and each site still needs a grant.

**Marking agent control**
- An agent colour ring on the row and the page card.
- "<Agent> is browsing" in the address pill.
- A Scribble agent cursor that shows each click.
- "Take over" and "Give back" buttons.
- Any real click or key press pauses the agent (`lastUserInputAt`).
- ⌘. stops it, as do Esc twice.

**Grants**
- Per origin, either **read** or **read + act**. Scopes: once, task, session, or **folder** (persistent, with an expiry; edited only in Settings ▸ Agents).
- Grants come **only** from an Aere-drawn card ("<Agent> wants to open github.com · Read / Read and act / Deny", answers guarded for 0.5 s) or from the user typing the address. A tool call can never create one.

**Enforcement (in `WebKitTab`'s navigation and pop-up policy)**
- Every main-frame navigation **and every redirect** is checked against the read set.
- Pop-ups and `target=_blank` links inherit the session and are checked.
- A cross-origin form POST counts as an act.
- Actions in frames are allowed only where the frame's origin (from `WKFrameInfo`) is granted.
- External URL schemes are blocked; downloads always ask.
- Optional strict mode: a per-session content rule list blocks third-party requests outside the grants.

**Hard blocks (even with a grant)**
- Never typed into: password, card and one-time-code fields (the detection from the existing password and address scripts is reused).
- Never opened: checkout and payment pages, OAuth consent screens, account-security pages, extension stores, `file:` and `about:` pages.
- No autofill in agent tabs.
- Never in private windows.
- Banking, medical and government sites need watch mode: the tab must be in front.

**Audit log**
- Uses `agent_audit` (v29). Typed text is stored as length and field kind only.
- Viewable and exportable from Settings ▸ Agents.
- Kept 30 days; cleared by Clear Browsing Data only if ticked.

**Tests:** `AgentSafetyE2ETests` covers:
- redirect, pop-up, form POST and iframe escapes;
- blocked fields; grant scopes and expiry;
- take over; the audit content.

Adversarial QA should try prompt-injection pages that tell the agent to go elsewhere.

### Phase 3: front doors (MCP server + CLI)

**`AgentBridge`**
- Runs a socket server inside the app.
- Each connection's code signature is checked; outside tools (`claude`, `codex`, …) are told apart by the helper's signature, not the caller's.
- One connection is one `AgentSession`. The first time an agent connects, Aere shows a consent card naming it ("Claude Code wants to use Aere", taken from MCP `clientInfo`) with Allow once / Always / Deny.
- If the app isn't running, the helper starts it hidden.

**MCP tools**
- **Browser** (12, one-line descriptions, ≤ 1.5k tokens in total):
  - `navigate`, `read`, `find`, `click`, `type`, `fill`, `select`, `key`;
  - `scroll`, `wait`, `tabs`, `screenshot`.
- **Plus:**
  - `batch`;
  - `console`, `network`, `inspect` (a developer group that is on by default for coding agents);
  - `handoff` (asks the user to log in or solve a CAPTCHA, then continues);
  - `run(js)`, behind a permission in the agent world only, never the page.
- **Rules:**
  - Names follow Anthropic's browser toolset.
  - Server instructions are ≤ 250 tokens.
  - Full snapshots and screenshots are sent as `resource_link`s, not inline, unless asked for.
  - Tools carry `readOnlyHint` / `destructiveHint`.
  - All page text is wrapped as untrusted content with a fresh nonce.

**CLI and skill**
- `aere read`, `aere click b7`, `aere batch file.json`, `aere run script.js`, using the same formats.
- A `SKILL.md` covers Claude Code, Codex and Gemini CLI.

**One-click setup (Settings ▸ Agents ▸ Connect)**
- Shows and, after you confirm, writes the config for:
  - Claude Code (`claude mcp add --scope user aere -- <helper> mcp`);
  - Codex (`~/.codex/config.toml`);
  - Gemini CLI (`~/.gemini/settings.json`);
  - Antigravity (`~/.gemini/config/mcp_config.json`);
  - Cursor (`~/.cursor/mcp.json`).
- Comments and existing entries in those files are kept. It can also install the skill.

**Tests:** `AgentBridgeE2ETests` (socket, consent, sessions, tool calls through the real helper).

### Phase 4: Settings ▸ Agents, onboarding and credentials (can run in parallel with Phase 1)

**Settings ▸ Agents** (an 8th tab)
- master switch;
- installed agents found through the login shell (`claude`, `codex`, `gemini`, `copilot`, plus `claude-agent-acp` / `codex-acp` when present);
- Connect buttons;
- accounts and keys;
- agent profile vs signed-in sessions;
- the folder of sites;
- the audit log; the console capture switch.

**Onboarding**
- One opt-in step in Customize, worded "Use your coding agents in Aere", off by default. It explains and opens Settings ▸ Agents; it doesn't sign you in.

**`AgentCredentialStore` (in `AereAgentKit`)**
- Copies the shape of `KeychainPasswordStore`, with its own prefix. Items are `WhenUnlockedThisDeviceOnly`, never synced, and reading a secret asks for `LAContext` confirmation.
- An in-memory store is used under tests; everything is removed with its profile.

**Sign-in options**

| Option | Notes |
|---|---|
| **Sign in with ChatGPT** | OpenAI's open-source flow: loopback `127.0.0.1` + PKCE, `dynamic_agent_client`, rotating refresh tokens, refreshed one at a time per account. |
| **Connect OpenRouter** | PKCE; the key is pre-filled with a $10 limit and a 30-day expiry. |
| **API keys** | Anthropic, OpenAI, Gemini (AI Studio / Vertex), OpenRouter. |
| **Local model** | Ollama / LM Studio base URL, no key. |
| **Claude** | **No sign-in button**: "Uses your installed Claude Code" plus an API-key alternative. |

Copilot uses its own CLI login.

**Passing a credential to an agent process**, in order of preference:
1. the CLI's own login, so Aere passes nothing;
2. stdin or a pipe;
3. an environment variable on the direct child only, with the user's own `*_API_KEY` variables removed.

Never in process arguments, and never written to a file.

**Tests:**
- `AgentSettingsE2ETests`: the tab, detection against fake CLIs on a fake PATH, the credential store round trip, onboarding.
- OAuth flows are tested against a fixture authorization server. Real providers are opt-in only.

### Phase 5: Agent pane (agents inside Aere)

**Status: built (2026-12-11, branch `orch/pane`).** What was built, how it differs from this plan and what was verified: `docs/features/m18-agent-pane.md`. Differences: Codex uses `codex app-server` when `codex-acp` isn't installed (its own Codex login, not a ChatGPT sign-in in Aere); Claude Code gets no Anthropic key (its own login only); terminal stays off even with a project folder (only `fs/*` is offered there); agents from the ACP registry are not offered. Verified on the real `codex app-server` only.

**Owner decisions (2026-12-10):** the pane is docked on the right of the page card with a resizable divider (mockup A). "Watch" mode (mockup D): the agent's live tab opens as a tab on the right beside the chat, with its ring, cursor and Take over, so watching a risky step is a mode, not a layout. External agents (MCP / CLI) show their activity in the pane condensed, with details on demand. The agent monitor (picture in picture, always shown while an agent acts, Settings switch; view-only with an explicit Take over button; system notification when it needs you) ships first, as M18b.

**`AereAgentKit` clients**
- An ACP client (JSON-RPC over stdio).
- Supported agents:
  - `claude-agent-acp` (your Claude Code login, or an Anthropic key);
  - `codex-acp`, or `codex app-server` when you signed in with ChatGPT in Aere;
  - `gemini --acp` started with `GEMINI_API_KEY` only;
  - `copilot --acp --stdio`.
- An agent from the ACP registry is added only after confirmation.

**The pane**
- A sidebar or card pane (`aere.agentPane`): pick an agent, see chat, thoughts, tool calls and plan streamed in.
- `session/request_permission` shows as Aere's guarded card; Esc sends `session/cancel`.
- Each chat's `session/new` passes Aere's MCP server with a **per-session token** tied to that session's grants.
- File-system and terminal capabilities are off, unless you pick a project folder.

**Context chips**
- On by default: the current tab's URL and title.
- One message at a time: page text, the selection, the list of open tabs (query strings removed).
- Per agent, off by default: history.
- Never: passwords, addresses, cookies, private windows.
- What was sent is recorded in the audit log.

**Tests:** `AgentPaneE2ETests` with a **fake ACP agent** (a script in the test bundle): streaming, permissions, cancel, MCP injection, context chips. Real agents are opt-in.

### Phase 6: benchmark and tuning

- **Aere-30:** 30 fixture tasks (forms, long lists, single-page-app state, admin tables, hard input, extraction), each with a programmatic checker.
- Driven by `claude -p` with only Aere's MCP, against Playwright MCP and agent-browser.
- Records success, steps, tokens (cached / uncached), seconds (model vs Aere), and recoveries; opt-in through `tools/agent-bench/`.
- Real-page token counts with the `count_tokens` endpoint: GitHub PR, a search page, an inbox, Hacker News, Wikipedia.
- Later: a WebArena-Verified Hard slice and an Online-Mind2Web slice.

## Budgets (acceptance targets, measured in Phase 6)

| Item | Target |
|---|---|
| MCP tool definitions | ≤ 12 core tools, ≤ 1.5k tokens |
| Action reply | p50 ≤ 150 tokens, p95 ≤ 600 |
| Full read | GitHub PR ≤ 4k tokens; a 48-card search page ≤ 3k |
| Aere-side time | action + settle + diff p50 ≤ 150 ms (excluding the network); read ≤ 50 ms for 1,500 nodes |
| Idle cost with Agents on and nothing connected | 0 timers, 0 scripts in non-agent tabs; socket listener only |
| Console capture | agent tabs only; ≤ 64 KB per tab in memory; 0 bytes on disk |
| Aere-30 | success ≥ Playwright MCP on the same model, with fewer tokens per task |

## Order and parallel work

```
Phase 0 ──► Phase 1 (slot 1) ──► Phase 2 (slot 2) ──► Phase 3 (slot 3) ──► Phase 5 ──► Phase 6
        └─► Phase 4 (in parallel with Phase 1; owns Settings ▸ Agents, onboarding and AereAgentKit credentials)
```

Phases 1 + 2 + 3 deliver the first usable result: your own Claude Code, Codex, Gemini CLI, Cursor or Antigravity driving Aere safely. Phase 5 is the "agents inside the browser" experience.

## Risks

- **Private WebKit APIs** (`_doAfterNextPresentationUpdate:`, `_windowOcclusionDetectionEnabled`, `_frames`): guarded, with public fallbacks.
- **Cross-origin frame coordinates** once WebKit's Site Isolation ships.
- **Sites that check `document.hasFocus()`** in a background agent window.
- **Prompt injection.** It is reduced (grants come only from the UI, the act set is separate, untrusted-content wrapping, hard blocks), not solved. A later step: before each act, Aere's on-device model checks the action's metadata (like Chrome's critic).
- **Provider terms can change.** Anthropic's position on ACP use with a subscription was in flux in June 2026; check again before shipping Phase 5.
- **macOS permissions follow the bundle id,** so Dev, Release and every test slot each need their own sockets and Keychain items. Tests must never use the real ones.
