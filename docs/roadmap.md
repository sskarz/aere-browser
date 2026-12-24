# Aere Browser Roadmap (M12 onwards)

This is the reference list of everything Aere still lacks compared with Arc, Zen and Safari, grouped into milestones. It was written on 2026-12-03, after M1–M11, from the project docs, a search of the code, and what Arc, Zen and Safari offer.

**How these milestones are run**
- One milestone at a time, in order. Inside a milestone, one feature set at a time: feature sets share shell files (`BrowserWindowController`, `AereStore`, the menus), and two E2E runs at once collide.
- Each feature set is built with its E2E tests written alongside it.
- The diff is reviewed and the tests are rerun.
- A separate QA pass then tries to break the feature with extra adversarial E2E tests before anything is committed.
- At the end of a milestone: the full `Aere BrowserE2ETests` suite passes, the docs are updated (`docs/development.md`, `docs/architecture.md`, `docs/bugs-and-lessons.md`, `docs/features/*.md`), and the work is committed locally on `main` (never pushed).
- **Testing bar for every item:**
  - App-hosted E2E tests drive the real window with real clicks and key events.
  - Pages come from the local fixture server, never the public internet.
  - Every new `aere.*` identifier, shortcut, command and menu item is exercised.
  - Light and Dark snapshots go to `/tmp/aere-e2e-snapshots`.
  - Persistence is checked across a relaunch.
  - Adversarial cases come from the QA pass.
  - Nothing touches the user's real Keychain, browser data, downloads folder or printers.

Status key: **Planned**, **In progress**, **Done (commit)**, **Needs a decision** (blocked on the owner's choice).

---

## M12 — Daily-driver basics (Safari parity)

| # | Feature | What "done" means | Status |
|---|---|---|---|
| 12a | **History view and clearing browsing data** | ⌘Y and History menu → "Show All History" open a History card (`aere.historyCard`) grouped by day with search. Each row opens its page or deletes itself. "Clear History…" offers ranges (last hour, today, today and yesterday, all) and lets you pick history, cookies and site data, and cached files; the data goes through the profile's `WKWebsiteDataStore`. Site settings gain "Forget This Site" (history + website data for that site). Incognito records and shows nothing. | Done (6c14aa4) |
| 12b | **Print, Save as PDF, Save Page As, ask where to save** | ⌘P prints the page through `WKWebView.printOperation`. Export as PDF (`createPDF`) and Save Page As (`.webarchive`) go through a save panel. A Settings option asks where to save each download. Under tests the save panel and print job are answered by hooks and write to temp files, never to a printer or the real Downloads folder. | Done (37e1fe5) |
| 12c | **Passwords: save, autofill, manager** | A login form submission offers "Save password?" as a tab notice (Save / Never for this site / Not now). Focusing a login field on a site with saved logins shows a suggestion card that fills the username and password. A Passwords card lists, copies (after device authentication) and deletes logins per profile. Logins are stored in the Keychain per profile; tests use an in-memory store and never touch the real Keychain. Saving needs https or localhost; filling happens only in the main frame on an exact origin match. Incognito neither saves nor fills. | Done (8dd3e7c) |
| 12d | **Translate pages on-device** | Detect the page language. "Translate Page" (Command Bar, address pill) translates the page's text in place with Apple's on-device Translation framework (`TranslationSession(installedSource:target:)`, macOS 26), and "Show Original" restores it. Languages that aren't installed say so and offer to download them. Tests use a fake translator, so no models are downloaded. | Done (M12d commit) |
| 12e | **Website notifications** | Sites on https or loopback can ask to show notifications from the main frame after a native Scribble prompt (Allow / Don't Allow), remembered per profile and site, listed and resettable in site settings; notifications go to Notification Center and a click brings back the tab. **Decided 2026-12-03:** a small `Notification` shim is injected into the page world, the one exception to the "never inject into the page world" rule; native code validates every message (frame origin from WebKit, permission, size and rate limits). No Push API or service-worker notifications. Incognito auto-denies. | Done (build + adversarial QA: 20 tests, lessons 152–165; real Notification Center delivery untested) |
| 12f | **Passkeys and form autofill** | Address autofill (name, email, phone, postal address) per profile, filled only after a choice on a visible field, like passwords. **Decided 2026-12-03:** addresses only, no cards. Passkeys moved to Release (decided 2026-12-03). | Addresses done (build + adversarial QA: 21 tests, lessons 167–178; English heuristics, US/Canada regions; passkeys at Release) |

## M13 — Arc and Zen quality of life

Run as two parallel worktrees (m13a sidebar and layout, slot 1; m13b shortcuts, search, PiP, slot 2), each with a build pass and an adversarial QA pass, then squash-merged one at a time with a full suite on `main` after each. Not done: default shortcuts for the M13a commands (suggestions in the M13a doc), a spring animation for the swipe, compact reveal while the Command Bar is open or on a drag from another app.

| Feature | What "done" means | Status |
|---|---|---|
| Pinned tab home URL | A pinned tab that has navigated away shows a "/" marker. Clicking the icon or "Back to Pinned URL" returns to its saved home URL (`SidebarItem.url` already keeps it). | Done (M13a: `docs/features/m13a-sidebar-and-layout.md`) |
| ⇧⌘C Copy URL | Copies the current page's URL from any window and shows a small "Copied" toast (Little Arc has a button already). | Done (M13b: `docs/features/m13b-shortcuts-search-pip.md`) |
| Auto picture-in-picture | A playing video pops into PiP when you switch away from its tab, and returns when you come back. Can be turned off in Settings. | Done (M13b: `docs/features/m13b-shortcuts-search-pip.md`); defaults off under the test host, dry run there |
| Swipe between Spaces | A two-finger horizontal trackpad swipe on the sidebar moves to the next or previous Space with the Space bezel following. | Done (M13a: `docs/features/m13a-sidebar-and-layout.md`); real trackpad untested |
| Site search shortcuts | Typing a keyword ("yt", "gh", "w") then Tab in the Command Bar searches that site. The list can be edited in Settings. | Done (M13b: `docs/features/m13b-shortcuts-search-pip.md`) |
| Compact mode (Zen) | The sidebar and header auto-hide and slide back when the pointer reaches the window edge. | Done (M13a), then **removed** 2026-12-04 (owner's decision): the collapsed sidebar now floats in from the edge the same way (see UI fixes below) |
| Sidebar on the right | A Settings option mirrors the layout. | Done (M13a: `docs/features/m13a-sidebar-and-layout.md`) |
| Custom keyboard shortcuts | A Settings page to rebind `BrowserShortcut`s, with conflict checks. | Done (M13b: `docs/features/m13b-shortcuts-search-pip.md`) |
| Mute tab from the sidebar | A speaker button on a playing tab's row. | Done (M13a: `docs/features/m13a-sidebar-and-layout.md`); uses private WebKit page mute |

## M14 — Arc extras

| Feature | What "done" means | Status |
|---|---|---|
| Notes | Plain rich-text notes as sidebar items (Arc's Notes), separate from Easels, persisted and searchable from the Command Bar. | Done (`docs/features/m14-notes.md`): schema v17, ⌃⌘N, refused in incognito, no images |
| Library | One card for Downloads, Easels, Notes, media and Spaces (Arc's Library). | Done (now a drawer: `docs/features/library-drawer-2026-12-14.md`): ⇧⌘L, search across sections, two-press delete, Downloads only in incognito |
| Capture | A screenshot tool for a region or the whole page, saved to an Easel, the clipboard or a file. | Done (`docs/features/m14-capture.md`): ⇧⌘2, whole page cut at 16,384 pt, captures kept for the Library |
| Live Folders | Pinned folders that refresh from a feed (RSS/Atom first; GitHub pull requests later need a token). | Done for RSS/Atom (`docs/features/m14-live-folders.md`): schema v18; GitHub pull requests still need a token |

## M15 — Finishing built features

| Area | Remaining work | Status |
|---|---|---|
| Split View | Vertical and grid layouts; drag a tab into a pane. | Done (M15a) |
| Web extensions | Tab events, URL-access prompts (today they are always denied), toolbar icons, popup sizing, `.crx` signature checks, installing from the Chrome Web Store by URL. | Done (M15b); Google's publisher signature not required (owner's decision, 2026-12-04) |
| Easels | Rename, card resize, undo that survives leaving the canvas, clip images stored outside the document JSON, pressure ink. | Done (M15b) except redo |
| Air Traffic Control | Optionally route links clicked inside Aere, not only links from other apps. | Done (M15b), off by default |
| Little Arc | Moving a page into a Space with another profile without a reload (if WebKit allows) or with a clear notice. | Done (M15a): reload with a notice (WebKit can't move a page between data stores) |
| Importers | Verify against real Chrome, Arc, Firefox and Safari profiles, on a copy and with the owner's permission. | Done 2026-12-05 (`docs/features/importers-real-data.md`): opt-in read-only check on the Dev build; Arc and Zen imported, Chrome / Brave / Edge / Safari need Full Disk Access for the Dev app, Firefox not installed. Zen added; every browser has an icon |
| Drag and drop | Between windows and into other apps. | Done (M15a) |
| Space colour | Eyedropper, hex entry, animated transitions between colours. | Done (M15a) |

## Easels and importers (2026-12-05)

Owner's requests, run together with M14 as six streams (build → review → adversarial QA → linear merge; full suite on the result). Lessons #520–#611.

| Request | What changed | Status |
|---|---|---|
| Easels shouldn't use tab shortcuts; ⇧⌘T like modern browsers | ⌘W closes the selected tab / Easel / Note; ⌘T new tab only; ⇧⌘T reopens the last closed item of any kind from one per-window stack; page-only keys, commands and menu items do nothing on an Easel or Note | Done (`easel-canvas.md`) |
| Continuous Easel canvas | Grows in all four directions without jumps, scrolls on both axes, Scribble indicators, auto-scroll near edges; lazy card views (5,000 items: load 22 ms, move 0.14 ms) | Done; real trackpad momentum untested |
| Zoom on Easels (owner said yes) | Pinch on the pointer, ⌘+ / ⌘− / ⌘0, 10–400 %, vector ink, editable cards, saved per Easel | Done; real pinch untested |
| Add Zen; icons for every browser; test on real data (Dev only) | Zen importer (workspaces → Spaces, pinned, Essentials); every channel id tried, Scribble initial fallback; opt-in read-only real-data test | Done; real contents of Chrome / Brave / Edge / Safari need Full Disk Access |

## M16 — Sync, sharing and AI (each needs a decision first; AI done 2026-12-05)

| Feature | Decision needed | Status |
|---|---|---|
| Sync between Macs | CloudKit (no server, Apple ID) or our own backend. What syncs: Spaces, pinned tabs, Boosts, Easels, Notes, settings. | First step built 2026-12-22 on the person's own iCloud (`docs/features/sync-design.md`); hidden until the builds have the iCloud entitlement, and not tried against real iCloud yet |
| Shared Spaces and folders | Needs sync first, plus sharing rules. | A first step without a server is **done 2026-12-10**: share a Space, folder or Split View as a web page / Markdown / links and add it from a file or a shared page (gap round, shell). Live shared Spaces still need sync |
| AI features (Arc Max style) | Decided 2026-12-04: on-device Apple Foundation Models only, off by default, never Private Cloud Compute (build check), battery rule for automatic work; the local MLX model deferred | **Done 2026-12-05** (M16a–d + Tidy quality round; `docs/features/m16-*.md`, architecture section 31, lessons #700–#759): AI foundation (engine seam, fake, queue, policy, budget, Settings ▸ AI, onboarding toggle, `tools/ai-guard.sh`); Tidy Tabs into Today folders (⌃⌘T, embeddings + one naming call, the Zen mod's validation / staleness / rollback, undo); Summarise Page (⌥⌘S); Ask in the find bar (grounded quotes); ⇧-hover link previews (credential-less, no local hosts); Command Bar "Ask <provider>" rows; history meaning index (schema v19). Extras done 2026-12-07 (`docs/features/m16-ai-extras.md`): Tidy Tab Titles, Tidy Downloads, Command Bar answers about tabs / History (retrieval only), Peek summary, AIQueue pending deadlines. Still open: the local MLX model (deferred by the owner) |

## Gap round (2026-12-10)

Done, three areas (`docs/features/shell-2026-12-10.md`, `privacy-2026-12-10.md`, `system-2026-12-10.md`; lessons #1100–#1249; schema v21–v23):
- **Shell:** ⌃Tab recently-used switcher, Duplicate Tab, Handoff, Space icons, Space sharing without a server, developer mode for local pages, Favorites previews + unread badges, privacy surfaces (View ▸ Dark Appearance for This Site, "Not secure" caption, cleaned shared links).
- **Privacy:** HTTPS-First with fallback, tracking-parameter stripping, reject-only cookie banners, per-site auto-play, per-site forced dark, Use Strong Password.
- **System:** App Intents / Shortcuts, Focus filter, Spotlight (off by default), local profile backups with restore at next launch, Dia import, GitHub pull requests in Live Folders, on-device Space suggestions (off by default).
- **Sync between Macs:** first step built 2026-12-22 (`docs/features/sync-design.md`). Live shared Spaces and a "Hide other Spaces" Focus mode depend on it / on sidebar work and are open.

## Gap round 2 (2026-12-10)

Done, items 2–11 of the gap list in three areas (`docs/features/security-2026-12-10.md`, `reading-2026-12-10.md`, `apps-2026-12-10.md`; lessons #1250–#1399; schema v24–v28; architecture section 37):
- **Security:** pop-ups per site (Block and Notify / Block / Allow, in-page notice, Site Settings row); Privacy Report (30 days, third-party trackers only); compromised / reused / weak password checks with Change Password (Have I Been Pwned range API, k-anonymity); import passwords from a CSV file.
- **Reading:** Listen to Page; Reading List with offline web-archive copies and a Library section; Highlights (CSS Custom Highlight API, text-quote anchors, notes, Send to Note / Add to Easel).
- **Apps:** web apps / Add to Dock (launcher app in `~/Applications/Aere Web Apps/`, own window, `aere-webapp://` scheme); opt-in search suggestions as you type (off by default); Touch ID lock for private windows (on by default).
- **Built later by the Lead's wiring:** Command Bar commands, File / View / Window / Tools menu items, Settings rows and launch hooks for all of the above.
- **Left open (optional hooks):** a sidebar speaker indicator for Listen to Page, Pause / Resume in the View menu item, Listen in the never-sleep set, an Engine tab-closed callback; a Settings switch for the highlight button. The defaults are in the three pages above.
- **Still not built:** sync between Macs (design only).

## M18 — Agentic browsing (Phases 0–4 done 2026-12-10)

Plan: `docs/features/m18-agents-plan.md` (research in `docs/research/`). Your own coding agents (Claude Code, Codex, Gemini CLI, Cursor, Antigravity) drive Aere through an MCP server and a CLI, and later run inside an Agent pane over ACP. Agent tabs live in a logged-out Agent profile by default, with per-site read / act grants that come only from Aere's own UI.

Owner decisions:
- a separate module from the on-device AI;
- logged out by default, with a switch for signed-in sessions;
- Gemini by API key only, and Aere never launches `agy`;
- page console capture in agent tabs only.

Mods and agent-made extensions are on hold.

Schema v29, lessons #1450–#1589 (overflow past #1549 listed in `docs/bugs-and-lessons.md`).

Status: Phase 0 (groundwork) done 2026-12-10 on branch `m18-phase0`: schema v29, the `AereAgentKit` framework and `aere` helper inside the app, identity / socket rules, the Agents Settings tab (master switch only), the Agents core and the cross-cutting hooks; see `docs/features/m18-agents-groundwork.md`. Phases 1–4 done 2026-12-10 and merged (main @ 3179387), finished on branch `m18-finish`: driver (`m18-agent-driver.md`), sessions and safety (`m18-agent-safety.md`), bridge with the `aere` helper, MCP server, command line and one-click Connect (`m18-agent-bridge.md`), Settings ▸ Agents with credentials and an onboarding row (`m18-agent-settings.md`). Real agents (opt-in `RealAgentsE2ETests`, Claude Code haiku and Codex gpt-6-luna): 16 of 16 scenarios after the finish round. Full suite: 1439 tests: 1317 pass + 121 opt-in skips + 1 failure that passed on its one re-run (EaselCanvasE2ETests: an enabled main-menu item "Show in Finder" matched the test's "Find" check; no Aere code makes that item, most likely a macOS Services entry; 13/13 on the re-run), 0 data stores left after the sweep. Not built: Phase 5 (Agent pane over ACP), Phase 6 (benchmark and tuning). The defaults are in `docs/features/m18-agent-safety.md`.

## UI fixes from the owner's report (2026-12-04)

Fixed with parallel worktrees (one per issue) and merged one at a time. Details in `docs/features/ui-fixes-*.md`, architecture section 26.

| Issue (owner's words, shortened) | What changed | Status |
|---|---|---|
| Pages don't fit the window; part of the page off the right side; Easel too | The page card sets its inner frames without implicit animation, so the page and Easel follow an animated collapse, resizes, Split View (#380); layout never reads back animated frames (#430) | Done |
| Top bar stays when the sidebar is collapsed; want Arc's full-window page with a draggable edge | Collapsed = page card inside an 8 pt edge (Zen's gap), draggable; sidebar and traffic lights float in at the edge. Compact mode removed (owner's decision) | Done |
| Sidebar width can't be adjusted; copy Zen | Drag handle on the inner edge, 196–500 pt, fold-away below 60, double click or View ▸ Reset Sidebar Width, saved for every window | Done |
| New Easels land in Pinned; no × on Easels; Easel button should be optional | New Easels in Today; × / ⌘W like sites (Pinned: unload; Today: archive, restorable, schema v16); Settings switch (default on) | Done; archived tabs and Easels expire after 30 days; ⇧⌘T stays website-only (owner's decisions). Open: auto-archive idle Easels? |
| Boxes miss their left side; all boxes look the same | Outlines always close; per-seed variants (start, direction, overlap, corners, bows, second pass) | Done; strength adjustable |
| Outer edge shows the other Space's colour | Fixed on the owner's second report (#422): the Space bezel's 8 pt ring never repainted on a Space switch (it was first put down to the wallpaper). Start page's pale top strip fixed (#420) | Done |
| Real websites and their rendering in the E2E tests | Opt-in `RealSiteRenderingE2ETests` (12 sites) + `tools/e2e.sh --real-sites`; found #430; mini-player pause fixed for YouTube (#432) | Done; stays opt-in (needs the network) |

## Smoothness round (2026-12-05)

Owner's report: animations (sidebar collapse with ⌘S or by hand) flash the page and aren't smooth; the two-finger Space swipe is inconsistent, needs a long swipe and doesn't blend; state changes snap across the app; Settings needs tabs of related settings like Arc/Zen. Four streams (build → review → QA → merge), then an opt-in demo video. Details in `docs/features/` (smooth-sidebar-collapse, interactive-space-swipe, state-blending-transitions, settings-tabs, smoothness-demo-video), architecture section 28, lessons #459–#499.

| Issue | What changed | Status |
|---|---|---|
| Sidebar collapse flashes the page, not smooth | One display-link transition; old page as a stretched snapshot cover while the web view is resized once to its final size; edge artwork frozen during the move; floating slide gated | Done (7 + 21 tests) |
| Space swipe inconsistent, long, no blend | Wider direction cone, 28 % / 90 pt commit, velocity flicks, line deltas scaled; contents follow 1:1 with the next Space's sidebar beside them and its colour blending in; display-link settle; dot clicks and "Switch to Space" slide the same way | Done (13 + 17 tests) |
| State changes snap everywhere | `AereMotion`: tab-switch crossfade over the live old page, overlay cards / Peek / Command Bar fade + scale, sidebar rows slide, find bar fades | Done (18 + 19 tests); left: Split View layout changes, start page / Easel switches, Little Arc, mini-player |
| Settings should be tabs of related settings | General / Appearance / Browsing / Privacy / Shortcuts / Site Search, Scribble tab strip, animated window resize, remembered tab, AppKit-owned Settings window | Done (10 + 15 tests); grouping approved by the owner |
| Demo video | `SmoothnessDemoVideoE2ETests` (opt-in) → `dist/smoothness-demo.mp4`, each transition at real speed and 4× slower | Done; frames are composed approximations; no "before" clip |
| (Round 2) Some animations too slow | Every length / curve a token in `AereMotion.Timing` / `Curve`, about a third shorter, fast-start curves; keys and clicks land a settling Space slide | Done (8 + 17 tests; `faster-motion.md`) |
| (Round 2) Page pops into place on collapse; Safari extends it continuously | Research into Safari / WebKit, four approaches measured; live resize every frame with the page's own colour behind unpainted strips; covers and the picture wait removed | Done (9 + 15 tests; `page-edge-collapse.md`); real 60 / 120 Hz feel on a heavy page unverified |

## Round 2 of the owner's report (2026-12-05)

Owner's report after the smoothness rounds. Four streams plus a follow-up (build → review → QA → merge); architecture section 30, lessons #620–#679.

| Issue | What changed | Status |
|---|---|---|
| Two-finger Space swipe got harder, inconsistent; copy Zen | Zen / Gecko research; pure `SpaceSwipeModel` with Zen's travel + speed commit rule, open ambiguous starts, lift-off pull-back cancel, momentum expiry; the claiming event no longer builds the preview (prepared ahead, 31–37 → 0.9 ms) | Done (21 + 6 + 13 tests; `zen-space-swipe.md`); real trackpad feel unverified. Open: wrap around at the ends like Zen? swipe from the header / collapsed edge? less-than-1:1 follow? |
| Corner hooks and a double outline while the card resizes | Strips own their pictures; outline nine-sliced with fixed corners and an anchored rough pen; checker shadow redrawn per size; no implicit picture cross-fades | Done (6 + 16 tests; `outline-corners.md`); the video's exact picture is not reproducible in the test host (no compositor) |
| Only "Personal" — profiles that share nothing | + menu (New Space / New Profile…), New Profile card, pill / Command Bar / Tools entries, own first Space; isolation audit with one test per data kind; 5 leaks fixed (downloads list, ⇧⌘T, Command Bar tabs, importer target, extension storage) + Easel pictures on a Space move; name cleaning | Done (5 + 19 + 14 tests; `separate-profiles.md`); real Keychain deletes untested |
| Other Space's page appears ~0.5 s late | Neighbour Spaces' selected tabs kept warm; target woken at the slide's start; its live page slides in and lands without a reload or second fade | Done (14 + 15 tests; `instant-space-switch.md`); Release occlusion / long-hidden pages unverified |
| (Round 3) Wrap around, Zen's full-width push, swipe from anywhere but the page | Loop of Spaces; full-card push 1:1 with the fingers; start regions: sidebar, header, outer edge, collapsed edge strip (page keeps back/forward) | Done (16 + 11 + 19 tests); real trackpad / back-forward coexistence unverified. Open: Split View targets pop in at landing (warm the group and push a snapshot?) |

## M17 — Performance and optimisation benchmarking (required, after the features)

The goal is to show Aere is as efficient as Safari and lighter than Chromium browsers, and to fix whatever isn't.
- **Compared with:** Safari, Google Chrome and Zen (installed on the development Mac). Arc if it is installed later.
- **Workloads:** the same scripted set in every browser:
  - cold start to first paint;
  - 1, 10, 30 and 100 tabs of a fixed page set;
  - idle for 5 minutes;
  - scrolling a long page;
  - video playback;
  - switching tabs and Spaces;
  - a heavy web app.
- **Measures:**
  - total resident and physical memory footprint across all of each browser's processes;
  - CPU time and average CPU % (idle and active);
  - energy impact;
  - wakeups per second at idle;
  - time to first paint;
  - frame rate while scrolling.
- **Tools:** `footprint`, `top -stats` / `ps`, `powermetrics` (with the owner's approval, since it needs sudo), Instruments templates (Allocations, Time Profiler, Energy Log) via `xctrace`, and WebKit's own metrics.
- **Running:** scripted, repeatable runs.
  - The machine is plugged in, other apps are closed, and each workload is run several times, reporting the median and spread.
  - The runs must not take over the owner's desktop while they are working; schedule them with the owner.
- **Output:** `docs/features/m17-performance.md` with every number and the method. A regression benchmark (`M17-METRIC` lines) runs in the E2E suite against fixed budgets, so performance can't silently get worse. Each hotspot found becomes a fix with a before/after measurement.
- **Already in place:** hibernation of idle tabs, `MemoryBatteryE2ETests` (30 tabs → web views and WebContent processes released), animation capped at 30 fps and paused when occluded.
- **Status (2026-12-04): first pass done.** Run overnight as two parallel worktrees, then a benchmark: a code-size pass (lessons 250–254) and a runtime pass (lessons 260–265).
  - **Harness:** `tools/bench/` (local page set, five contenders taking turns, process sums by responsible pid).
  - **Results** (median of 3 measured runs; Aere before → after, against Safari / Chrome / Zen):

    | Measure | Aere before → after | Safari | Chrome | Zen |
    |---|---|---|---|---|
    | Cold start | 516 → 460 ms | 1,261 ms | 502 ms | 1,168 ms |
    | Memory, 30 tabs | 966 → 958 MB | 2,322 MB | 1,343 MB | 5,532 MB |
    | Idle CPU, 30 tabs | 8.1 → 6.2 % | 10.5 % | 4.5 % | 23.2 % |
    | Idle wakeups/s | 361 → 185 | 269 | 161 | 185 |
    | Release binary | 11.8 → 5.5 MB | | | |

  - **Budgets:** `PerformanceBudgetE2ETests` guards tab switch, background tabs being out of the window, the idle app, and launch-from-link.
  - **Not done yet** (from the list above):
    - 100 tabs, a 5-minute idle, scrolling frame rate, video playback, Space switching and a heavy web app;
    - `powermetrics` (needs sudo);
    - public benchmarks (Speedometer, JetStream, MotionMark), since nothing was downloaded overnight;
    - a run on an otherwise idle Mac (the owner's apps stayed open).
  - **Second pass (2026-12-04, merged):** 120 Hz pages on ProMotion (Settings switch, on by default), background tabs unloaded under memory pressure, bezel/card decorations drawn as edge strips (app process 183 → 131 MB at 30 tabs), 60/100-tab bench tooling; lessons 270–273. Checked with no change needed: Aere's window adds nothing measurable to a visible page (the gap to Chrome is WebKit's rendering), iframe-heavy pages, cold start before `main`.
  - **Next:** browserbench.org (Speedometer 3.1, JetStream 3.0, MotionMark 1.3.2 at 60 and 120 fps) against Safari / Chrome / Zen (harness on branch `m17-browserbench`), and a clean 100-tab A/B on a quiet Mac; then the paper backgrounds as tiled layers (~30 MB).
  - **browserbench rerun (2026-12-07, display 60 Hz, verified):** Speedometer 3.1 Aere 57.2 ≈ Chrome 56.9 > Zen 47.1 ≈ Safari 46.3 (Safari with the owner's content blocker on in private windows); MotionMark 1.3.2 Aere ≈ Safari (11,498 / 11,191), Zen 2,333, Chrome n/a (Design fails). JetStream not run yet; a clean Safari run (extensions off in Private Browsing) is planned for the next benchmark (`docs/features/perf-and-dead-code-2026-12-06.md`).
  - **Many-tab idle (2026-12-07):** background-tab budget (10) + glanced tabs sleep after 120 s; Aere idle at 100 tabs 11.4 → 6.8 % CPU, 238 → 148 wakeups/s, 2,193 → 586 MB (`docs/features/many-tab-idle.md`). Cross-browser re-measurement waits for the owner's go.

## Release

| Item | Status |
|---|---|
| Developer ID Application certificate, notarisation (`xcrun notarytool`), stapling, so the `.dmg` opens on other Macs | Needs the owner's Apple Developer account |
| Passkeys (WebAuthn): request Apple's managed browser entitlement `com.apple.developer.web-browser.public-key-credential` with the paid account, then hand WebKit's passkey requests to the system sheet (Apple Passwords and enabled third-party providers such as 1Password or Bitwarden). Until then sites fall back to passwords. Deferred here on 2026-12-03. | Needs the owner's Apple Developer account and Apple's approval |
| Auto-update (Sparkle 2) | Wired (2026-12-04): version numbers, Sparkle 2.10.1, Check for Updates…, Settings switch, release steps in `docs/features/updates-and-releases.md`. Inert until the owner creates the EdDSA signing key and puts the public key in `SUPublicEDKey`; updates for other Macs also need the Developer ID + notarisation row above. A real update round trip is untested |

### Requesting the passkey entitlement (for Release)

Source: Apple's entitlement page, read 2026-12-03 (https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential).

1. **Account.** Join the paid Apple Developer Program. Apple's page says the request must come from the **Account Holder** of an **organization's** developer account. Other roles (Admin, Developer…) get "Your account can't access this page". Whether an individual (sole-developer) account is accepted is not stated; an organization account needs a D-U-N-S number.
2. **Register the App ID** `com.sanskarthapa.Aere-Browser` in Certificates, Identifiers & Profiles, and create the Developer ID Application certificate (also needed for notarisation).
3. **Fill in the form** "macOS Browsers Passkeys": https://developer.apple.com/contact/request/macos-browsers-passkeys/ (signed in as the Account Holder). Apple reviews each request against these criteria, which Aere already meets:
   - `http` and `https` are declared in Info.plist (`CFBundleURLTypes`).
   - On launch the app offers a field for typing a URL (the address pill / start page).
   - Opening an http(s) URL goes straight to that page and renders it unchanged (no unexpected redirects or injected content; safe-browsing warnings are allowed).
4. **When granted,** Apple adds it to the account as a *managed capability*. Turn it on for the App ID, regenerate the Developer ID provisioning profile, and add `com.apple.developer.web-browser.public-key-credential` = `true` (Boolean) to `Aere_Browser.entitlements`. Then build passkey support: WebKit's WebAuthn requests go to the system passkey sheet, which lists Apple Passwords and enabled third-party providers (1Password, Bitwarden…).
5. **Known reports (Apple Developer Forums, not official):** requests can sit in "Submitted" for a while; one developer still saw error 1004 after approval, so plan a test pass on a signed build.
6. **What the form actually asks (opened 2026-12-03 from the owner's individual account, team UK7W47N4TX — it was accessible, so an individual Account Holder can at least file it):** name, email and organisation are prefilled; App Name; App Store URL (optional); App Apple ID (optional); Bundle ID; "Is your app a web browser on macOS?"; "Does your web browser support WebAuthn for web content?"; "Do you plan to integrate your WebAuthn implementation with passkeys saved in iCloud Keychain?"; and a **required public link** where Apple can learn about and download the browser (plus evaluation credentials if a download needs an account). Nothing was submitted.
7. **Public download (2026-12-09):** beta 1 (build 579, signed with Apple Development, not notarized; first launch needs Open Anyway) is at https://github.com/sskarz/aere-browser/releases/tag/v1.0.0-beta.1, and the repo is public. That is the link for the form.
8. **Earlier note:** the repository is private and there is no public download (the only signing identity is "Apple Development", so a `.dmg` is rejected by Gatekeeper on other Macs). File it once a Developer ID-signed, notarised `.dmg` is downloadable from a public page. Draft answers: App Name "Aere Browser"; Bundle ID `com.sanskarthapa.Aere-Browser`; web browser: Yes; WebAuthn: Yes (WKWebView's WebAuthn for web content, through the system passkey sheet); iCloud Keychain: Yes (required by the entitlement — sign in with existing passkeys and save new ones); link: the public download page, with one sentence describing Aere (a native macOS browser on WebKit with Spaces, a sidebar, Split View and a Command Bar, registered for http/https, opening to an address field).
9. **Submitted 2026-12-09 — request ID `BGKZA2A528`.** The first try was refused with "The provided bundle id is not valid or associated with your account": the form needs the bundle ID registered first, so step 2's App ID `com.sanskarthapa.Aere-Browser` (explicit, description "Aere Browser", no capabilities beyond Apple's default In-App Purchase) was registered on team UK7W47N4TX, then the form went through. Answers: the draft in step 8, with the repo and beta 1 release links. Waiting on Apple; when granted, continue at step 4, and take out the note in Settings ▸ Passwords & Addresses (`AereSettingsPaneView.passkeysNote`).
