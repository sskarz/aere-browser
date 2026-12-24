# Aere Browser: where things stand (2026-12-10)

A hand-off page for anyone picking the project up. It says what exists, what was verified, what
is open, and where the details live. It does not repeat the details: follow the links.

**Read first, in this order:**
1. `docs/development.md`: the rules for every change (non-intrusive tests only, docs current, clean up), the repo layout, build and test commands, and the architecture by milestone. Items 1–42.
2. This page.
3. `docs/roadmap.md`: every planned feature, what is done and what needs a decision.
4. `docs/architecture.md`: the design, sections 1–43.
5. `docs/bugs-and-lessons.md`: lessons #1–#1399 (with gaps), each a concrete root cause and its fix.
6. The `docs/features/*.md` for the area you will touch (66 files plus `m17-bench-results/`; docs/development.md's layout lists each one).

`README.md` is the public overview (features, build steps, licence).

## 1. Snapshot

| | |
|---|---|
| Product | Aere Browser: a native macOS 26+ browser on system WebKit (`WKWebView`). Arc-style workspace (Spaces, Profiles, vertical sidebar, Command Bar, Split View, Peek, Little Arc, Boosts, Easels, Notes) with Safari-class efficiency, drawn in Aere's hand-drawn "Scribble" style. |
| Repo | GitHub `sskarz/aere-browser` (public; one squashed root commit, see `tools/make-aere-browser-dmg.sh` SQUASHED_ROOT), branch `main`. The old private `sskarz/browser` keeps the full pre-release history. |
| Head | `main` after the 2026-12-10 gap round 2 (security, reading, apps areas plus the Lead's wiring, section 4w; items 2–11 of the gap list). Before it: `main` after the 2026-12-10 gap round (run `gap-round-2026-12-10`: shell, privacy, system areas, section 4x; sync not built). Before it: `main` at 77e541a plus the docs commit of the 2026-12-08/09 overnight optimization round (core, shell, features areas, section 4a); before it, the 2026-12-08 fix round (run `fixround-2026-12-08`: sidebar, ad block, miniplayer, extensions, each with a follow-up where the full suite found something). The working tree is clean; the run's worktrees and branches are removed. |
| Version | `VERSION` = 1.0.0. The build number is the git commit count. |
| Installed | Release build **575** (2026-12-09: miniplayer gesture mode / pinch / Minimize, removing extensions, quieter address pill, Scribble "Add to Aere" store button with live install state) in `/Applications/Aere Browser.app` (`com.sanskarthapa.Aere-Browser`), signed with an Apple Development identity, so it opens on this Mac only. Previous build 572 is in the Trash. |
| Dev build | "Aere Browser Dev" (`com.sanskarthapa.Aere-Browser.dev`) is what tests and agents run. It shares no data with Release. |
| Tests | Full E2E suite on branch `m18-finish` (M18 Phases 1–4 finished, 2026-12-10): 1439 tests: 1317 pass + 121 opt-in skips + 1 flake (re-run green), 0 data stores left; real agents 16 / 16 (section 4u). Before it: Full E2E suite on `main` after the 2026-12-10 gap round 2: 1146 tests: 1027 pass + 119 opt-in skips, 0 fail, 0 data stores left (after the Lead review fixes, 61e635c). Before it: full E2E suite on `main` after the 2026-12-10 gap round: 1054 tests: 947 pass + 107 opt-in skips, 0 fail, 0 data stores left. Before it: full E2E suite on `main` after the 2026-12-08/09 overnight round (`tools/e2e.sh`, default slot): **878 tests, 788 pass, 90 opt-in skips, 0 fail**, 0 WebKit data stores and 0 defaults files left. Before it: full E2E suite on `main` (2026-12-08, after the fix round, `tools/e2e.sh`, default slot): **787 tests, 700 pass, 87 opt-in skips, 0 fail**, 0 WebKit data stores left. |
| Schema | SQLite `PRAGMA user_version` **29**: v29 `agent_grants` / `agent_audit` (M18 Phase 0); v24 `site_settings.popups`; v25 `reading_list`; v26 `highlights`; v27 `privacy_report`; v28 `web_apps` (all five made in Phase 0 of gap round 2, filled by the three areas); v20 `extensions` (`crx_id`, `source_store`, `update_url`, `side_panel_path`); v21 `spaces.icon`; v22 `site_settings.autoplay` / `force_dark`; v23 `site_settings.https_upgrade` / `link_cleaning` / `cookie_banners`. Migrations are append-only. v29 is free. |
| Lessons | #1–#949 used (#828–#829, #908–#909, #925–#929 left unused), then #1000–#1052 from the overnight round (#1028–#1029, #1037–#1039, #1044–#1049, #1053+ unused), #1060–#1062, #1070–#1074, #1080–#1088 (2026-12-09). then #1090–#1093 (README media), and the gap round's block #1100–#1249 (used: #1100–#1113, #1115–#1125, #1130–#1144, #1150–#1196, #1200–#1246; unused: #1114, #1126–#1129, #1145–#1149, #1175–#1179, #1197–#1199, #1247–#1249). then gap round 2's block #1250–#1399 (used: #1250–#1259, #1265–#1266, #1273–#1284, #1288–#1291, #1296–#1309, #1315–#1321, #1325–#1335, #1341–#1344, #1350–#1391, #1396–#1399; the rest of the block unused), then #1400–#1405 (Lead review fixes), #1406 (Settings window fits the screen), #1407 (AI page in grouped tiles), #1408 (Space icons filled with the Space's colour). Next free block: #1409. |
| Machine | MacBook Pro Mac16,7 (M4 Pro, 48 GB), built-in 120 Hz XDR display, macOS 27.3, Xcode beta with the MacOSX27.3 SDK. |

## 2. How work is done here (keep doing it this way)

- **Commits:** local commits on `main`; the owner pushes.
- **Tests never take over the owner's desktop:**
  - Run E2E only through `tools/e2e.sh [--slot N] [-only-testing:"Aere BrowserE2ETests/<Class>"]`.
  - No XCUITest tests (they take over the mouse and keyboard).
  - Never launch an app on the owner's screen "to look at it". Tests write snapshots to `/tmp/aere-e2e-snapshots/`.
- **Rounds:** each request from the owner is a round. Big rounds are split into areas with written file ownership, each built in its own worktree and slot, reviewed, then attacked by adversarial E2E tests; areas are merged one at a time, each after `tools/e2e.sh --premerge`; the full suite runs at night and before every release. Small changes are done directly.
- **Every round ends with:**
  - the full suite green;
  - docs current: the feature doc, the `docs/development.md` architecture item and status row, `docs/architecture.md`, `docs/roadmap.md`, lessons in `docs/bugs-and-lessons.md`;
  - a local commit;
  - usually a fresh Release build installed in `/Applications` (`tools/make-aere-browser-dmg.sh`, then replace the app; the old one goes to the Trash).
- **Decisions:**
  - Plain words: explain Aere terms ("Command Bar command") when they come up.
  - One clear question when a decision is theirs.
  - Never re-ask a settled decision (section 6 lists them).
- **Design rule:** borrow layout and behaviour from Arc, Zen or Safari, but draw it in Scribble: ink outlines, hard checker shadows, dot-grid paper, one red accent. Never a straight visual copy.

## 3. What is built (by milestone)

All done and merged on `main`. docs/development.md "Roadmap & Status" has the counts, the untested parts and the commit for each row.

| Milestone | What it gave the browser | Feature doc(s) |
|---|---|---|
| M1–M3 | Project and harness; the "Window" logo and Scribble design system; AppKit shell, `TabEngine` seam, sidebar, Command Bar, shortcuts | `logo-and-design-system.md`, `browser-shell.md` |
| M4 | SQLite + FTS5, Profiles (one WebKit store each), Spaces, Favorites / Pinned / Today, hibernation and auto-archive | `persistence-profiles-spaces.md` |
| M5 | Split View, Peek, Little Arc, find, zoom, Reader, downloads, permissions, media and PiP | `split-peek-littlearc-chrome-media.md` |
| M6 | Air Traffic Control, content blocking, Boosts, Web Extensions, Easels | `atc-blocking-boosts-extensions-easels.md` |
| M7 | Hardening plus cross-feature E2E | `e2e-suite-and-hardening.md` |
| M8 | Onboarding and importers (Safari, Chromium family, Arc, Firefox, bookmarks file) | `onboarding.md` |
| M9 | Drag and drop, favicons, window restore, Now Playing, EasyList / EasyPrivacy (opt-in), private-window extensions | `deferred-features.md` |
| M10 | Real-site QA (opt-in) and audits of every shortcut, setting and menu item | `qa-coverage.md` |
| M11 | Space colour picker | `space-colour.md` |
| M12 | History and Clear Data, print / PDF / Save Page As, passwords (Keychain), on-device translation, website notifications, address autofill | `daily-driver-basics.md` |
| M13 | Pinned home URL, tab mute, sidebar on the right, Space swipe, ⇧⌘C, custom shortcuts, site search, auto PiP | `m13a-…`, `m13b-…` |
| M14 | Notes (⌃⌘N), Live Folders (RSS / Atom), Capture (⇧⌘2), Library (⇧⌘L) | `m14-*.md` |
| M15 | Split View stacked / grid, drag between windows, colour eyedropper / hex, extension events / site access / toolbar / CRX3 / Web Store install, Easel rename / resize / saved undo, ATC in-app links | `m15a-…`, `m15b-…` |
| M16 (AI only) | On-device Apple Foundation Models, off by default: Tidy Tabs (⌃⌘T), Summarise Page (⌥⌘S), Ask in the find bar, ⇧-hover link previews, "Ask <provider>" rows, history meaning index (schema v19) | `m16-ai-foundation.md`, `m16-tidy-tabs.md`, `m16-summarise-ask.md`, `m16-previews-ask-history.md` |
| M16 AI extras (2026-12-07) | Tidy Tab Titles, Tidy Downloads (+ Keep Original Name), Command Bar answers about your own tabs and History (retrieval only), Peek summary, AIQueue pending-job deadlines | `m16-ai-extras.md` |
| M17 + perf rounds | Benchmark harness (`tools/bench/`), 120 Hz pages, memory-pressure unloading, edge strips, stripped Release, gapped sidebar order; (2026-12-07) background-tab budget and glanced-tab sleep | `m17-performance.md`, `perf-and-dead-code-2026-12-06.md`, `many-tab-idle.md` |
| Owner-report rounds (UI fixes, Smoothness 1–2, Easels + importers, Rounds 2–3) | Arc-style collapse, resizable sidebar, motion tokens, live-resize collapse, continuous Easel canvas and zoom, Zen importer, Zen-style swipe with wrap-around and full-width push, instant Space switch, outline corners, separate profiles | `ui-fixes-*.md`, `smooth-sidebar-collapse.md`, `faster-motion.md`, `page-edge-collapse.md`, `easel-canvas.md`, `importers-real-data.md`, `zen-space-swipe.md`, `instant-space-switch.md`, `outline-corners.md`, `separate-profiles.md` |
| Tests consolidation (2026-12-06) | Suite cut from 1,391 to ~520 tests in 54 classes; every behaviour and lesson kept, with an old-to-new test map | `test-consolidation.md` |
| Infra | Dev / Release identities, parallel test slots, Sparkle 2 (on from beta 5: feed on the public main, automatic install) | `build-flavors-and-parallel-testing.md`, `updates-and-releases.md` |

## 4q. M18 Phase 5: Agent pane (2026-12-11, branch `orch/pane`, latest round)

Details: `docs/features/m18-agent-pane.md`, lessons #1711–#1724 and #1730–#1748, architecture section 43, development.md item 43. A chat with a coding agent docked beside the page card (⇧⌘A, View ▸ Agent Pane, Command Bar "Agent Pane"). Built as two streams on shared contracts, each with an adversarial QA round, merged into `orch/pane`:

- **Launch side (acp-client):** `ACPClient` (Claude Code through `claude-agent-acp`, `codex-acp`, `gemini --acp`, `copilot --acp --stdio`) and `CodexAppServerClient` (`codex app-server`) in `AereAgentKit`, each agent a child process in its own process group with an environment built from nothing and an empty temp working folder (or a picked project folder, the only case where `fs/*` is offered; terminal always off); per-chat MCP keys so the agent joins the chat's own `AgentSession` (grants, hard blocks, audit, Stop) with no consent card; a hostile agent process found 9 bugs plus one hardening (#1714–#1723: a stdout-closed agent spinning the CPU, `Int.min` / `Int.max` crashing the app, unbounded permission requests, programs left running after a failed start / close / Agents off, a key printed in a failure message).
- **Pane side (pane-ui):** docked pane with a shared width (`aere.agentPane.width`, 280–720 pt) and divider, chooser, streamed transcript with folded activity rows and a plan, context chips (This tab on; Page text / Selection / All tabs one message; History per agent in Settings), a guarded permission card with a first-in-first-out queue, Watch mode lending the agent tab's live web view, the monitor's Expand opening the pane, rows for other agents' sessions, Settings ▸ Agents ▸ Agent pane. QA made 11 fixes (#1738–#1748, rule #1737: unbounded transcript, a second permission question hiding the first forever, bidi text, a hung page locking the composer, two panes losing a watched page's home, the turn ending mid-answer, …).

Verified:
- `AgentPaneE2ETests` (81) with the fake and hostile agent scripts as real child processes and the pane driven by real clicks and keys. Full suite on main + the pane + swipe-blank, tco-blocked and pinch-fluid (c8941b7, slot 3): 1671 tests, 1539 pass, 130 opt-in skips, 2 fail, both failing on main before this work as well: `PerfAndDeadCodeE2ETests.testShellSwitchesRedrawOnlyWhatChanged` (12 header redraws, open since M18b) and `CaptureE2ETests.testOddPages…LeaveNothingBehind` (#587 memory check: 81–143 MB here, 169 MB on plain main 5aa20b0, limit 60 MB). Released as beta 17.
- **Real path (opt-in, owner's own `codex` login):** real Codex 0.167.0, model gpt-6-luna, through `codex app-server`, empty temp folder, no `CODEX_HOME`, nothing written to `~/.codex`. Client smoke: MCP `tabs` call reached Aere under the chat's session, no approvals asked. Through the pane like a person (⇧⌘A, a click on Codex, typed questions, grant cards answered by real clicks): fixture page secret word (pass, 19.4 s, 3 tool calls), Wikipedia search box (pass, 25.1 s, 7 tool calls, one Read-and-act grant on wikipedia.org), Hacker News top story (pass, 8.2 s, 2 tool calls, the answer equals the page's first title).

**Untested:** claude-agent-acp, codex-acp, Gemini CLI and Copilot against the real programs (not installed here / no key); the permission card on the real path (Codex asked no questions of its own); a child that calls `setsid` leaves the process group and survives a close (can't be fixed from outside); a real agent flooding the pane; the on-screen feel (slide, divider with a real trackpad, Dark look of the cap notes); the Release build. Open: once, before the drain fix settled, a turn right after a cancel showed no reply; not seen again in three full runs.

## 4r. M18 review round (2026-12-11, branch `m18-review-fixes`, not merged: waits for approval in another session)

Three read-only reviews of M18 (security, correctness, performance) were fixed on `m18-review-fixes` (base `m18b-finish` f7b5b52), each fix with a regression test, then two adversarial QA passes (runtime, security). Lessons #1645–#1658, #1660–#1667, #1670–#1677, #1685–#1706; details in the "Review round (2026-12-11)" sections of `docs/features/m18-agent-driver.md`, `m18-agent-safety.md`, `m18-agent-bridge.md`, `m18-agent-settings.md`; summary in `docs/development.md` item 41. Nothing was reported as "not reproduced": every finding was confirmed in the code first.

| Finding | Outcome |
|---|---|
| Correctness H1 / perf #2: Stop, take over, cancel didn't halt a running step; main-actor sleep-polling | Fixed (#1645–#1649): step runs in the caller's task, `AgentCallShot`, `AgentDriveGuard` before every side effect, event-driven waits. Wake-ups per click 56 → 3, `wait text` 163 → 3, type + submit 63 → 7 |
| Correctness H2: input only to the tab a window shows | Fixed (#1650, #1693): hosted in the agent window or `AgentOffscreenHost`, again right before each event; host released at session end (#1694) |
| Security H1 / H2, correctness L3 / L4: consent keyed by self-declared names; shared CLI sessions | Fixed (#1660–#1667, #1656, #1657): Connect keys (`AERE_CLIENT_TOKEN`, hashed), unverified card with the parent's code signature, one-shot tokenless CLI sessions, old "Always" entries dropped, rotated / revoked keys end connections |
| Security M1 / M2 / M3, correctness M4: sensitive fields | Fixed (#1670–#1672, #1653, #1654, #1658): re-checked before focus / insert / last key, typing keys refused, values hidden (incl. revealed, CSS-masked, swapped, child-frame passwords) |
| Security M4: page text outside the fence | Fixed (#1673, #1655) |
| Security M5: console / network from ungranted frames | Fixed (#1674); L3 (screenshots not frame-filtered) documented only |
| Correctness M1 / M2 / M3 | Fixed (#1685, #1651, #1686) |
| Correctness L1, L2, L5, L6, L7, L8, L9; security L1, L4, L6 (consent queue), L8 | Fixed (#1687–#1689, #1663–#1667, #1677, #1675, #1676) |
| Perf #1 agent tabs never sleep | Fixed (#1696): held only while a call runs, as current tab, 60 s after use or while visible |
| Perf #3 diff, #4 scripts, #5 console, #6 screenshot, #9, #10, #11, #12, #8 partly | Fixed (#1695, #1697–#1702, #1690–#1692): diff on 1,989 lines main stall 261 → 2 ms (pure diff 250 → 56 ms); injected bytes per navigation with 2 frames 480,720 → 137,185; idle observer callbacks ~94 → 0 per 1.5 s; 200-line console burst 200 → 4 messages; screenshot main stall 17 → 1 ms |
| Merge check | #1706: a page's own hop after the destination loaded failed `navigate` |

**Deferred (not fixed):** perf #7 (parse JSON-RPC off main), MCP / CLI reply data built off main, #8 rest (coalesced monitor refreshes, 60 fps lent web view), #13 (frames read concurrently), boiling the working mark only while a call runs, a global cap on MCP resources; security L2 (integrity of stored consent / grants), L5 (strict mode by registrable domain), L7 (loopback receiver port reuse), L9 (`/private/tmp` socket fallback), L10 (expiry of client consent), the rest of L6 (idle MCP connections, peer check on the accept queue, per-connection call concurrency, audit row cap); from QA: keys (Tab / Enter / Space) into an ungranted cross-origin child frame (needs the focused frame's origin at press time). Known limits: the Connect key is briefly in `claude mcp add`'s argv and visible with `ps eww` while the helper runs; the "Started by" line can be spoofed by a parent that `exec`s a signed binary (information only, the card still says unverified); card fields labelled only by CSS or images count as text.

**Tests (slot 1, Debug), all 7 agent classes: 427 tests, 423 pass, 4 opt-in skips, 0 fail, 0 data stores left** (Bridge 101, Driver 76, Monitor 80, Safety 112, Settings 39, Groundwork 14, RealAgents 1 + 4 skips); real agents (opt-in, `claude` haiku + `codex` gpt-6-luna, temporary configs): 16 of 16 scenarios pass (Claude scenario 4 passed on its retry). Unverified: Release build of the helper without the launcher, the off-screen host and occlusion check on a real desktop, real agents reading the env key beyond the test run.

## 4s. M18b agent monitor (2026-12-11; finish on branch `m18b-finish`)

Details: `docs/features/m18-agent-monitor.md`, lessons #1590–#1598 and #1610–#1644, architecture section 41, development.md item 40. While an agent acts, a floating view-only monitor shows its live tab (the agent tab's web view lent into a lens) with Take over / Pause / Stop / Expand, and attention signals: working, needs you (red circle + note + caret, tab-row dot, Dock badge, one notification), done (tick), failed (cross + reason). Merged to `main` at 078c761.

**Finish round (`m18b-finish`, not merged; waits for the owner's approval):** an ended session that still needs the person keeps the tab row's red dot until they look (#1641, new Core hook `AgentMarkingHooks.keepRowSlot`); after a session ended the card shows only Take over and Expand (#1642, owner's default); thumbnails never show a blank picture or a closed tab's page ("No page"; flat stills retried at most 3 times), and removal was confirmed on schedule (done 6 s, failed 20 s) (#1643); same-name sessions are numbered ("claude-code · 2", #1644).

Verified:
- `AgentMonitorE2ETests` (78) and `AgentsGroundworkE2ETests` (14) on slot 4: 92 pass, 0 fail.
- Full suite (default slot): 1528 tests: 1398 pass + 127 opt-in skips + 3 failures, 0 data stores left. Two fail on the base commit 078c761 too (not this branch): `MediaE2ETests.testMiniplayerFallbackShowsOnlyTheVideoThroughTheStyleSheet` (red / green share 0.05 in the panel crop, needs < 0.001) and `PerfAndDeadCodeE2ETests.testShellSwitchesRedrawOnlyWhatChanged` (12 header / page-tool button draws on equal-state tab switches, needs 0); both open in 7b. One flake: `AgentSettingsE2ETests.testLoopbackReceiverLifecycleEdges` (a callback after the receiver's timeout; 38 / 38 on the class re-run). The class re-run also failed `MediaE2ETests.testVideoOnlySpikeTechniqueAWebKitVideoLayerInOurPanel` once (no frames decoded); it passed alone on the branch and on the base.
- Real agents with the monitor on (fixture scenarios): 16 of 16, every run `lens=agentTab` (`docs/features/m18-agent-monitor.md`).
- Real sites (`AGENT-REAL-SITE`, opt-in, `TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/RealAgentsE2ETests/testRealSitesClaudeCode"` / `…/testRealSitesCodex`): 9 sites per agent; **14 of 18 answers right, all 18 monitor checks passed** (lens matched the live page, marks, note, notification, tick). Failures: YouTube (both agents), Amazon (Claude), Reddit (Claude). Cause: the driver's page text reaches YouTube channel names, Amazon prices under sponsored tiles and Reddit titles after its JS challenge only partly (open item for the driver, 7b).

## 4t. Owner's report 2026-12-11: back / forward, miniplayer away from the screen, corners, pinch

Details: `docs/features/backforward-miniplayer-2026-12-11.md`, lessons #1600–#1606, architecture section 40. Back / forward already comes from WebKit's back-forward cache: verified on fixtures (26 ms, same document, 0 requests) and on real Wikipedia / Google search / MDN / Apple (4 of 4 from the cache); the slide animation is kept (owner, after six mock-ups). A playing video now pops into the miniplayer when the window leaves the screen (Space switch, hide, minimise): **fakes only** (test override; a real Space switch wasn't driven). Miniplayer corner resize: real `NSEvent`s through the panel, not a real pointer. Pinch: beta 11's global monitor never fired; a probe on the owner's trackpad showed only raw touch events reach a background panel, so the panel now reads the pinch from them (#1603). Betas 12–13 still got none: macOS sends raw touches only to an app that asked for them with a global `.gesture` monitor (#1605, verified with a probe on the owner's trackpad); beta 14 asks. **Not yet confirmed by the owner in Aere itself.** A full-length pinch from the background would need a CGEventTap. **Swipe blank page (#1760, branch `swipe-blank`):** the back / forward swipe showed no snapshot because the owner's dragged sidebar width made the page a fraction of a point wide; page hosts are now whole points. Verified by WebKit's own simulated swipe in the test host with the owner's stored width (snapshot pixels checked); a real trackpad swipe in a build is not yet confirmed.

> (Agents redesign PR 1, 2026-12-14) Settings ▸ AI Agents is four blocks with a checked "Your own keys" table; Developer tools and Cursor are gone. Cursor is now "Grok Build", and its `agent acp` could come back as an ACP chat agent. See `docs/features/agents-redesign.md`.

## 4u. M18 Phases 1–4: agentic browsing (2026-12-10; finish on branch `m18-finish`)

Coding agents on this Mac (Claude Code, Codex, Gemini CLI, Antigravity, Cursor) drive Aere through MCP (`aere mcp`) or the command line (`aere click b7`); off by default (Settings ▸ Agents). Built in four areas on Phase 0 (section 4v) and merged by the Lead (main @ 3179387): driver (snapshots with refs, folds, diffs, frames, real-event actions, waits, developer data), sessions and safety (hidden Agent profile, agent window behind, marking, take over / Stop, read / act grants, navigation gate, hard blocks, strict mode, audit log), bridge (socket + code-signature peer check, `aere` helper, MCP server with 21 tools (2026-12-12: + `browser` / `page` / `history`, the user's context as tools; written without a compiler, not yet built or run), consent, command line, one-click Connect), Settings ▸ Agents (detection, Connect, accounts and credentials, Agent profile, sites, active sessions, allowed agents, audit, console) and an onboarding row. Docs: `docs/features/m18-agent-*.md`; architecture section 39; lessons #1450–#1589.

**Finish round (`m18-finish`):** real agents failed 2 of 16 scenarios; the causes were the product's: closed `<details>` had no ref and their text vanished (#1550–#1552, #1557), and `batch` steps had no stated shape (#1553). Also: a cancelled MCP call now stops the driver (#1556), Settings ▸ Agents ▸ Allowed agents (#1555), detector test timeouts (#1554). Details and transcripts: `docs/features/m18-agent-bridge.md` "Finish round".

Verified:
- Agent classes on slot 3: AgentsGroundwork 14, AgentDriver 65, AgentSafety 79, AgentSettings 38, AgentBridge 91, RealAgents 1 (+ 2 opt-in skips): 288 pass, 0 fail.
- Real agents (opt-in, `TEST_RUNNER_AERE_REAL_AGENTS=1`, owner's own `claude` haiku and `codex` gpt-6-luna logins, temporary MCP configs only): **16 of 16** in one run with no retries (was 14 of 16). Table:

  | Agent | Scenarios passed | Calls (1 / 2 / 3 / 3-deny / 4 / 5 / 6 / 7) | Seconds total | Tokens in / out total |
  |---|---|---|---|---|
  | Claude Code, haiku | 8 / 8 | 6 / 5 / 7 / 3 / 4 / 2 / 2 / 4 | 138.2 | 273,056 / 3,705 |
  | Codex, gpt-6-luna | 8 / 8 | 3 / 5 / 3 / 3 / 3 / 2 / 2 / 4 | 104.8 | 835,834 / 1,910 |

  Per scenario: `docs/features/m18-agent-bridge.md` "Real-agent run after the fixes".
- Full suite (default slot): 1439 tests: 1317 pass + 121 opt-in skips + 1 failure that passed on its one re-run (EaselCanvasE2ETests: an enabled main-menu item "Show in Finder" matched the test's "Find" check; no Aere code makes that item, most likely a macOS Services entry; 13/13 on the re-run), 0 data stores left after the sweep.

## 4v. M18 Phase 0: agent groundwork (2026-12-10, branch `m18-phase0`)

The skeleton for M18 "Agentic browsing" (plan `docs/features/m18-agents-plan.md`), built before the four areas start. Nothing is usable yet and nothing runs while Settings ▸ Agents is off (default). Schema **v29** (`agent_grants`, `agent_audit`); the `AereAgentKit` framework and the `aere` helper (`Contents/Helpers/aere`) are embedded and signed in Dev and Release (dmg script checks them); agent Keychain prefix and socket path per build identity / test session; `aere.agents.enabled` / `aere.agents.useSignedInSessions` (off) and an 8th Settings tab "Agents"; `Aere Browser/Agents/` (Core + one entry point per area); hooks in shared files for agent tabs only (marking slots, navigation gate incl. redirects and pop-ups, user input and ⌘., uploads, never sleep, autofill off, hidden Agent profile, per-tab scripts and the agent console-capture page-world exception); ai-guard keeps `Features/AI/` away from agent code. Tests: `AgentsGroundworkE2ETests` 8/8, plus SettingsTabs, Passwords, Profiles, SpacesSidebar and BrowserShell 55/55 (slot 5); the full suite was not run. Reserved: lessons #1450–#1549 by area, slots 1–4. Details and the hook table: `docs/features/m18-agents-groundwork.md`.

## 4w. Gap round 2 (2026-12-10: security, reading, apps)

The owner asked for items 2–11 of the gap list ("build it out", confirm later). Three areas were built in parallel on extension points the Lead made first (Phase 0, commit 3c59b85: schema v24–v28 and `Features/WebContent/AerePageFeatures.swift`; architecture section 37, development item 35), merged, then wired by the Lead (commits after 45c3f06, e.g. 184d431, 44c88e0). Details and lessons: `docs/features/security-2026-12-10.md`, `reading-2026-12-10.md`, `apps-2026-12-10.md` (lessons #1250–#1399). Full suite: 1146 tests: 1027 pass + 119 opt-in skips, 0 fail, 0 data stores left (after the Lead review fixes, 61e635c).

- **Security:** pop-ups per site (Block and Notify / Block / Allow, banner `aere.popupBlockedNotice` inside the page's web view, `site_settings.popups` v24; the cause of "nothing to show" was `javaScriptCanOpenWindowsAutomatically = false`, now true and decided in `createWebViewWith`); Privacy Report (`privacy_report` v27, 30 days, third-party trackers only, card `aere.privacyReportCard`, opened from Content Blocking or the Command Bar); compromised / reused / weak password checks in the Passwords card (Have I Been Pwned range API, 5 hash characters leave the Mac; marks kept as non-secret flags in defaults; weekly background check on AC power); CSV password import with a preview, per-row Keep / Replace and an offer to Trash the file.
- **Reading:** Listen to Page (`AVSpeechSynthesizer`, a player card at the bottom of the page card, follows tab switches, pauses with tab mute, underlines the sentence in Reader; nothing stored); Reading List (`reading_list` v25, offline web-archive copies under `<storage root>/ReadingList/<profile>/`, shown by a sandboxed viewer when the live page fails for a network reason, Library section); Highlights (`highlights` v26, CSS Custom Highlight API, text-quote anchors, four colours, notes, Send to Note / Add to Easel, Library section).
- **Apps:** web apps / Add to Dock (`web_apps` v28; a script launcher app in `~/Applications/Aere Web Apps/` opens `aere-webapp://open?id=<uuid>`; own window with a slim strip; the Dock is never edited); opt-in search suggestions in the Command Bar (off by default; only policy-approved text is sent, no cookies); Touch ID lock for private windows (screen lock / screen saver / sleep or the command; content view swapped for a lock card).
- **Lead wiring after the merge:** AppCommands `privacyReport`, `importPasswords`, `checkPasswords`, `listenToPage`, `addToReadingList`, `showHighlights`, `highlightSelection`, `addToDock`, `manageWebApps`, `lockPrivateWindows`; File ▸ Add to Reading List, Add to Dock…; View ▸ Listen to Page, Highlight Selection, Show Highlights…; Window ▸ Lock Private Windows; Tools ▸ Privacy Report… / Import Passwords… / Check Passwords; Site Settings "Pop-up Windows" row (`PopupSitePolicy`); Settings rows `aere.settings.passwordsCheckCompromisedToggle`, `readingListRemoveAfterReadingToggle`, `searchSuggestionsToggle` (+ note), `privateLockToggle`, `manageWebAppsButton`; `ReadingFeatures.install()` at launch; `PrivacyReportRecorder.shared.flush()` before `SystemServices.willClose`; the `aere-webapp` scheme in `Info.plist` and `AereAppDelegate.application(_:open:)` → `WebAppCenter.shared.handle(url:)`; `WebAppCenter.shared.workspaceDidOpen()` after each `SystemServices.workspaceDidOpen`; tab-row "Add to Reading List" (`aere.menu.addToReadingList`); `Round2WiringE2ETests` (2 tests, `Aere BrowserE2ETests/Suite/`).
- **Review fixes before merge:** CSV rows with a backslash or a user name in the address are refused (#1296, WebKit and `URL` read them differently); quiet re-check after a big import capped at 50 logins (#1297); the report's daily prune compares stores by identity (#1298); web-app fetches run off the main actor (#1321).
- **Real-site results:** web app manifests of five sites read (GitHub, web.dev, X, Squoosh, Excalidraw: names, scopes, theme colours, 192–1024 px icons; Squoosh app made, opened and removed); suggestions from six real engines (57–110 ms; Ecosia answered 503 until the browser's User-Agent was sent, #1326); Listen to Page and Reading List on real articles (`LISTEN-REAL` lines; the copy was opened while online); Highlights on Wikipedia / MDN (1–12 ms to anchor); the Privacy Report on a real site showed no trackers where all blocked loads were first party (theguardian.com). Password checks and the HIBP range API ran against fakes only unless `AERE_REAL_SITES=1`.
- **Not done (optional hooks left):** a sidebar speaker indicator for Listen to Page, the View menu item changing to Pause / Resume Listening, Listen never-sleep in the background-tab budget / memory pressure, an Engine tab-closed callback (a 0.25 s timer runs while a session exists). Sync between Macs is still design only.

**Lead review after merge (#1400–#1405).** A read-only review agent went over every app change of the round. Fixed: a locked private window no longer takes links from other apps (a private Little Arc on the locked session showed its pages without Touch ID; #1401), a deleted profile's Reading List copies are removed even when the Reading List wasn't used that launch (#1402), the CSV import plan is built off the main thread (#1403), the pop-up banner is updated in place instead of rebuilt per blocked call (#1404), two Settings ▸ Privacy texts fit one line (#1405), Highlights leaves no style sheet on pages without highlights (#1400). Left as follow-ups (7b): the compromised-password marks are an unsalted hash of site + user name in the defaults plist (guessable by someone who can read it; an HMAC with a Keychain key would fix it), and web-app icons are read and decoded on the main thread when Manage Web Apps reloads or a new icon is chosen.

## 4x. Gap round 2026-12-10 (shell, privacy, system)

Three areas built the Arc / Zen / Safari gap list in parallel on extension points the Lead made first (schema v21–v23, `AereStore+<Area>` extensions, `AereSettingsExtraRows`, the `SystemServices` facade; architecture section 36, development item 34). Details and lessons: `docs/features/shell-2026-12-10.md`, `privacy-2026-12-10.md`, `system-2026-12-10.md`. Sync between Macs was **not built**: `docs/features/sync-design.md` is a design only.

- **Shell:** ⌃Tab recently-used switcher (⌃⇧Tab reverse; Next / Previous Tab keep ⌥⌘↓ / ⌥⌘↑), Duplicate Tab, Handoff, Space icons (16 symbols or any emoji), Space sharing without a server (web page / Markdown / links, strict codec, limits 2 MiB / 500 entries), developer mode for local pages, Favorites previews + unread badges, and the privacy surfaces (View ▸ Dark Appearance for This Site, "Not secure" pill caption, housekeeping calls, cleaned shared links). Lead follow-ups: developer mode on loopback fixture pages broke pill tests, so it is off under the test host unless a test opts in (#1142); a doubled hover area (#1143).
- **Privacy:** HTTPS-First with Aere's own 3 s fallback, tracking-parameter stripping (one rewrite per navigation, `PrivacyNavigation`), reject-only cookie banners for twelve platforms (unknown banners untouched; no reject path → hidden), per-site auto-play, per-site forced dark, Use Strong Password (20 characters, Safari's format). Global switches and per-site answers in Settings and Site Settings.
- **System:** App Intents / Shortcuts and a Focus filter, Spotlight (off by default), local profile backups (VACUUM INTO, 7 daily + 4 weekly, restore at next launch), Dia import, GitHub pull requests in Live Folders (`aere-github:` feeds, optional Keychain token), on-device Space suggestions for new tabs (`AIFeature.spaceSuggest`, off by default). Lead follow-up: the system hooks ran twice once wired (#1211, #1223).
- **Real-site results:** HTTPS (5 sites): example.com upgraded; neverssl.com exempt; http.badssl.com fell back (redirected to http); expired.badssl.com fell back then showed the site's own certificate error; wikipedia.org lost `utm_*`. Cookie banners (10 EU news sites, one load each, from outside the EU): rejected on spiegel.de, elpais.com (Didomi), zeit.de and repubblica.it (Iubenda); hidden where only an accept button exists (bbc.co.uk, theguardian.com); nothing shown or handled on lemonde.fr, corriere.it, nos.nl, lesechos.fr; no accept-looking button was pressed anywhere. Forced dark on rfc-editor.org and Wikipedia: luminance 0.97 → 0.03 and 0.94 → 0.06 (filter mode). A bare video document ignores WebKit's auto-play policy. Real GitHub (`apple/swift`, no token): 1 request, rows capped at 25. Real Dia import (read-only copy): 1 profile, 1 Space, 3 pinned tabs, 0 bookmarks / history (history older than 90 days). Real Space suggestions (`--real-ai`): 31 of 36 wrong-Space pages offered the right Space, 0 wrong offers.

## 4a. The previous round (2026-12-08/09 overnight optimization)

Three areas ran in parallel (core ce1d377, features 5b6b71d, shell 77e541a merged), then `OnboardingDemoRecorder` moved into the test Harness (6c7f21d, −381 app lines) and a one-line Extensions test fix (ba45a54). App code net about −1,660 lines; no default, id, key, schema or stored format changed. Measured wins: 100 restored favicons 39.6 → 11–14 ms main thread; 40-row Space switch 38.7 → ~16.8 ms; draws per tab switch 17 → 5; 100-tab launch delta ~47 → ~37 ms; notification shim per web view 104 → 1.8 µs. Unreachable per-profile filter-shard code removed (shards compile once). Not fixed: AppKit redraws every moved sidebar row (#1022). Details: `docs/features/overnight-perf-*.md`, architecture section 34, lessons #1000–#1052. Full suite: 878 tests, 788 pass, 90 opt-in skips, 0 fail. Cross-browser benchmark (`tools/bench/bench.py`, 4 runs, 1 warm-up dropped, raw runs in `docs/features/m17-bench-results/2026-12-09-overnight-runs.jsonl`): no regression against the build before the round; new vs before: cold start 521 → 512 ms, memory 10 / 30 / 60 / 100 tabs 642 → 632, 739 → 727, 542 → 534, 715 → 708 MB, idle CPU 6.0–6.2 % both, wakeups 236 → 238/s at 30 tabs (within noise), JS + DOM 48 ms both. Against Safari / Chrome / Zen: cold start 512 vs 1,710 / 522 / 1,139 ms; 100 tabs 708 vs 6,623 / 3,265 / 14,863 MB; idle CPU at 100 tabs 6.1 vs 26.1 / 6.7 / 55.5 %; wakeups at 100 tabs 233 vs 1,350 / 260 / 455/s; Chrome still idles lower at 10–30 tabs (5.2–5.6 vs 6.1–6.2 %). browserbench at 60 Hz (raw runs `docs/features/m17-bench-results/2026-12-09-overnight-browserbench-runs.jsonl`; Safari's extensions now off in Private Browsing, so its number is clean): Speedometer 3.1 Aere 48.9, Safari 56.4, Chrome 56.5, Zen 46.6; MotionMark 1.3.2 Aere 9,621 (2 valid runs of 3), Safari 11,281, Zen 2,309, Chrome n/a (Multiply at the tile cap, Design degenerate, every run); like-for-like 5-test mean Aere 16,922, Safari 21,451, Chrome 19,440, Zen 3,201 (Aere's gap is Leaves: 2,038 vs Safari 6,857). An interleaved A/B of the build before the round and the new one (Aere only, 2 × Speedometer ×3 + MotionMark ×1) shows no change: Speedometer 48.6–48.7 vs 48.5–48.6, MotionMark 9,342 vs 9,617. **Resolved 2026-12-09:** the ~15 % Speedometer loss came from the ad-block merge (b07ecdf), specifically the filter lists' generic hiding rules (bisect and per-part measurements in `docs/features/m17-performance.md`, "2026-12-09: the Speedometer drop"; lessons #1070–#1074). Generic hiding is now a card switch, off by default (owner's decision 2026-12-09). Measured: Speedometer 47.7 → 52.3, MotionMark 11,765 (Leaves 2,039 → 7,041). Also merged 2026-12-09: the dead-code follow-up (−364 app lines, lessons #1060–#1062) and `orch/miniplayer` (Auto-PiP follows a page's own picture in picture until it reports leaving, #979–#981; `docs/features/pip-zen-2026-12-08.md`). Full suite before the PiP merge 878 (788 pass, 90 opt-in skips, 0 fail); MediaE2ETests after it 52 / 52.

## 4y. Open-source prep (2026-12-09)

Published: public repo `sskarz/aere-browser` (squashed history; the local `public` branch pushes to remote `aere`), prerelease `v1.0.0-beta.1` with `Aere-Browser-1.0.0-579.dmg` (Apple Development-signed, not notarized; notes explain Open Anyway). Release builds come from `public` only. Beta 2 (`v1.0.0-beta.2`, `Aere-Browser-1.0.0-581.dmg`, 2026-12-10) adds both gap rounds and the Settings window fix; steps for every release: `docs/features/updates-and-releases.md` "Beta releases today".

GPLv3 chosen (SafariConverterLib is GPLv3 and linked in): `LICENSE`, `THIRD_PARTY_NOTICES.md` (Sparkle, PunycodeSwift, swift-psl licence texts; Public Suffix List MPL-2.0; filter lists downloaded at runtime), `TRADEMARKS.md`, `CONTRIBUTING.md` (DCO sign-off), `SECURITY.md`; the `.dmg` carries the licence and notices. The project guide moved to `docs/development.md` (the local agent-instructions file is git-ignored). README rewritten in the Scribble look with a drawn banner (`tools/make-readme-banner.py`), two hero stills and seven GIFs recorded by the opt-in `ReadmeMediaE2ETests` (`docs/features/readme-media.md`, lessons #1090–#1093).

## 4z. Owner's report 2026-12-09: miniplayer gestures, removing extensions, address pill

Miniplayer gesture mode (the hidden pointer is carried with the panel, so two-finger moves and flicks keep working wherever it goes; a mouse move ends it), pinch after a two-finger touch, Minimize keeps playing / × pauses, bigger buttons; extensions removable from the toolbar icon's right-click (Manage / Disable / Remove… + confirm card), a two-press Remove in the card and Settings ▸ Browsing ▸ Manage Extensions…; the address pill keeps lock + Site Settings (Reader only on readable pages, Translate / AI when relevant), Add to Easel and Boost moved to the page and tab-row right-click menus. Follow-up: the store pages' "Add to Aere" button is drawn in Scribble and shows the install live (Adding… / Installed / Try Again). Details: `docs/features/miniplayer-extensions-pill-2026-12-09.md`, architecture section 35, lessons #1080–#1088. Full suite: 881 tests, 791 pass, 90 opt-in skips, 0 fail, 0 data stores left. Not verified on real hardware: trackpad gestures with a real pointer warp, WebKit's pause on presentation exit, real context menus.

## 4. The previous round in detail (2026-12-08 fix round)

The owner found the 2026-12-08 round (build 377: ad block engine, custom miniplayer, floating-sidebar hide, extensions parity) broken in real use. Four areas (build + QA each) found why, fixed it and added tests that fail on the old code; then one area at a time was merged at a time, landed the shared-file changes and ran the full suite (it caught two more issues, both fixed). Details: `docs/features/fixround-2026-12-08-{sidebar,adblock,miniplayer,extensions}.md`, lessons #880–#949, docs/development.md item 30.

- **Collapsed sidebar hide:** it did move, but on a fast-start curve that put it off screen in ~2 frames. Now real frames from a display link, accelerating exit curve, reversals from the current place; a Space swipe's start lands a slide in flight.
- **Ad block:** worked, but nothing showed it. Per-tab "Blocked on this page" count in the Content Blocking card (no pill badge, owner), launch plan cache (lists active right after launch), 7 more vetted scriptlets, sorted cosmetic rules (no needless recompiles). Real lists: CNN 13 → 0 ad slots, CNET 3 → 0, Daily Mail 2 → 0, weather.com 27 → 9.
- **Miniplayer:** the page's DOM restyling, 960 pt resize and layer transform were the breakage. Now a crop lens over the untouched live web view (owner's design), real playback (silent videos too), HUD acts on the shown video, a tab-blend ghost fix (#923). Real YouTube / Vimeo: layout identical after return, still playing.
- **Extensions:** real extensions do load and run; fixed native-host argv / consent / spoofable ids, unstable extension origin (lost storage every launch in Release), notification clicks, real AMO / CWS buttons, updater trust. Real Dark Reader (CWS + AMO) and uBlock Origin Lite work.
- **Why the old tests passed (all four):** they checked mechanism stand-ins (flags, attached animations, inline styles, `!paused`) instead of what the user sees, and ran only test-host branches (instant transitions, fixture lists waited on, non-persistent controllers, loopback stores).
- **Opt-in real-network tests (owner-approved 2026-12-08):** `RealAdblockE2ETests` (`TEST_RUNNER_AERE_REAL_ADBLOCK=1`), `RealExtensionsE2ETests` (`TEST_RUNNER_AERE_REAL_EXTENSIONS=1`), `RealMiniplayerE2ETests` (`--real-sites`).

## 4b. The round before (2026-12-07)

The owner asked for "3 and 4": performance and the smaller leftovers. Two areas ran in parallel and were merged and verified.

**Commits:**

| Commit | What |
|---|---|
| `1df0911` | `TabWebState.titleOverride` |
| `1fb51cf` | Merge of the perf area |
| `6e67918` | Scenario test change (typed text keeps a pane loaded) |
| `9171ddd` | Merge of the ai area |
| `8c77684` | Downloads card "Keep Original Name" |
| `dca4922` | Docs |

**Performance** (`docs/features/many-tab-idle.md`):
- **Background-tab budget:** at most **10** loaded tabs that no window shows. Least recently used sleep first; never-shown tabs go last.
- **Glanced tabs:** a tab shown under 15 s in total sleeps **120 s** after it is hidden.
- **Never slept:** shown tabs, Peek and Little Arc tabs, warm neighbours (they count toward the 10 but are never evicted), loading pages, prompts and banners, audio / media / PiP, camera / mic, a running download, and **typed form text**. The 30-min sweep now keeps typed text too.
- **Bench, Aere only (idle at 100 tabs):** CPU 11.4 → 6.8 %, wakeups 238 → 148/s, memory 2,193 → 586 MB, WebContent processes 101 → 11.
  - Raw runs are in `/tmp/aere-bench-results/2026-12-07-perf-idle/final`. `/tmp` is not durable; the summary lives in the doc.
  - The 60-tab line in that table looks odd because the bench's front tab differs by tab count (an article at 60, a busy dashboard at 30 and 100). See `perf-and-dead-code-2026-12-06.md`.
- **`browserbench.py` fixes:**
  - OCR: "Details" matched loosely, an empty second read no longer rejects a score, junk after "fps" tolerated.
  - Limits and gates: Suits gets 180 s; a Multiply ceiling gate.
  - Records: partial runs are kept; `pmset -g therm` and idle % are logged.
  - The self-test passes. **Not yet run against real browsers.**
- **Corner check:** the corner pen-start test is added (#643).

**AI extras** (`docs/features/m16-ai-extras.md`; on-device only, MLX deferred):
- **Tidy Tab Titles:** rules first, then the model for titles still over 40 characters. The model sees title and host only, in batches of 10, and must reuse the title's own words in order. A real-model check accepted 26 of 30.
  - Shown through `TabWebState.titleOverride`, only while the page's title is unchanged. Saved per profile in `<root>/TabTitles/<profile>.json`.
  - Undo is available. There is an automatic mode, off by default.
- **Tidy Downloads (off by default):** renames finished files only, keeps the extension, renames atomically and never overwrites. Keep Original Name is in the Library and in the Downloads card.
- **Command Bar answers about your own tabs and History:** retrieval only (no generated text), current profile only, never incognito, a 150 ms budget.
- **Peek summary:** an in-card band, `aere.peekSummaryButton`.
- **AIQueue:** a job still waiting in the queue now times out at its deadline.

## 5. Benchmarks: verified numbers so far

| What | Result | Where |
|---|---|---|
| bench.py (memory / idle / cold start / JS workload), Aere vs Safari / Chrome / Zen, 2026-12-06 | No regression since M17. Aere leads cold start and memory; Chrome idled lower at 30–100 tabs. The 12-07 budget targets that gap but has **not** been re-measured against Chrome yet. | `perf-and-dead-code-2026-12-06.md`, `m17-bench-results/` |
| browserbench rerun, 2026-12-07, display at 60 Hz, checked against every screenshot by two independent verifiers | Speedometer 3.1: **Aere 57.2 ≈ Chrome 56.9 > Zen 47.1 ≈ Safari 46.3**. MotionMark 1.3.2: **Aere ≈ Safari** (11,498 / 11,191, a tie within noise), Zen 2,333, Chrome n/a (its Design test genuinely fails at complexity 1). | `perf-and-dead-code-2026-12-06.md` "Rerun results (2026-12-07…)" |
| JetStream 3.0 | **Never completed.** Needs its own diagnostic session (`browserbench.py --jetstream-diagnostic --browsers <one>`, about 1.5 h). | — |

**Caveats that matter:**
- **Safari:** it ran in a private window, but the owner's content-blocker extension stays on in Private Browsing, so that is not a clean WebKit number. The owner decided to keep it labelled. **At the next benchmark,** ask the owner to untick "Allow in Private Browsing" for every Safari extension (agents never change Safari settings), then run Safari only (~25 min).
- **How to run browserbench:**
  - From the Terminal panel tab that has Accessibility and Screen Recording (`browserbench.py --check`).
  - Display at 60 Hz first: `tools/bench/display/README.md` covers `sethz 60`, verified with `vsync`. **Always restore with `sethz 120`**, even on failure.
  - Probe Safari's private window first: `--probe-safari-private`.
  - It takes `/tmp/aere-bench/QUIET` itself. Never pre-create that file, and nobody builds or tests while it exists.
  - Run time: about 2–2.5 h.
- **Opens browsers on the owner's screen:** ask the owner for a time first.

## 6. Owner decisions already made (don't re-ask)

- **AI:**
  - On-device Apple Foundation Models only; never Private Cloud Compute (`tools/ai-guard.sh` enforces it).
  - Off by default, with a per-feature switch for automatic work. Automatic work runs only on power or battery ≥ 50 %.
  - No general-knowledge answers from the local model. "Ask <provider>" rows send only the typed question, and only when that row is picked.
  - The local MLX model is **deferred** (2026-12-07).
- **Tidy Tabs:** sorts right away with undo, no preview; ⌃⌘T stays (2026-12-06).
- **Many-tab idle:** both a budget and glance sleep, measured and tuned (2026-12-07; budget 10, glance 120 s).
- **Shortcuts:** ⌘W closes whatever is selected (tab, Easel or Note). ⌘T opens new tabs only. ⇧⌘T reopens the last closed item of any kind. Everything is rebindable.
- **Profiles:** Arc model (a profile owns its Spaces; + offers New Space / New Profile); profiles share nothing.
- **Space swipe:** Zen rules; wraps around; full-width push; starts from the sidebar, header, outer edge or the collapsed edge strip, never over the page.
- **Layout:**
  - Compact mode removed; the collapsed sidebar floats in from the edge.
  - 8 pt outer edge (Zen); resizable sidebar 196–500 pt.
  - The 2×2 Split grid stays. A tab dropped on a pane's middle replaces that pane.
- **Easels:** new ones go to Today, and × on a Today Easel archives it. Today Easels auto-archive after 12 h like tabs. Continuous canvas with zoom 10–400 %.
- **Archive:** archived items expire after 30 days.
- **Settings:** six tabs grouped as approved, plus AI as the seventh.
- **Autofill:** addresses only, never cards.
- **Page-world scripts:** the `Notification` shim plus static, vetted built-in adblock scriptlets (`ScriptletCatalog.vettedNames`, approved 2026-12-07, re-confirmed 2026-12-08 with the 7 added; never arbitrary user filter JS).
- **Miniplayer (2026-12-08):** a custom floating panel, never Apple's PiP, and it never modifies the page's DOM or styles.
- **Ad block count (2026-12-08):** in the Content Blocking card only; no address-pill badge.
- **Real-network opt-in tests (2026-12-08):** real filter lists, real CWS / AMO installs and real YouTube / Vimeo playback are allowed in opt-in tests only.
- **Adblock converter:** `AdguardTeam/SafariConverterLib` (`4.3.2`, SwiftPM, `-skipPackagePluginValidation` in build/test scripts), approved 2026-12-07.
- **Passkeys:** deferred to Release. Entitlement requested from Apple on 2026-12-09 (request ID `BGKZA2A528`, App ID `com.sanskarthapa.Aere-Browser` registered); waiting for approval (`docs/roadmap.md`, passkey steps).
- **Extensions:** Google's CRX publisher proof is not required.
- **Importers:** real data only read-only, from copies, in the Dev build, reporting counts only.
- **Test clean-up defaults** (2026-12-07): corner check added; the instant-switch metric stays at 6 s (doc updated); the PrintSave timer test runs in Light only; colour sampling at 1×; no second pass shrinking test bodies.
- **Benchmark:** the current Safari number stays, labelled "extensions on"; a clean Safari run comes at the next benchmark.

## 7. Open items

### 7a. Waiting on the owner (ask, don't decide)

1. **Cross-browser benchmark time slot:** bench.py idle numbers against Chrome (to see if the budget closed the gap), JetStream, a check of the fixed browserbench, and the clean Safari run. About 2.5 h, and it opens browsers on the owner's screen.
2. **Sync between Macs** (the last feature milestone, M16): CloudKit (no server, needs a paid Apple Developer account) or our own backend, and what syncs. Shared Spaces need sync first.
3. **Release items, all needing the owner's paid Apple Developer account:**
   - Developer ID plus notarization, so the `.dmg` opens on other Macs;
   - the passkey entitlement;
   - (done 2026-12-10, owner's go) the Sparkle EdDSA key is in the owner's Keychain with a backup at `~/aere-sparkle-private-key`; updates are on from beta 5.
4. **Defaults picked in the 2026-12-07 round, to confirm:**
   - **Sleeping tabs:** sessionStorage is lost when a tab sleeps (now more often).
   - **Settings:** no switch for the 10-tab budget.
   - **Tidy Titles:** on whenever AI is on; the automatic mode is off.
   - **Other AI defaults:** Tidy Downloads off; Command Bar answers on (History rows need History search).
   - **Short titles:** capped at 40 characters (cutting at a word boundary would rescue 4 of 30); they also appear in print, Capture and Easel clip names.
   - **Peek:** Expand to Tab cancels a Peek summary.
   - **Downloads:** undo lives in memory only, and switching the feature on doesn't rename past downloads.
   - **Shortcut:** none for Tidy Titles.
5. **Older defaults never explicitly confirmed:**
   - Incognito refuses Notes and Live Folders; Capture there only copies or saves.
   - Notes have no images; Easels have no redo.
   - A re-import duplicates Spaces as "X 2".
   - Clear Browsing Data doesn't clear Captures.
   - Is the 8 pt swipe strip wide enough?
   - Split View, Easel and Note targets push a blank face during a swipe.
   - Should ⇧⌘T also cover closed Easels? Since M14 it reopens any item, so this is likely settled.
   - Should a small set of real-site tests run by default? The recommendation is to keep them opt-in.
   - How strong should the box-outline variety be?
6. **From the 2026-12-08 fix round (defaults kept, to confirm):**
   - Extensions: `chrome.identity` redirect is `<record uuid>.chromiumapp.org`, so sign-in providers registered for the Chrome id refuse it (#939); proposal: use the verified Chrome id's domain for CRX3-proven ids.
   - Extensions: Aere still reads Chrome's NativeMessagingHosts folders (now behind a proven id + a consent card); keep, or Aere's own folder only?
   - Extensions: local `.crx` installs from build 377 lose `chrome-extension://` native messaging until reinstalled; an extension with no permissions installs from "Add to Aere" without a card.
   - Miniplayer: a video scrolled fully out of the page shows black (audio continues); page overlays (YouTube controls, captions) show in the panel; iframe videos are never popped out; a failed pop-out briefly flashes a black panel.
   - Floating sidebar hide stays 0.15 s (`AereMotion.Timing.floatingHide`); 0.18–0.22 s if it still feels quick.
7. **From the 2026-12-10 gap round (defaults kept, to confirm):**
   - **Lead defaults:** sync not built (design only, see item 2); cookie-banner rejection ON by default; Spotlight OFF by default; real-site tests loaded EU news sites to reject banners and ran a read-only real Dia import (owner-approved style: counts only); the GitHub token is optional and lives in the Keychain, one per profile.
   - **Shell:** ⌃Tab / ⌃⇧Tab are the switcher and no longer Next / Previous Tab (up to 9 rows, recents first, then unvisited tabs). Duplicate Tab has no default key; a pinned tab's or Favorite's copy goes to the top of Today; Easels and Notes aren't duplicated. Handoff: the Peek page counts, nothing is published while no browser window is key, inbound Handoff not built. Space icons: 16 symbols, a typed emoji wins, a brief launch flash until `SpaceRecord` carries the icon. Space sharing: unique name on import ("Reading 2"), Favorites / Easels / Notes / feeds never exported, File menu items live in Tools. Developer mode: on in incognito (in memory), pill shows host:port + path without the scheme, quick actions in a strip under the pill. Unread badges: Favorites and pinned rows only, count only at the very start or end of the title, no favicon badges. "Not secure" caption: none for localhost / loopback or in developer mode; Clear Browsing Data keeps per-site privacy answers.
   - **Privacy:** own HTTPS-First instead of WebKit's native policy; 3 s timeout, fallback on any network failure (not on an https error status); explicit non-default ports never upgraded; a scheme-less typed address still goes to https first with the switch off. Per-site tracking-parameter rules (Amazon, YouTube, Spotify, X, LinkedIn, TikTok). Content blocking off for a site no longer keeps its tracking parameters (own switch). Cookie banners: hidden when no reject path exists; a reject label containing a consent word ("Nur notwendige zulassen") is vetoed, so that banner is hidden, not rejected; on "pay or accept" banners (repubblica.it "Rifiuta e abbonati") the reject path is pressed and leads to the subscription offer (alternative: treat as no reject path and hide). Auto-play default "Stop Media with Sound"; changing it applies on the next navigation. Forced dark uses the page's own dark scheme, else a filter (iframes stay light); a forced page exported as PDF stays dark. Strong password row replaces saved-login suggestions on a new-password field, also in Peek, never in incognito. "Forget This Site" also forgets the site's privacy answers.
   - **System:** Focus: a window opened while a Focus is on joins its Space; "Hide other Spaces" not built. Spotlight indexes titles and addresses only (never note text), is not cleared by Clear Browsing Data; intents never act on a private window; Summarise opens the existing card. Backups ON by default (daily, 7 daily + 4 weekly, 2 GB cap, Captures included, settings travel with them); restore applies at next launch (no "Restart Now"); `Replaced-*` folders are never deleted by Aere; damaged backup folders are left alone. Dia: open tabs import as one pinned Space "Dia tabs"; Dia's bundle id is a guess (not installed here). GitHub: open PRs newest first, capped at 25; back-off in memory only, shared across GitHub folders; github.com only. Space suggestions: the window stays in its Space after Move (toast with Undo); any new Today tab is a candidate; Not Now per session, Never per profile and host.
8. **From the 2026-12-10 gap round 2 (defaults kept, to confirm):**
   - **Lead defaults:** search suggestions OFF; private window lock ON; weekly compromised-password check ON (AC power only; Safari checks without asking, Chrome asks once); pop-ups Block and Notify with no global allow switch; Dock launchers are small script apps and the Dock is never edited.
   - **Pop-ups:** Clear Browsing Data keeps the answers (as Safari), Forget This Site drops them; "Open It" opens only http(s) addresses (so never `about:blank`).
   - **Privacy Report:** first-party blocked loads are not counted (Safari counts third-party trackers only); Clear Browsing Data empties the whole report whenever it reaches the privacy hook; private windows show the card with "No report in private windows".
   - **Password health / import:** reuse = same password on different registrable sites (two user names on one site is not reuse); compromised flags persist as non-secret marks in defaults; weak rules are Aere's own (no zxcvbn); markers use row indices. CSV import skips plain http rows, reads bare hosts as https, refuses files over 20 MB / 50,000 rows instead of cutting them, accepts UTF-16 with a byte order mark only, defaults conflicts to Keep, never imports notes / titles / one-time-code secrets, and moves the CSV to the Trash only when the user presses the button.
   - **Listen to Page:** the title is read first; skip back goes to the previous paragraph; speed and voice changes restart the sentence and are not saved; the player closes when the article ends; play on a muted tab plays; reloading the same page keeps reading, another address stops it; closing the window the player is in ends the reading.
   - **Reading List:** opening marks the item read at once; re-adding moves it to the top, unread, with a fresh copy; the 500 MB cap is shared by all profiles; the copy is shown only for network failures, never HTTP error pages; the viewer may still load missing resources from the network (no cookies, no scripts) rather than show unstyled copies.
   - **Highlights:** a page can read the highlighted ranges through `CSS.highlights` (as with Safari's own); Send to Note makes a note in Today without switching to it; a highlight whose text changed is kept and listed as not found; highlighting the same words again recolours instead of adding a twin; a click on a marker opens the Edit card 350 ms later; the floating selection button shows after every mouse selection (a Settings row to turn it off is not built).
   - **Web apps:** a script launcher that opens Aere and exits (a window's Dock icon is Aere's); location `~/Applications/Aere Web Apps/` (Dev: `Aere Web Apps (Dev)/`); the app shares the profile's website data; clicked out-of-scope links go to the browser, redirects and script navigations stay; app windows are not recorded in History; ⌘L opens the page in the browser and ⌘T does nothing there; adding a site that already is an app opens it.
   - **Suggestions:** the setting is in Privacy, not Browsing; the plain "Search <engine>" row stays first and suggestions keep at least 4 places; the secret-like rule can block a rare legitimate single word such as `Summer2024!x`; custom and site-search engines get none; the browser's own User-Agent is sent.
   - **Private lock:** triggers are screen lock, screen saver and sleep (no inactivity timer, unlike Safari); the command works with the setting off; one unlock unlocks every locked private window (Safari asks per window); Peek and private Little Arc panels are hidden, not closed; `sharingType` unchanged; only ⌘N, ⇧⌘N, ⌘W, ⇧⌘W work while locked; a Mac with no login password cannot unlock a locked window (it can only be closed).
10. **M18 agentic browsing (defaults kept, to confirm):**
   - The agent window opens behind the user's windows and never activates Aere.
   - Stop pauses all of a session's tabs (not only the one on screen).
   - A "once" grant covers its origin for 30 s, not a single request.
   - Downloads from agent tabs always ask, even on granted origins.
   - `run` (page JavaScript) is off per session until the user allows it.
   - "Always" site grants expire after 30 days.
   - "Always" MCP consent is keyed by the name the agent reports itself (`clientInfo.name`): any local agent could claim a remembered name. Settings ▸ Agents ▸ Allowed agents shows and forgets them; a stronger identity (e.g. the parent process's code signature) would need a decision.
   - OpenRouter's $10 / 30-day key limit on the consent URL and ChatGPT's OAuth endpoints / port 1455 are unverified against the live services (no real accounts used).
11. **M18 Phase 5 Agent pane (defaults kept, to confirm):**
   - **Provider terms:** Claude Code runs in the pane through ACP (`claude-agent-acp`) on the person's own Claude login; Anthropic's position on ACP use with a subscription was in flux in June 2026. Check before shipping the pane in a release.
   - **Shortcut:** ⇧⌘A opens and closes the pane by default (rebindable in Settings ▸ Shortcuts).
   - **Terminal capability stays off** for every agent, even with a project folder picked; turning it on needs its own consent design.
   - **Small windows:** in a very small window the pane keeps a sliver while the page keeps its 300 pt minimum.
   - **Watch after the agent window closes:** if the agent window closes while its tab is watched, the web view stays in the Watch pane with no home window until Watch ends, and is then released with the tab.
   - Chips read the selected tab even while a Peek is open (the Peek page is not sent).
9. **Logo:** "Window" is in use; the owner is "not married to it". 11 concepts are kept in `brand/concepts/`.

### 7b. Engineering follow-ups (no decision needed, not started)

- **Update card (#1411):** the custom Sparkle driver has not done a real update yet; it shipped in beta 7 (build 591, published 2026-12-10), which betas 5–6 receive through Sparkle's old window; the card itself is first seen when beta 8 is published.
- **Harness:** test the 2026-12-07 browserbench fixes against real browsers (about 180 s Suits, Vision OCR on full-size shots). Record Zen's compositor from about:support (needs a real run).
- **Command Bar answers:** tune the confidence threshold against the real embedder.
- **Tidy Downloads:** check naming quality with the real model.
- **Tidy Titles and non-English:** check non-English titles in Tidy Titles and Tidy Tabs.
- **`Workspace.historyIndex`:** it builds itself on first touch. The ai area guarded the one caller it found, but a broader guard belongs in `Workspace.swift`.
- **Typed-text check:** a field inside a cross-origin frame can't be read, so its text can be lost when the tab sleeps. A page that fills its own fields by script counts as typed and never sleeps.
- **Not built from M16:** tidy downloads by content, a local MLX model (deferred).
- **Public repo (2026-12-09):** GPLv3 + notices, CONTRIBUTING / SECURITY / TRADEMARKS, README (its GIFs were taken out on 2026-12-23), `docs/README.md` index are in. Still the owner's: making the GitHub repo public and pushing, a Developer ID + notarization for beta builds, the passkey entitlement request (`docs/roadmap.md`). Old commits still mention the local agent-instructions file by name (no co-author trailers anywhere); a squashed fresh history for the public repo is an open choice.

- (Gap round 2 review) Compromised-password marks (`PasswordHealth.healthMark`): an unsalted truncated SHA-256 of the login id in UserDefaults; make it an HMAC with a per-install key in the Keychain.
- (Gap round 2 review) `WebAppCenter.iconImage(of:)` (each Manage Web Apps reload) and `chooseIconFile()` read and decode icons (up to 4 / 8 MB) on the main thread; load them off the main actor like `discover`.
- (Gap round 2) Optional hooks not built: a sidebar speaker mark on the tab being read aloud, the View menu's Pause / Resume Listening title, Listen's tab exempt from the background-tab budget, an Engine tab-closed callback (Listen polls every 0.25 s while a session exists).

- (M18 finish) `EaselCanvasE2ETests` page-only menu check matches any enabled main-menu title containing "Find", so a system Services item such as "Show in Finder" fails it; match whole words or skip the Services submenu.
- (M18) Not built: Phase 5 (Agent pane inside Aere over ACP; decided: docked on the right with a Watch mode tab, replacing `AgentMonitorController.expandHandler`) and Phase 6 (benchmark and tuning against the plan's budgets).
- (M18b) The driver's page text of YouTube (channel names), Amazon (prices under sponsored tiles) and Reddit (titles after the JS challenge) is partial: 4 of 18 real-site answers failed on it (`docs/features/m18-agent-monitor.md` "Real sites").
- (Main @ 078c761, found in the M18b finish run) `MediaE2ETests.testMiniplayerFallbackShowsOnlyTheVideoThroughTheStyleSheet` and `PerfAndDeadCodeE2ETests.testShellSwitchesRedrawOnlyWhatChanged` fail on main too (miniplayer / back-forward round): see 4s.
- (M18b) Same-name session numbers follow the listed entries, so "· 2" becomes unnumbered when the older session leaves; a stable per-session number would need the center to keep one.
- (M18) Several agent tests leave a web view alive at teardown, so their data store reads "in use" until the host exits (`AgentDriverE2ETests` testQAGarbageRefs… / testZeroScripts…, `AgentBridgeE2ETests` testRealDriverThroughMCP, `RealAgentsE2ETests`); the next host's sweep removes them, but a class run that ends the run leaves them on disk until then. Find who holds the web view.

### 7c. Never verified on real hardware or real services (by design, the suite runs headless in a test host)

- **AI features verified on the real model (2026-12-10, rule 5 in `docs/development.md`, #1415–#1416):** Tidy Tabs on small Todays, Summarise, Ask, link previews, Tidy Tab Titles (model path), Tidy Downloads naming, Command Bar answers (fixed: right tab first 11/12, was 3/12), History meaning search (same fix, checked through `RealLinksAIE2ETests`), Space suggestions (needs 2+ tabs in the other Space). Still open: real browsing data beyond invented titles, non-English titles, the real power source's paused note on a real battery.

- **Input:** real trackpad feel (swipe, pinch, momentum; the miniplayer pinch fix of 2026-12-11, #1602), a real macOS Space switch opening the miniplayer (#1600) and the 8 pt strip with a real pointer.
- **On-screen rendering:** smoothness at 60 / 120 Hz, a real `NSDraggingSession`, real PiP windows, real menus.
- **Apple services:** Keychain, Touch ID, Notification Center delivery, the Translation framework download, real print and save panels, Full Disk Access grants, the default-browser call.
- **Network:** real feeds and TLS, real Chrome Web Store downloads, EasyList downloads (never done in development).
- **Gap round 2026-12-10:** real keyboard ⌃ hold timing and a real pointer resting on a Favorite tile; a real Handoff reaching a phone; real save / open panels, Finder drags and the Character Viewer for Space sharing and icons; the real Web Inspector window; real captive portals and HSTS-preloaded hosts against Aere's HTTPS attempt; cookie banners on the other platforms' real sites (TrustArc, Usercentrics, Funding Choices, Osano, Complianz, CookieYes, Quantcast, Cookiebot: fixtures only) and EU-region variants; forced dark in iframes and on very large pages, real Light/Dark switching while a forced page is open; real Keychain (GitHub token, saved strong passwords); real `CSSearchableIndex` results in ⌘Space, Shortcuts.app listing the intents, a real Focus filter; backups over days, large Captures, a crash in the middle of a launch-time restore (data stays in `Replaced-*`, nothing moves it back); Dia's real bundle id and bookmarks, GitHub Enterprise and real 403 / 301 behaviour; Space suggestions on real tab titles; the real app's asynchronous `launch()` path for the system hooks; the Release build.
- **Gap round 2026-12-10, round 2:** pop-ups on real sites and WebKit builds without `_isUserInitiated`; real `NSOpenPanel` / Trash / Keychain writes of a large CSV import and real exports from each password manager; the real HIBP service beyond the opt-in run, rate limiting (429), the background check's AC power source and hourly timer on a real Mac, real `/.well-known/change-password` redirects; days across DST in the Privacy Report; real speech through the speakers (`SystemListenSynthesizer`, `pauseSpeaking`, the real voice list), a real right-click menu; the Reading List copy with the network really off, pages that never finish loading, a tab moved to another window or profile with Remove-after-reading; highlights with a real right mouse button, trackpad / keyboard selection, shadow DOM, iframes and a real second window; running a real web-app launcher (`open -b`) and clicking it in the Dock, Gatekeeper on another Mac (ad-hoc signature), Spotlight / Launchpad finding the launcher; more than one query per real engine and non-English suggestions, captive portals and proxies; the real LocalAuthentication prompt, the real distributed screen-lock / screen-saver notifications and sleep, what Mission Control or screen sharing capture of a locked window, a window minimised before it locked keeps its old Dock picture; the Release build.
- **M18 agents:** real agents run only against fixture pages on loopback, one run each (model behaviour varies run to run); Gemini CLI, Antigravity and Cursor were never driven for real; Connect never wrote a real agent's config (tests use a temporary home); real sign-ins and the real Keychain store for agent credentials untested; the agent window's "behind, never active" on a real desktop untested.
- **M18b agent monitor:** the real on-screen panel (floating level, all Spaces, fade-in, fold animation, dragging, a real pointer over it), a real Dock badge and a real Notification Center notification (recording seam under tests), a real Expand activating Aere, Reduce Motion on screen.
- **M18 Phase 5 Agent pane:** claude-agent-acp, codex-acp, Gemini CLI and Copilot never run (only real `codex app-server`); the permission card on the real path; an agent that calls `setsid`; the pane's slide, divider and Watch on a real screen with a real trackpad; VoiceOver on the queued permission card.
- **Release builds:** the stripped Release app under the suite (the agent monitor never ran in a Release build); a real Sparkle update round trip (first possible: beta 5 → beta 6).

## 8. Commands you will need

```bash
cd browser   # the repository root
tools/e2e.sh                                               # full suite, default slot (~16–20 min)
tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/AIExtrasE2ETests"   # one class in a parallel slot
xcodebuild build-for-testing -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" -derivedDataPath /tmp/aere-dd   # compile all targets, run nothing
AERE_SYNC_PROFILE=<file> tools/make-aere-browser-dmg.sh    # Release .dmg → dist/ (refuses a dirty tree; the file: docs/development.md, "Sync")
tools/ai-guard.sh                                          # must stay green (no server model anywhere)
python3 -I tools/bench/browserbench.py --self-test         # harness self-check (no browser opened)
```

**Opt-in suites:**
- `--real-sites`: public websites, read-only.
- `--real-ai`: Apple's on-device model, with invented text only.
- `--real-import`: the owner's real browser data, read-only copies, Dev build only.
- `TEST_RUNNER_AERE_PERF_LONG=1`: the two 10-tab idle probes.

## 9. Where things live

| Kind | Path |
|---|---|
| App code | `Aere Browser/` (Design/, Engine/, Persistence/, BrowserShell/, Features/<feature>/) |
| E2E tests | `Aere BrowserE2ETests/` (Harness/, Features/<Feature>E2ETests[+Topic].swift, Suite/, Smoke/). Add tests to the feature's class, never a new Adversarial / QA class. |
| Benchmarks | `tools/bench/`: `bench.py`, `browserbench.py` + `bbtool.swift`, `display/` (60 / 120 Hz switch), `build-bench-app.sh`, `cleanup-bench-app.sh` |
| Results (not durable) | `/tmp/aere-bench-results/…`, `/tmp/aere-e2e-snapshots/`, `/tmp/aere-dd*/Logs/e2e/` |
| Release output | `dist/` (gitignored) |
