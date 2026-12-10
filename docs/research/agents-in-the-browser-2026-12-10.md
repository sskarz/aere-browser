# Agents in the browser: research summary (2026-12-10)

Four research agents covered four areas: the new agentic browsers, how browser use and computer use work, how coding agents connect to a browser, and what WebKit allows. For the open-source projects (BrowserOS, Nanobrowser, Fellou's Eko, browser-use, Stagehand, Playwright, Chrome DevTools MCP, Magnitude, Skyvern, Notte), the agents read the actual code. Vendor benchmark numbers are **self-reported** unless marked otherwise.

---

## TL;DR

1. **Your idea is where the field is heading, and one open-source browser already does it.**
   - BrowserOS (an AGPL Chromium fork) pivoted in 2026 to "a browser for your agents". It does two things:
     - It is an **MCP server**, so Claude Code, Codex, Cursor, Antigravity and others can drive it. It writes that config into 7 agents with one click.
     - It is an **ACP client**: its sidebar starts *your own* Claude Code, Codex or Gemini CLI and hands each one the browser's MCP address.
   - Opera Neon added an MCP Connector so outside agents can drive your real tabs.
2. **No existing agent can drive Aere today.**
   - Every built-in "browser" feature needs Chromium: Claude in Chrome / `claude --chrome`, Codex `@Chrome`, Antigravity's browser subagent, the Gemini CLI browser agent, and Playwright MCP's extension mode. Each depends on CDP (Chrome DevTools Protocol) or a Chrome extension.
   - But **every one of these agents can load any MCP server**. So Aere has to *be* one.
3. **"Fastest / most accurate" browser use is mostly harness design, not a magic model.** The winning recipe:
   - an accessibility tree with stable element refs, not screenshots;
   - trusted input events;
   - **several actions per model call**;
   - every action returns "what changed";
   - event-based waits instead of sleeps;
   - cache-and-replay of steps that worked.
   Vision (screenshot + coordinates) is the fallback for canvas apps.
4. **WebKit can do all of this without CDP.**
   - JavaScript in an isolated content world builds the tree.
   - `NSEvent`s sent into the web view are trusted input, and **Aere's E2E harness already does this** (`clickDirectly`, `pressKey` / `typeKeys`).
   - `takeSnapshot` gives screenshots; the existing open-panel and dialog hooks handle uploads and dialogs.
   - Playwright's WebKit is a 922 KB patch fork, so it is not usable in a shipping app.
5. **The open gap is security and polish for developers.**
   - BrowserOS's local MCP endpoint has *no token*: any local process can drive your signed-in browser.
   - Nobody combines enforced per-agent scoping, a separate agent profile, human hand-off and native features for developers (localhost dev servers, console, network). Aere can.

---

## 1. Who's doing what

| Browser | Open? | Whose agent | How it sees the page | How it acts | MCP / protocols | Worth noting |
|---|---|---|---|---|---|---|
| **BrowserOS** | AGPL-3.0, Chromium fork | **Yours** (Claude Code, Codex, Gemini via ACP) or a bring-your-own key / Ollama | CDP accessibility tree + `[ref=eN]`, interactive-only mode, `diff` mode | CDP `Input.dispatchMouseEvent` on a point it has checked is not covered; one DOM-click fallback; `run` = agent-written JS against a browser SDK | **Server** at `127.0.0.1:9200/mcp` (Rust, no token) + **ACP host** | See the list below the table. |
| **Nanobrowser** | Apache-2.0, extension | Bring your own key | Accessibility outline with refs, 30k-character budget | Raw CDP via `chrome.debugger` | none | See the list below the table. |
| **Perplexity Comet** | closed | Perplexity's (cloud sessions) | unverified | hidden built-in extensions | was an MCP client (stdio), disabled after the SquareX report | Repeatedly broken by prompt injection (Brave, LayerX "CometJacking", Guardio, Trail of Bits) |
| **ChatGPT Atlas** | closed | OpenAI | — | — | — | **Retired Aug 2026**: moved into the ChatGPT app + a cloud browser + a Chrome extension. "The browser is a feature, not the destination." |
| **Dia** (Atlassian) | closed | its own | unverified | unverified | MCP **client** with OAuth | "Out of Process Web Page Reading" for security; an on-device router model |
| **Opera Neon** | closed | its own (mostly local) | DOM + layout, not pixels | — | **Server** (MCP Connector: reading on by default, acting off by default, OAuth via a proxy) + client | Lets Claude Code / n8n drive your logged-in tabs |
| **Fellou** (Eko is MIT) | framework open | its own | Set-of-Mark: numbered boxes drawn on a screenshot | extension scripting | client | The planner writes an XML task graph of sub-agents; Brave showed navigation alone hijacked it |
| **Genspark / Strawberry / Sigma / Donut / Xplor** | closed | own | unverified | unverified | Genspark: a "store" of 700+ MCP tools | Strawberry: "companions" that pause before sending |
| **Chrome auto browse** | closed | Gemini | unverified | — | **WebMCP** (pages declare tools) + Chrome DevTools MCP for coding agents | See the list below the table. |
| **Edge** | closed | Copilot | undocumented | — | — | Copilot Mode retired; "Browse with Copilot" (M365 Premium) |
| **Brave Leo** | open browser | Leo | — | visible tab | — | **Separate logged-out profile**; an alignment checker model that sees no page content; deliberately no per-site prompts |

**BrowserOS, in detail:**
- Each agent session gets its own coloured tab group.
- An overlay blocks your input while the agent works; "take over" stops it.
- `request_help` hands logins and CAPTCHAs to you.
- **Passwords are filled natively and never reach the model.**
- Every page string is wrapped in delimiters marked "untrusted" with a fresh random nonce each call.
- Audit log and session replay are built in.

**Nanobrowser, in detail:**
- A deterministic "sensitivity classifier" asks before send, delete or upload, and hands pay, password and code steps to the human.
- Loop guards: a nudge after 2 calls that do nothing, a stop after 3.

**Chrome auto browse, in detail:**
- **User Alignment Critic:** a second model sees only the action's metadata, never the page, and can veto it.
- **Agent Origin Sets:** read-only vs read-write sites per task.

**Patterns:**
- An accessibility tree with refs has won over screenshots.
- Agent tabs are kept apart (tab group, new tab, separate profile).
- Human hand-off for logins, CAPTCHAs and payments is a real tool.
- MCP runs in both directions.
- Everyone says prompt injection is **unsolved**.
- Every browser on the list whose engine is known is Chromium. **There is no WebKit agentic browser.**

---

## 2. How browser use actually works

### The loop and where the time goes

observe → model → act → wait → verify, repeated.

- **Step cost:** 3–10 s per step, 60–100 s per task.
- **Browser time is significant:** browser operations (not the model) were **39–62 % of task time** in a Fireworks/Notte study.
- **Output tokens are what cost time:** browser-use measured them at about **215× slower per token than input**, so the fast harnesses keep each action to about 10–15 output tokens.
- **Screenshots cost time too:** each screenshot adds about 0.8 s of model time.

### Perception (how the page reaches the model)

| Approach | Used by | Verdict |
|---|---|---|
| **Accessibility tree + stable refs** (YAML/text lines like `[e14] button "Sign in"`) | Playwright MCP, Chrome DevTools MCP, browser-use 1.0, BrowserOS, Nanobrowser, Anthropic's browser tool | **Winner.** Cheap in tokens, precise, refs map straight to elements. |
| DOM walk with numbered interactive elements | old browser-use, Notte, Skyvern | The predecessor; heuristics still useful. |
| Screenshot + pixel coordinates | Magnitude, Claude / OpenAI / Gemini computer use, UI-TARS, Fara-7B, Holo | Fallback for canvas, video, Figma, remote desktops. Needs a strongly grounded model. |

**Tricks worth copying (from the code):**
- **Refs stay stable across snapshots.** Playwright reuses a ref while role and name stay the same; Anthropic's tool never renumbers until the tab navigates and reports an error for a stale ref.
- **Refs only for elements that are visible *and* receive pointer events.** Hit-test the centre with `elementFromPoint`; treat `cursor:pointer` as interactive (browser-use's "genius fix").
- **Filter text with `checkVisibility({checkOpacity:true})`.** The accessibility tree keeps opacity-0 text such as pre-rendered "Success!" banners, which agents then report as success.
- **Diffs and "new since last look" markers** (`*` in browser-use, `+`/`-` lines in Playwright MCP) shorten each step's input.
- **Smart truncation:** keep the first 80 % and the last 20 %, because a dialog's Submit button is usually last.
- **Noise removal** (Playwright's distiller): unwrap single-child generic nodes, drop nameless images, merge text.

### Actions

- **Use trusted input, not `el.click()`.** JS clicks are `isTrusted == false`, skip pointerdown and hover handlers, and some sites reject them.
- **Probe before clicking.** Scroll into view; reject disabled, inert or hidden targets; hit-test. If the target is covered, return "covered by [ref] Cookie dialog" so the model closes the dialog instead of retrying.
- **Typing:** click to focus, select all, insert the text in bulk, then **send the last character as a real key press** so autocompletes react (browser-use).
- **Never click `<select>` or date inputs.** Set the value and dispatch `input` + `change`. Their pickers are drawn outside the page; on macOS they are native menus that block.
- **Every action returns** `navigated to <url>` / `page changed` / `no change`, so the model verifies without spending a turn.

### Speed tricks, roughly by impact

1. **Several actions per model call.** Batches that stop at the first failure (Claude, OpenAI), or **"code mode"**, where the model writes a small program. browser-use 1.0 now runs Python cells in a REPL; a "CUAWright + GPT-5.5" harness reported 89.4 % on Online-Mind2Web.
2. **The fresh observation rides on the action result**, ideally as a diff. That saves one model turn per step.
3. **Text first; screenshots only when asked for.**
4. **Prompt-cache-friendly layout:** history first, the fresh page state last; prune old screenshots so the cached prefix holds.
5. **Event-based settling instead of sleeps:** wait for 80 ms of DOM quiet, capped at 800 ms (3 s for navigations); ignore requests older than 1.5 s, since those are long-polls.
6. **Action caching and replay.** Stagehand, Hyperbrowser and Skyvern store each successful step. Replays need no model call; on a miss they fall back to the model and update the cache ("self-healing").
7. **Small specialised models.** Browser Use's `bu-fast`, Microsoft's Fara-7B, H Company's Holo2 as a "grounding" model under a big planner.
8. **Freezing the page while the model thinks** (Agent Browser Protocol, a Chromium fork) removes stale-state errors.

Nobody was found doing speculative execution or streaming actions mid-generation.

### Accuracy claims (be sceptical)

| Benchmark | Claim | Caveat |
|---|---|---|
| Online-Mind2Web | Browser Use Cloud 97 %, GPT-5.4 computer use 93 %, ABP + Opus 4.6 90.5 %, UI-TARS-2 88.2 % | Self-reported, each with its own judge. **The independent Princeton HAL run: best 42.3 %.** |
| WebVoyager | 89–99 % for nearly everyone (Surfer 2 97.1 %, Magnitude 93.9 %) | Saturated; stale tasks get excluded. |
| OSWorld-Verified (whole computer) | 85–86 % for top models, ~72 % human | Self-reported system cards. |

The real gains come from the harness (perception, batching, verification, planner + grounder), not from benchmark numbers.

### The model vendors now publish browser tool contracts

- Anthropic's `browser_toolset_20260801`: 27 tools; `read_page` returns an accessibility tree with `[ref_N]` tags, plus `find`, `form_input`, batching.
- OpenAI's `BrowserToolset` and its code-execution mode.
- Gemini's `computer_use` tool.

All are **executed by your code**, so Aere can be a native executor for the exact shapes the models were trained on.

---

## 3. Connecting your agents (Claude Code, Codex, Antigravity, Gemini CLI, Cursor)

### Direction A: Aere as an MCP server (agents drive Aere)

Every agent supports stdio MCP, so ship a small helper, `Aere Browser.app/Contents/Helpers/aere-mcp`. It relays stdio to the running app over a 0600 Unix socket, and the app checks the caller's code signature. Optionally add an HTTP endpoint on `127.0.0.1` with a Keychain bearer token, rejecting any request carrying an `Origin` header. That is the MCP spec's DNS-rebinding rule, which the official SDKs don't enforce by default.

One-line setup per agent (Settings ▸ Agents could write these after confirming):

```bash
claude mcp add --scope user aere -- "/Applications/Aere Browser.app/Contents/Helpers/aere-mcp"
```

```toml
# ~/.codex/config.toml
[mcp_servers.aere]
command = "/Applications/Aere Browser.app/Contents/Helpers/aere-mcp"
```

```json
// Gemini CLI ~/.gemini/settings.json · Antigravity ~/.gemini/config/mcp_config.json · Cursor ~/.cursor/mcp.json
{"mcpServers":{"aere":{"command":"/Applications/Aere Browser.app/Contents/Helpers/aere-mcp"}}}
```

**Tool set.** Use Playwright / Chrome DevTools-style names so models' habits carry over:
- **Read:** `list_tabs`, `snapshot`, `page_text` (Aere's existing `AIPageText`), `screenshot`, `find`, `console_messages`, `network_requests`.
- **Act:** `navigate`, `click{ref}`, `type{ref,text}`, `fill_form`, `press_key`, `scroll`, `select_option`, `wait_for`, `handle_dialog`, `upload_file`.
- **Gated:** `evaluate`, run in an isolated world and approved per call.

### Direction B: Aere as an ACP client (your agent in Aere's sidebar)

**Agent Client Protocol (ACP)**, from Zed, is JSON-RPC over stdio with the agent as a subprocess.
- **Agents that speak it (56 listed):** Claude Code (via the `claude-agent-acp` adapter), Codex (`codex-acp`), `gemini --acp`, `copilot --acp`, Cursor CLI, OpenCode, Goose and others. Apple's **Xcode 27** adopted it.
- **Messages:** you send `session/new` and `session/prompt`; you receive `session/update` streams (text, thoughts, tool calls, plans) and `session/request_permission` (show it as Aere's guarded permission card); you send `session/cancel` (Esc).
- **The key feature: `session/new` takes `mcpServers`.** Aere starts the agent *and* hands it Aere's own browser MCP with a **per-session token** scoped to that session's Space and allowed sites. This is the "invoke my agent inside the browser and it's already there" experience, and it is exactly what BrowserOS does.
- **Antigravity has no ACP mode** (its headless `agy -p` is reported to hang without a terminal), so for now it connects through Direction A only.

**Logins and terms (important):**
- Launching the user's *own installed* CLI with its *own* login (Zed's model) is fine in practice.
- **Anthropic:** third-party apps may not offer claude.ai login without approval. Ask Anthropic before advertising "use your Claude subscription in Aere"; API keys are always fine.
- **OpenAI:** a local, open-source client using app-server login is allowed.
- **Google:** unclear.
- **Direction A avoids all of this**, because Aere is just a tool.

### Page → agent (WebMCP)

WebMCP (`document.modelContext.registerTool`, from Google + Microsoft) is a W3C Community Group draft with a Chrome origin trial (M149–156). **WebKit's official position is "oppose."** Supporting it would need a page-world shim, which breaks Aere's two-exception rule. **Defer.**

### Apple

macOS 27 has **no system-wide MCP**. Xcode 27 supports MCP tools and ACP agents. Foundation Models gained a protocol for plugging in cloud providers, but a cloud model would trip `tools/ai-guard.sh` and the on-device-only rule.

---

## 4. CDP → WebKit mapping (what Aere uses instead)

| What Chrome-based agents use | Aere equivalent | Status |
|---|---|---|
| `Accessibility.getFullAXTree` | JS accessibility snapshot in an isolated `aere-agent` content world, added through `AerePageFeatures`. **Port Playwright's `roleUtils.ts` + `ariaSnapshot.ts` + `ariaSnapshotDistiller.ts`** (Apache-2.0, GPLv3-compatible, already runs on WebKit). | public API |
| `backendNodeId` refs | `Map<ref, WeakRef<Element>>` inside the isolated world; the page can't see or forge it | public |
| `Input.dispatchMouseEvent / KeyEvent` | `NSEvent`s into the web view: **trusted**, no Accessibility permission, the real cursor doesn't move; works in ordered-back windows. Unicode via `insertText`. | proven by the E2E harness |
| Per-frame targets (out-of-process iframes) | `WKUserScript` in all frames; each frame posts a "hello", the native side keeps its `WKFrameInfo`, `callAsyncJavaScript(in: frameInfo)` | public; private `_frames:` as a shortcut |
| `Page.captureScreenshot` | `takeSnapshot` (36–61 ms measured in Aere); boxes for numbered elements drawn natively on the image | public |
| `DOM.setFileInputFiles` | `openPanelResponder` | exists |
| `Page.handleJavaScriptDialog` | `TabWebState.pendingPrompt` | exists |
| `Network.*` idle | navigation delegate + `MutationObserver` quiet + `PerformanceObserver`; "has painted" via `_doAfterNextPresentationUpdate:` | mixed |
| Unthrottled background tabs | an ordered-back "agent window" + `ignoreWindowOcclusion`, or `WKPreferences.inactiveSchedulingPolicy = .none`; exempt agent tabs from `BackgroundTabBudget` and hibernation | public + guarded private |
| Inspector protocol / WebDriver | **Not available** to an embedder (private, one session per pool). Don't build on it. | — |
| Network log | Not available; record it in the isolated world (fetch/XHR wrappers can't see everything). A real gap vs CDP. | partial |

The macOS accessibility tree of a `WKWebView` is slow (IPC per attribute) and has no node identity. Use it only as a cross-check.

---

## 5. Proposed design for Aere

```
 Claude Code / Codex / Gemini / Cursor / Antigravity / Xcode 27
        │ stdio MCP                         ▲ ACP (stdio JSON-RPC)
        ▼                                   │
   aere-mcp helper ──Unix socket──►  AgentBridge (in app) ◄── Sidebar "Agent" pane hosts agents,
                                          │                    injects aere MCP + per-session token
          ┌───────────────┬───────────────┼────────────────┬──────────────────┐
     AgentSession     Perception        AgentInput        Waits            Safety
     (Agent Space,    (aere-agent       (NSEvent click/   (nav delegate,   (consent card, site
      agent profile,   world snapshot,   type/scroll,     DOM quiet,        read/act sets, confirm
      agent window,    refs, diff,       select/date by   painted)          send/pay/delete, hand-off,
      never-sleep)     page_text, shot)  value, uploads)                    audit log, kill switch)
```

**Already in the repo to reuse:**
- `WebKitTab.callInAereWorld`, `snapshot(width:)`, `ignoreWindowOcclusion`;
- `AerePageFeatures` (the plug-in point for the agent world);
- `AIPageText` / `ReaderExtraction.visibilityHelpers`;
- `AIPrompt` + `AIUntrustedBlock` (the untrusted-content wrapping);
- `TabWebState.pendingPrompt`, `openPanelResponder`, `DownloadCenter`;
- the guarded `TabNoticeView` (0.5 s press guard) for consent;
- the harness's `clickDirectly`, `pressKey` / `typeKeys`, `visibleCenter`, which should move into the app as `AgentInput`;
- `aere.*` ids, so an agent can also drive Aere's own UI.

**Safety:**
- No tool in incognito.
- **Never** expose the password or autofill stores: the agent asks, `PasswordManager` fills, the user approves.
- Page text always goes inside untrusted delimiters with a nonce.
- A real user press (`lastUserInputAt`) pauses the agent.
- CAPTCHAs are handed back to the user, never solved.
- Logs hold counts only.

### Build order

1. **Agent driver in-process:** the `aere-agent` world (snapshot, refs, diff, probe), `AgentInput`, the waits. E2E tests against `LocalHTTPFixtureServer` with `AGENT-METRIC` timings for snapshot size and time, click round trip, settle.
2. **MCP server:** `aere-mcp` helper, consent card, Agent Space with a "driving" marker, the tool set above, one-click config writers. **At this point Claude Code, Codex, Gemini CLI, Cursor and Antigravity all work with Aere.**
3. **Sessions at scale:** agent window and profile, parallel sessions, frame stitching, uploads, downloads, dialogs.
4. **ACP sidebar:** Gemini CLI and Codex first, Claude through `claude-agent-acp` once the login question is settled. Per-session MCP tokens, permission cards, Esc to cancel.
5. **Speed layer:** batching, code mode (agent-written JS in the isolated world), action cache + replay with self-healing.
6. **Developer extras nobody does natively:** localhost dev server awareness, console and network capture for the agent, a DOM diff returned to the coding agent after a hot reload.
7. Optional: whole-Mac computer use (ScreenCaptureKit + `AXUIElement` + `CGEventPostToPid`, which needs Accessibility and Screen Recording grants per bundle id). **Recommended: leave it to external tools** (e.g. Peekaboo) and keep Aere browser-only.

---

## 6. Decisions for you

1. **The agent's default profile.** A separate logged-out Agent profile (Brave's choice, safest) or your real sessions after a per-site grant (BrowserOS / Neon, more useful)? Recommended: separate by default, with grants per site.
2. **Tool names.** Playwright-style names (`browser_click`) or Anthropic's `browser_toolset` shapes (`read_page`, `[ref_N]`)? Recommended: Anthropic's shapes for the in-app agent, Playwright-style names on the MCP server. Both sit on one core.
3. **A built-in agent beyond the user's own CLIs.** It would need a cloud model, which conflicts with the on-device-only AI rule and `ai-guard.sh`.
4. **WebMCP.** It needs a third page-world script (currently two allowed). Recommended: defer.
5. **Mac computer use.** Build it into Aere, or leave it to external tools? Recommended: external.
6. **Claude subscription via ACP.** Ask Anthropic before advertising it.

---

## Key sources

**Browsers**
- BrowserOS: https://github.com/browseros-ai/BrowserOS · https://docs.browseros.com/neo/mcp
- Nanobrowser: https://github.com/nanobrowser/nanobrowser
- Eko: https://github.com/FellouAI/eko
- Opera Neon MCP Connector: https://operaneon.com/news/opera-neon-adds-mcp-connector-to-the-browser
- Chrome agent security: https://blog.google/security/architecting-security-for-agentic/
- Brave AI browsing: https://brave.com/blog/ai-browsing/ · injection research: https://brave.com/blog/unseeable-prompt-injections/
- Atlas retired: https://techcrunch.com/2026/07/09/openai-is-shutting-down-atlas-but-its-ai-browser-ambitions-are-still-growing/

**Browser use**
- browser-use speed write-up: https://browser-use.com/posts/speed-matters
- Fireworks/Notte timing study: https://fireworks.ai/blog/agent-execution-tax-browser-agent-benchmark
- Stagehand v4: https://browserbase.com/blog/stagehand-v4
- Playwright MCP: https://github.com/microsoft/playwright-mcp
- Chrome DevTools MCP: https://github.com/ChromeDevTools/chrome-devtools-mcp
- Anthropic browser tool: https://platform.claude.com/docs/en/agents-and-tools/tool-use/browser-use-tool
- Gemini computer use: https://aistudio.google.com/docs/computer-use
- Leaderboards: https://leaderboard.steel.dev/ · independent: https://hal.cs.princeton.edu/online_mind2web

**Protocols**
- ACP: https://agentclientprotocol.com · Claude adapter: https://github.com/zed-industries/claude-agent-acp
- MCP transport rules: https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http
- WebMCP: https://webmachinelearning.github.io/webmcp/
- Claude Code + Chrome: https://code.claude.com/docs/en/chrome
- Codex app-server: https://learn.chatgpt.com/docs/app-server.md
- Antigravity browser: https://antigravity.google/docs/browser

**WebKit**
- Inspectable web content: https://webkit.org/blog/13936/enabling-the-inspection-of-web-content-in-apps/
- `callAsyncJavaScript`: https://developer.apple.com/documentation/webkit/wkwebview/callasyncjavascript(_:arguments:in:contentworld:)
- `inactiveSchedulingPolicy`: https://developer.apple.com/documentation/webkit/wkpreferences/inactiveschedulingpolicy-swift.enum
