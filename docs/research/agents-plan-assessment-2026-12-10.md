# Assessment of the agents plan: onboarding + sign-in, agent tabs, customization (2026-12-10)

This follows up on [agents-in-the-browser-2026-12-10.md](agents-in-the-browser-2026-12-10.md). Four research agents covered provider sign-in rules and permissions, Zen Mods and other mod ecosystems, Safari 27's AI-made extensions, and how to keep the MCP server light. Claims marked *(self-reported)* are vendor numbers; *(unverified)* means no primary source was found.

---

## Verdict at a glance

| Your idea | Feasible? | Worth building? | What changes |
|---|---|---|---|
| 1a. Opt-in step in onboarding | Yes | Yes | Off by default. The step explains and links to a new **Settings ▸ Agents** tab; it must not imply equal sign-in for every provider. |
| 1b. OAuth sign-in with Anthropic / OpenAI / Google | **Partly** | Yes, where allowed | OpenAI, OpenRouter and Copilot: yes. **Anthropic: no** (Aere hosts your own `claude`, which signs itself in). **Google: no** (API key only). |
| 1c. API keys in the Keychain | Yes | Yes | New `AgentCredentialStore`, copying the shape of `KeychainPasswordStore`. Keys are never put in process arguments. |
| 2a. Talk to agents natively | Yes | **Yes, the core** | Host your installed CLIs over ACP, plus `codex app-server`. It needs a separate module, because `tools/ai-guard.sh` and the on-device-only promise (P1) would otherwise block it. |
| 2b. Marked agent tabs | Yes | Yes | A new tab kind in an **agent profile** (its own cookie store), with a visible ring, cursor and "Take over". |
| 2c. Agent folder of always-allowed sites | Yes, if redesigned | Yes | As described it has holes. Make it **per-origin read vs read+write grants**, given only through Aere-drawn UI, with an expiry, enforced on every navigation, redirect, pop-up and cross-origin form post. |
| 3a. Customize the browser with agents | Yes | **Yes, the differentiator** | Layered mods. Declarative theme/settings JSON first, because CSS mods don't apply to an AppKit UI. |
| 3b. Shareable mods (Zen-style) | Yes | Yes, later | First share links and files; then a signed git registry. **Code updates never install silently.** |
| 3c. Safari-style "agent makes an extension" | Yes | Yes, as one tier | WKWebExtension becomes the vehicle for page JavaScript; it can't change Aere's own UI. |

---

## 1. Onboarding, sign-in, keys

### Sign-in rules by provider (Dec 2026)

| Provider | Subscription sign-in in Aere's UI | What Aere should do |
|---|---|---|
| **Anthropic** | **Not allowed.** The Claude Code legal page says third parties may not offer Claude.ai login, route requests through Pro/Max credentials, or "collect, store, or intermediate Claude.ai credentials". Enforcement is real: server-side blocking since 2026-01-09, and OpenCode had to remove its OAuth. | Launch the user's **own unmodified `claude`** (via `claude-agent-acp`). It signs in through Anthropic's own flow, and Aere never touches `~/.claude`. Offer an Anthropic **API key** as the alternative. Don't use "Claude Code" as a feature name. |
| **OpenAI** | **Allowed.** The "Sign in with ChatGPT" open-source track covers "open-source and locally hosted apps", and Aere is GPLv3 and runs locally. Flow: loopback `127.0.0.1` + PKCE, `client_id=dynamic_agent_client`, rotating refresh tokens. | Aere-owned OAuth → token in the Keychain → `codex app-server` (token passed via stdin or `ACCESS_TOKEN`), or the Responses API directly. |
| **Google** | **Not allowed.** The Gemini CLI terms forbid third-party reuse of its login. A Google staff reply says wrapping `agy` with a consumer login "can get your users' Google accounts suspended". Users report mass 403 bans. | AI Studio or Vertex **API key** only, passed to `gemini --acp` or used directly. Never `agy` with a consumer login. |
| **OpenRouter** | Yes: PKCE OAuth that mints a key billed to the user | Pre-fill a spending limit (e.g. $10) and a 30-day expiry; store in the Keychain. |
| **GitHub Copilot** | Yes: Copilot SDK, billed to the user's subscription | `copilot --acp` with the CLI's own login, or the device flow (a GPL desktop app can't keep a client secret). Check issue #845 (ACP mode auto-approved writes). |
| **Local models** (Ollama, LM Studio, MLX) | n/a | Base URL on loopback, no key. |

**What onboarding should say:** "Use the agents you already have": detect installed `claude`, `codex`, `gemini` and `copilot` (through the login shell's PATH). Then offer "Sign in with ChatGPT", "Connect OpenRouter", "Add an API key" and "Local model". There is no "Sign in with Claude" or "Sign in with Google" button.

### Storing credentials: `AgentCredentialStore`

- **Shape:** copies `KeychainPasswordStore`: private serial queue, refuses to run under tests, in-memory store for E2E tests.
- **Service name:** a new `AereBuildIdentity.agentKeychainServicePrefix` (`com.sanskarthapa.Aere-Browser[.dev].agents.`) + profile id. Account `<provider>:<account>`. The value is one JSON item holding the secret, refresh token, expiry and scopes, replaced atomically.
- **Item settings:** `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synced to iCloud. Gate reads with an `LAContext` check, as Passwords' copy action does. Proper user-presence access control needs the data-protection keychain, which needs an entitlement and provisioning profile; tie that to the pending Developer ID work.
- **Handing a credential to an agent process,** in order of preference:
  1. The CLI owns its own login, so Aere passes nothing.
  2. Over stdin or a pipe.
  3. An environment variable on the direct child only, with the user's own `*_API_KEY` variables removed.
  - **Never** in process arguments (readable by other processes) and never in a file.
- **Small cleanup:** the GitHub Live Folder token currently sits under the `.passwords.` prefix.

---

## 2. Agents in the browser

### Runtime: what actually talks to the model

| Option | Verdict |
|---|---|
| **Host installed CLIs over ACP** (`claude-agent-acp`, `codex-acp`, `gemini --acp`, `copilot --acp`) | **Build first.** The only compliant path for Claude subscriptions. Full agent capability (files, terminal, MCP). Aere receives `session/request_permission` and shows the prompts itself. A Swift ACP SDK exists (`aptove/swift-sdk`) but is immature; the JSON-RPC client is small enough to write. |
| **`codex app-server`** | **Build first**, alongside ACP. The natural home for the ChatGPT-plan sign-in. |
| **Aere's own Swift agent loop** (API keys, OpenRouter, local) | **Later.** A "browser-only agent" with no shell, so the strictest sandbox. There is no official Swift SDK; plain URLSession is enough. |
| Bundled Node/Python agent SDK | **Skip.** Adds a runtime to a 5.5 MB app and still can't use a Claude subscription. |

**Conflict with existing Aere rules (your decision):**
- M16's rule P1 says nothing leaves the Mac and there is no network model provider.
- `tools/ai-guard.sh` greps everything under `Aere Browser/` for `model_provider`, so Codex launch code would fail the build.

**Proposal:**
- Cloud agents live in a **separate module** (e.g. `Aere Agents/` or an `AereAgents` target) outside the guarded folder, with a second guard so `Features/AI` never imports it.
- Settings ▸ AI stays "on this Mac only".
- A separate **Settings ▸ Agents** tab labels every agent with the provider it sends data to, and is off by default.
- Record it in the docs as an owner decision.

### Agent tabs and the "agent folder"

**What others do:**
- Chrome uses origin sets (read-only vs read-write) plus a critic model.
- Brave uses a separate logged-out profile.
- Atlas had a logged-out mode and watch mode.
- Claude in Chrome uses per-site grants plus a hard blocklist (purchases, account creation, card data).
- Opera's MCP server has reading on and acting off by default.

**Holes in the folder idea as described:**
1. **A site is not one origin.** Allowing `github.com` misses `objects.githubusercontent.com`, single-sign-on hops and OAuth redirects. Allowing by registrable domain is too broad for `*.github.io` or `*.vercel.app`.
2. **"Only when prompted" can't be checked.** The agent's claim "the user asked me" is model output, and a malicious page can make the model say it.
3. **Reading plus writing enables exfiltration.** Read access to a mail site plus write access to any search box can leak data.
4. **A permanent folder is standing authority** that a prompt-injected page can use at any moment.
5. **If agent tabs share the user's profile,** every site grant also hands over the user's logged-in session.

**Fixed design:**
- **Agent profile by default:** its own `WKWebsiteDataStore(forIdentifier:)`, so agent tabs are logged out. Using your login is a separate per-site grant: you sign in yourself inside the agent tab (cookies stay in the agent store). The whole profile is never shared.
- **Grants come only from Aere-drawn UI:** an "Agent wants to open X" card with the guarded 0.5 s press delay, or you typing the address. Never from a tool call.
- **Grant scopes:** once / task / session / **folder** (persistent, with an expiry, edited only in Settings, each origin marked *read* or *read + act*).
- **Enforced in `WebKitTab`'s navigation policy:**
  - every main-frame navigation **and every redirect** is checked against the read set;
  - pop-ups inherit the session and are checked too;
  - a cross-origin form POST is a *write* and needs the target in the act set;
  - in cross-origin iframes, the agent can only act in frames whose origin (from `WKFrameInfo`) is granted;
  - downloads always ask;
  - external schemes are blocked;
  - strict mode adds a per-session content rule list against third-party requests.
- **Blocked even inside the folder:**
  - typing into password, card and one-time-code fields (Aere already detects them);
  - checkout and payment pages, OAuth consent screens, account-security pages;
  - extension stores;
  - no autofill in agent tabs;
  - banking, medical and government sites need *watch mode* (the tab must be in front).
- **Visible control:**
  - an agent colour ring on the row and the card;
  - "Claude is browsing" in the address pill;
  - a Scribble agent cursor;
  - an "Agent tabs" sidebar section;
  - any real click or key press pauses the agent (`lastUserInputAt`); "Take over" and "Give back" buttons; ⌘. stops it.
- **Audit log** (SQLite, per profile): tool, origin, action kind, grant used, user decision. Typed text is redacted. Never kept for private windows, and agents never run in them.
- **Browser context:** chips per message. The current tab's URL and title are on by default; page text, the open-tabs list and history are opt-in per message or per agent. Passwords, addresses and cookies are never shared.

### The MCP server: keeping it light

**What existing tools cost:**
- **Playwright MCP:** about 3.9k tokens of tool definitions (25 tools). A full snapshot is 8–22k tokens on typical pages and 77k+ on a Hacker News comment page.
- **Playwright's fix since 0.0.69:** snapshot **revisions + diffs** (diff only if ≤ 4,000 characters) and full snapshots written to files. That closed most of the gap with the command-line tools.
- **agent-browser:** claims 82–97 % savings *(self-reported)* with interactive-only and compact modes, plus "hints" for unnamed buttons.
- **Anthropic's `browser_toolset_20260801`:** about 6.6k tokens of definitions.

**What the evidence says about compression:**

| Technique | Effect |
|---|---|
| Diffs, subtree-by-ref, find/grep, dropping wrapper nodes | Cheap and safe. |
| Interactive-only | Hurts reading tasks: one study lost 59.5 % coverage when text was removed. Keep text in a separate mode. |
| **Blind truncation** | **Hurts badly:** 29 % success at a 4k cap vs 70 % at 32k (D2Snap). Summarise ("+137 more rows, ref L4") instead of cutting. |
| Fewer, sharper tools and Markdown tables | *Raised* accuracy (AgentOccam +11.6 points with fewer actions). |
| Hiding everything outside the viewport | Lowered accuracy. |
| Model-based pruning | 20–100 s per observation. Too slow; use deterministic rules only. |

**Where time goes:** the model is 75–94 % of step time. The levers are fewer turns (batch, plus a diff in every result), smaller and cache-friendly inputs, event-based waits, and no screenshots by default (a 1920×1080 screenshot is about 2.7k Claude tokens and has no refs).

**Aere's targets** (all still to be measured):
- **Tool definitions:** ≤ 12 tools, ≤ 1.5k tokens.
- **Action reply:** an effect line plus a diff; p50 ≤ 150 tokens, p95 ≤ 600.
- **Full read:** a GitHub PR page ≤ 4k tokens (Playwright ~20k); a 48-card search page ≤ 3k.
- **Aere-side latency:** p50 ≤ 150 ms per action+settle+diff, and ≤ 50 ms per read of 1,500 nodes.

**Format:** one line per node, role-coded short ids, repeated items folded:

```
page r7 github.com/acme/app/pull/42 "Fix login race #42"
 tabs: Conversation* (b3) | Commits 4 (b4) | Files 3 (b5)
 b7 button "Approve"   b8 button "Request changes"
 list "Files" 3: a9 "src/auth.ts" +12 −4 | a10 "src/session.ts" | a11 "test/auth.test.ts"
 region "Comments" 23 items, showing 3 (more: L12)
 t14 textbox "Leave a comment" ""
```

A reply to an action looks like this:

```
ok click b7 → nav …/pull/42/reviews (412 ms)
r8 Δ: + dialog "Review submitted" (b20 "Close")  − b7 b8
```

**Tools:** `navigate`, `read(ref?, mode)`, `find`, `click`, `type`, `fill`, `select`, `key`, `scroll`, `wait`, `tabs`, `screenshot`, `batch` (and `run(js)` behind a permission). Names follow Anthropic's toolset, which Claude is trained on. Full trees and screenshots go out as resource links or files, never inline by default.

**Ship two front doors onto one engine:**
- the **MCP server**, for Cursor, Antigravity and desktop apps;
- an **`aere` command-line tool plus a SKILL.md**, for Claude Code, Codex and Gemini CLI (about 50 tokens while idle, scripts and pipes for free).

**Benchmarks:**

| Benchmark | Why |
|---|---|
| **Aere-30**, a local smoke benchmark | 30 fixture tasks on `LocalHTTPFixtureServer`: forms, long lists, SPAs, admin tables, hard input (drag, iframes, shadow DOM), extraction. Each has a programmatic checker. Driven by `claude -p` with only Aere's MCP, against Playwright MCP and agent-browser as baselines. Logs success, steps, tokens, seconds. Plus an offline "critical-element coverage" test for the compressor (no model, CI-fast). |
| **WebArena-Verified Hard** (without map and wiki) | Deterministic and comparable. Heavy Docker setup on Apple silicon. |
| **Online-Mind2Web** (a 50–100-task slice, WebJudge-7B as judge) | Proves real-web value. Independent top score is ~42 %, while vendors claim 90 %+. |
| **WebGames** | Input fidelity. |

**Notable:** Safari 27 itself now ships an MCP server (`safaridriver --mcp`, "Allow remote automation and external agents"). It drives Safari only, not Aere's web views, but it confirms the direction.

---

## 3. Customizing Aere with agents (mods)

### How Zen Mods work (from the code)

- A mod is `chrome.css` + `theme.json` + an optional `preferences.json` (checkbox, dropdown and string options exposed to the CSS as prefs, variables and attributes).
- All enabled mods are joined into one system-level user stylesheet and re-parsed live (`ZenMods.mjs` → `nsIZenModsBackend`).
- The store is a GitHub repo: you submit an issue, a bot opens a PR, a maintainer merges. Updates are re-downloaded from raw GitHub URLs with **no hashes or signatures**. Mods are licensed CC BY-NC-SA.
- Official mods are CSS-only. The community wanted behaviour and built **Sine**: chrome-privileged JavaScript, sandbox off, updates pulled straight from authors' repos with no review.
- **Lesson:** offer a *safe* behaviour tier, or users will build an unsafe one.

**Why it doesn't port directly:** Aere's interface is AppKit, so CSS mods don't apply. But Aere already has most of the pieces:
- `AereTheme` swatches are dynamic `NSColor`s, so one override table can re-theme all ~385 call sites;
- `SpaceColor` is Codable JSON with a 7:1 contrast guard;
- `ShortcutBindings` and `SiteSearchEngine` are declarative and validated;
- `AereSettingsExtraRows` is a ready slot for a mod's options;
- Boosts already do per-site CSS and JS;
- WKWebExtension support is complete.

### Safari 27's "Describe an Extension"

- **How it works:** Page menu → describe what you want → Safari checks the App Store first, then Apple Intelligence writes a normal web extension (manifest, content script, popup). You can **Try / View / Edit / Save** it; changes are made by re-describing.
- **Limits:** no remote content, no third-party services, no file access; per-site Allow/Deny/Ask; off in Private Browsing. Not reviewed, **not shareable**, code not visible in the UI, only Apple's model.
- **Scope:** it can only add a toolbar button, a popup and page scripts. **It cannot change Safari's own UI.**
- **Also new in Safari 27:** "Add Temporary Extension" (load an unsigned folder, reload after edits) and packaging without Xcode.

### Recommended mod layers

| Layer | What it changes | Code? | Status |
|---|---|---|---|
| **L1 Look & Settings mods** (`aere-mod.json`) | Theme tokens (light/dark), metrics within limits, fonts from an allow-list, Space colour presets, sidebar and layout settings, shortcuts, site-search engines, Zen-style options shown as Settings rows | None | **Build first.** The worst a mod can do is look ugly, and the contrast guard plus safe mode cover that. |
| **L2 Page style mods** (generalised Boosts) | CSS + Zap rules per site pattern | None | v1; freely shareable (Arc's rule: never share JS Boosts). |
| **L5 Agent-made web extensions** (Safari-style) | Page behaviour in JS, toolbar button, popup | JS, sandboxed per site | v1–v2. **Replaces "JS page mods":** one permission model, a standard format agents know. Stricter defaults than Safari's: optional host permissions only, off in private windows, no `nativeMessaging`, no remote hosts without approval. |
| **L3 Command mods** | Command Bar commands: first chains of existing commands, then JavaScriptCore scripts (hardened with SES) with a capability manifest (`tabs.read`, `spaces`, `network: [hosts]`) | JS, capability-scoped | v3 |
| **L4 Panel mods** | A sidebar or card panel in a sandboxed WKWebView, behind a network blocklist and the same capability API | HTML/JS | v4 |
| Native Swift plugins | — | — | **Never.** They'd need library validation turned off and would run with the app's Keychain and permission grants. Send pull requests to the repo instead. |

### The agent's tools for mods

MCP tools for mods:
- `mods_schema` (schema plus a token catalogue with screenshots of where each token shows up);
- `mods_validate`, `mods_preview` (temporary layer on one window), `mods_screenshot` (Light and Dark);
- `mods_apply`, `mods_revert`, `mods_package`.

MCP tools for extensions (Safari's MCP server has none of these):
- `extensions_load_unpacked`, `extensions_reload`, `extensions_logs`, `extensions_permissions`.

Supporting features:
- **Safe mode:** `--safe-mode`, or hold ⌥ at launch, disables every mod.
- A mod that keeps failing turns itself off.
- Each mod is a layer over your own values, so removing it restores them exactly. Backups already cover it.
- Live reload of an unpacked folder (Dev builds, or a Settings switch).

### Sharing

1. **v1:** `.aeremod` files and share links. A small L1 mod fits in a URL fragment, reusing the Space-sharing codec. No server.
2. **v2:** a GitHub registry like Zen's, but better:
   - CI validates the schema and checks declared capabilities;
   - **a SHA-256 hash per file and a signed index** (Ed25519, the same kind of key as Sparkle's);
   - a revocation list Aere honours.
3. **Updates:** L1 and CSS auto-update when the signature checks out. **Any code or permission change asks first and shows a diff.** Silent code updates were behind every big incident: Cyberhaven, GlassWorm in VS Code, Sine's direct pulls, Stylish's sale.
4. **Licences:** let authors choose (default MIT or CC-BY). Avoid Zen's NonCommercial licence, which isn't open, and don't import Zen's store wholesale.

---

## 4. Reuse vs build

**Reuse:**
- **Protocols:** ACP (spec + Zed's adapters), the Codex app-server protocol, MCP.
- **Snapshot code:** Playwright's `roleUtils` / `ariaSnapshot` / distiller / `snapshotDiff` (Apache-2.0, already runs on WebKit). Design ideas from agent-browser's compact mode and hints.
- **Mods:** JavaScriptCore (system) + SES `lockdown` (Apache-2.0) for L3; `swift-json-schema` (MIT) for manifests; CryptoKit Ed25519 for signing. Zen's options model and store workflow as design references only.
- **Aere's own code:**
  - Keychain: `KeychainPasswordStore`.
  - Pages: `AerePageFeatures`, `AIPageText`, `AIUntrustedBlock`.
  - Engine hooks: `TabWebState.pendingPrompt`, `openPanelResponder`, the navigation and popup policy hooks in `WebKitTab`.
  - UI and settings: the guarded `TabNoticeView`, `AereSettingsExtraRows`.
  - Mods-relevant pieces: `SpaceColor`, `ShortcutBindings`, `SiteSearchEngine.validated`, the WKWebExtension stack + `SafeZip` + `CRXVerifier`, Backups.
  - Test harness input code (`clickDirectly`, `pressKey` / `typeKeys`, `visibleCenter`), to be moved into the app.

**Build:**
- agent driver (snapshot format, refs, diff, input, waits);
- `aere-mcp` helper + `aere` CLI + skill;
- ACP client and agent pane;
- `AgentCredentialStore` + OpenAI / OpenRouter OAuth;
- agent profile, grants, navigation enforcement, audit log;
- the mod schema, theme overrides with picture-cache invalidation, `ModManager`, safe mode, the mods and extension MCP tools, the registry CI;
- the Aere-30 benchmark.

---

## 5. Suggested order

1. **Agent driver + MCP server + CLI/skill.** Your Claude Code, Codex, Gemini, Cursor and Antigravity can drive Aere. Includes the agent profile, grants, audit log and Aere-30.
2. **Settings ▸ Agents + onboarding step + `AgentCredentialStore`.** Detect installed CLIs; OpenAI / OpenRouter sign-in; API keys.
3. **Agent pane (ACP + `codex app-server`)** with per-session MCP tokens and context chips.
4. **Mods v1:** L1 declarative + L2 CSS + `mods_*` tools + safe mode + share links.
5. **Agent-made extensions:** unpacked load with live reload + `extensions_*` tools + a "Create Extension with Agent" card.
6. **Later:** signed registry, L3 commands, L4 panels, the built-in browser-only agent, a critic check before writes using the on-device model.

## 6. Decisions for you

1. **On-device promise:** do cloud agents in a separate module and Settings tab (off by default) satisfy rule P1, or should P1 be rewritten?
2. **Agent profile default:** logged out (recommended), or your sessions with per-site grants?
3. **Gemini via `gemini --acp` with a Google login:** support it with a warning, or API key only (recommended)?
4. **Page-world console script** for the developer `console` tool (it would be a third page-world exception).
5. **Mods licence default and registry:** start the registry now or after v1 (recommended: after)?
6. **JS page mods:** only as web extensions (recommended), or also as Boost-style mods?
