# Aere Browser: where things stand (2026-12-09)

A hand-off page for anyone picking the project up. It says what exists, what was verified, what
is open, and where the details live. It does not repeat the details: follow the links.

**Read first, in this order:**
1. `docs/development.md`: the rules for every change (non-intrusive tests only, docs current, clean up), the repo layout, build and test commands, and the architecture by milestone. Items 1–31.
2. This page.
3. `docs/roadmap.md`: every planned feature, what is done and what needs a decision.
4. `docs/architecture.md`: the design, sections 1–34.
5. `docs/bugs-and-lessons.md`: lessons #1–#1052 (with gaps), each a concrete root cause and its fix.
6. The `docs/features/*.md` for the area you will touch (51 files plus `m17-bench-results/`; docs/development.md's layout lists each one).

`README.md` is the public overview (features, build steps, licence).

## 1. Snapshot

| | |
|---|---|
| Product | Aere Browser: a native macOS 26+ browser on system WebKit (`WKWebView`). Arc-style workspace (Spaces, Profiles, vertical sidebar, Command Bar, Split View, Peek, Little Arc, Boosts, Easels, Notes) with Safari-class efficiency, drawn in Aere's hand-drawn "Scribble" style. |
| Repo | GitHub `sskarz/aere-browser` (public; one squashed root commit, see `tools/make-aere-browser-dmg.sh` SQUASHED_ROOT), branch `main`. The old private `sskarz/browser` keeps the full pre-release history. |
| Head | `main` at 77e541a plus the docs commit of the 2026-12-08/09 overnight optimization round (core, shell, features areas, section 4a); before it, the 2026-12-08 fix round (run `fixround-2026-12-08`: sidebar, ad block, miniplayer, extensions, each with a follow-up where the full suite found something). The working tree is clean; the run's worktrees and branches are removed. |
| Version | `VERSION` = 1.0.0. The build number is the git commit count. |
| Installed | Release build **575** (2026-12-09: miniplayer gesture mode / pinch / Minimize, removing extensions, quieter address pill, Scribble "Add to Aere" store button with live install state) in `/Applications/Aere Browser.app` (`com.sanskarthapa.Aere-Browser`), signed with an Apple Development identity, so it opens on this Mac only. Previous build 572 is in the Trash. |
| Dev build | "Aere Browser Dev" (`com.sanskarthapa.Aere-Browser.dev`) is what tests and agents run. It shares no data with Release. |
| Tests | Full E2E suite on `main` after the 2026-12-08/09 overnight round (`tools/e2e.sh`, default slot): **878 tests, 788 pass, 90 opt-in skips, 0 fail**, 0 WebKit data stores and 0 defaults files left. Before it: full E2E suite on `main` (2026-12-08, after the fix round, `tools/e2e.sh`, default slot): **787 tests, 700 pass, 87 opt-in skips, 0 fail**, 0 WebKit data stores left. |
| Schema | SQLite `PRAGMA user_version` **20** (`extensions`: `crx_id`, `source_store`, `update_url`, `side_panel_path`). Migrations are append-only. v21 is free. |
| Lessons | #1–#949 used (#828–#829, #908–#909, #925–#929 left unused), then #1000–#1052 from the overnight round (#1028–#1029, #1037–#1039, #1044–#1049, #1053+ unused), #1060–#1062, #1070–#1074, #1080–#1088 (2026-12-09). Next free block: #1090. |
| Machine | MacBook Pro Mac16,7 (M4 Pro, 48 GB), built-in 120 Hz XDR display, macOS 27.3, Xcode beta with the MacOSX27.3 SDK. |

## 2. How work is done here (keep doing it this way)

- **Commits:** local commits on `main`; the owner pushes.
- **Tests never take over the owner's desktop:**
  - Run E2E only through `tools/e2e.sh [--slot N] [-only-testing:"Aere BrowserE2ETests/<Class>"]`.
  - Never run `Aere BrowserUITests` (XCUITest takes over the mouse and keyboard).
  - Never launch an app on the owner's screen "to look at it". Tests write snapshots to `/tmp/aere-e2e-snapshots/`.
- **Rounds:** each request from the owner is a round. Big rounds are split into areas with written file ownership, each built in its own worktree and slot, reviewed, then attacked by adversarial E2E tests; areas are merged one at a time with the full suite run after each. Small changes are done directly.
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
| Infra | Dev / Release identities, parallel test slots, Sparkle 2 (built in but switched off) | `build-flavors-and-parallel-testing.md`, `updates-and-releases.md` |

## 4a. The latest round (2026-12-08/09 overnight optimization)

Three areas ran in parallel (core ce1d377, features 5b6b71d, shell 77e541a merged), then `OnboardingDemoRecorder` moved into the test Harness (6c7f21d, −381 app lines) and a one-line Extensions test fix (ba45a54). App code net about −1,660 lines; no default, id, key, schema or stored format changed. Measured wins: 100 restored favicons 39.6 → 11–14 ms main thread; 40-row Space switch 38.7 → ~16.8 ms; draws per tab switch 17 → 5; 100-tab launch delta ~47 → ~37 ms; notification shim per web view 104 → 1.8 µs. Unreachable per-profile filter-shard code removed (shards compile once). Not fixed: AppKit redraws every moved sidebar row (#1022). Details: `docs/features/overnight-perf-*.md`, architecture section 34, lessons #1000–#1052. Full suite: 878 tests, 788 pass, 90 opt-in skips, 0 fail. Cross-browser benchmark (`tools/bench/bench.py`, 4 runs, 1 warm-up dropped, raw runs in `docs/features/m17-bench-results/2026-12-09-overnight-runs.jsonl`): no regression against the build before the round; new vs before: cold start 521 → 512 ms, memory 10 / 30 / 60 / 100 tabs 642 → 632, 739 → 727, 542 → 534, 715 → 708 MB, idle CPU 6.0–6.2 % both, wakeups 236 → 238/s at 30 tabs (within noise), JS + DOM 48 ms both. Against Safari / Chrome / Zen: cold start 512 vs 1,710 / 522 / 1,139 ms; 100 tabs 708 vs 6,623 / 3,265 / 14,863 MB; idle CPU at 100 tabs 6.1 vs 26.1 / 6.7 / 55.5 %; wakeups at 100 tabs 233 vs 1,350 / 260 / 455/s; Chrome still idles lower at 10–30 tabs (5.2–5.6 vs 6.1–6.2 %). browserbench at 60 Hz (raw runs `docs/features/m17-bench-results/2026-12-09-overnight-browserbench-runs.jsonl`; Safari's extensions now off in Private Browsing, so its number is clean): Speedometer 3.1 Aere 48.9, Safari 56.4, Chrome 56.5, Zen 46.6; MotionMark 1.3.2 Aere 9,621 (2 valid runs of 3), Safari 11,281, Zen 2,309, Chrome n/a (Multiply at the tile cap, Design degenerate, every run); like-for-like 5-test mean Aere 16,922, Safari 21,451, Chrome 19,440, Zen 3,201 (Aere's gap is Leaves: 2,038 vs Safari 6,857). An interleaved A/B of the build before the round and the new one (Aere only, 2 × Speedometer ×3 + MotionMark ×1) shows no change: Speedometer 48.6–48.7 vs 48.5–48.6, MotionMark 9,342 vs 9,617. **Resolved 2026-12-09:** the ~15 % Speedometer loss came from the ad-block merge (b07ecdf), specifically the filter lists' generic hiding rules (bisect and per-part measurements in `docs/features/m17-performance.md`, "2026-12-09: the Speedometer drop"; lessons #1070–#1074). Generic hiding is now a card switch, off by default (owner's decision 2026-12-09). Measured: Speedometer 47.7 → 52.3, MotionMark 11,765 (Leaves 2,039 → 7,041). Also merged 2026-12-09: the dead-code follow-up (−364 app lines, lessons #1060–#1062) and `orch/miniplayer` (Auto-PiP follows a page's own picture in picture until it reports leaving, #979–#981; `docs/features/pip-zen-2026-12-08.md`). Full suite before the PiP merge 878 (788 pass, 90 opt-in skips, 0 fail); MediaE2ETests after it 52 / 52.

## 4y. Open-source prep (2026-12-09)

Published: public repo `sskarz/aere-browser` (squashed history; the local `public` branch pushes to remote `aere`), prerelease `v1.0.0-beta.1` with `Aere-Browser-1.0.0-579.dmg` (Apple Development-signed, not notarized; notes explain Open Anyway). Release builds come from `public` only.

GPLv3 chosen (SafariConverterLib is GPLv3 and linked in): `LICENSE`, `THIRD_PARTY_NOTICES.md` (Sparkle, PunycodeSwift, swift-psl licence texts; Public Suffix List MPL-2.0; filter lists downloaded at runtime), `TRADEMARKS.md`, `CONTRIBUTING.md` (DCO sign-off), `SECURITY.md`; the `.dmg` carries the licence and notices. The project guide moved to `docs/development.md` (the local agent-instructions file is git-ignored). README rewritten in the Scribble look with a drawn banner (`tools/make-readme-banner.py`), two hero stills and seven GIFs recorded by the opt-in `ReadmeMediaE2ETests` (`docs/features/readme-media.md`, lessons #1090–#1093).

## 4z. Owner's report 2026-12-09: miniplayer gestures, removing extensions, address pill

Miniplayer gesture mode (the hidden pointer is carried with the panel, so flicks and pinches keep working wherever it goes; a mouse move ends it), pinch after a two-finger touch, Minimize keeps playing / × pauses, bigger buttons; extensions removable from the toolbar icon's right-click (Manage / Disable / Remove… + confirm card), a two-press Remove in the card and Settings ▸ Browsing ▸ Manage Extensions…; the address pill keeps lock + Site Settings (Reader only on readable pages, Translate / AI when relevant), Add to Easel and Boost moved to the page and tab-row right-click menus. Follow-up: the store pages' "Add to Aere" button is drawn in Scribble and shows the install live (Adding… / Installed / Try Again). Details: `docs/features/miniplayer-extensions-pill-2026-12-09.md`, architecture section 35, lessons #1080–#1088. Full suite: 881 tests, 791 pass, 90 opt-in skips, 0 fail, 0 data stores left. Not verified on real hardware: trackpad gestures with a real pointer warp, WebKit's pause on presentation exit, real context menus.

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
- **Passkeys:** deferred to Release.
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
   - the Sparkle EdDSA key. **Never create that key without asking.** The updater stays off until `SUPublicEDKey` is set.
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
7. **Logo:** "Window" is in use; the owner is "not married to it". 11 concepts are kept in `brand/concepts/`.

### 7b. Engineering follow-ups (no decision needed, not started)

- **Harness:** test the 2026-12-07 browserbench fixes against real browsers (about 180 s Suits, Vision OCR on full-size shots). Record Zen's compositor from about:support (needs a real run).
- **Command Bar answers:** tune the confidence threshold against the real embedder.
- **Tidy Downloads:** check naming quality with the real model.
- **Tidy Titles and non-English:** check non-English titles in Tidy Titles and Tidy Tabs.
- **`Workspace.historyIndex`:** it builds itself on first touch. The ai area guarded the one caller it found, but a broader guard belongs in `Workspace.swift`.
- **Typed-text check:** a field inside a cross-origin frame can't be read, so its text can be lost when the tab sleeps. A page that fills its own fields by script counts as typed and never sleeps.
- **Not built from M16:** tidy downloads by content, a local MLX model (deferred).
- **Public repo (2026-12-09):** GPLv3 + notices, CONTRIBUTING / SECURITY / TRADEMARKS, README with GIFs, `docs/README.md` index are in. Still the owner's: making the GitHub repo public and pushing, a Developer ID + notarization for beta builds, Sparkle's signing key, the passkey entitlement request (`docs/roadmap.md`). Old commits still mention the local agent-instructions file by name (no co-author trailers anywhere); a squashed fresh history for the public repo is an open choice.

### 7c. Never verified on real hardware or real services (by design, the suite runs headless in a test host)

- **Input:** real trackpad feel (swipe, pinch, momentum) and the 8 pt strip with a real pointer.
- **On-screen rendering:** smoothness at 60 / 120 Hz, a real `NSDraggingSession`, real PiP windows, real menus.
- **Apple services:** Keychain, Touch ID, Notification Center delivery, the Translation framework download, real print and save panels, Full Disk Access grants, the default-browser call.
- **Network:** real feeds and TLS, real Chrome Web Store downloads, EasyList downloads (never done in development).
- **Release builds:** the stripped Release app under the suite; a real Sparkle update round trip.

## 8. Commands you will need

```bash
cd browser   # the repository root
tools/e2e.sh                                               # full suite, default slot (~16–20 min)
tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/AIExtrasE2ETests"   # one class in a parallel slot
xcodebuild build-for-testing -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" -derivedDataPath /tmp/aere-dd   # compile all targets, run nothing
tools/make-aere-browser-dmg.sh                             # Release .dmg → dist/ (refuses a dirty tree)
tools/ai-guard.sh                                          # must stay green (no server model anywhere)
python3 -I tools/bench/browserbench.py --self-test         # harness self-check (no browser opened)
```

**Opt-in suites:**
- `--real-sites`: public websites, read-only.
- `--real-ai`: Apple's on-device model, with invented text only.
- `--real-import`: the owner's real browser data, read-only copies, Dev build only.
- `TEST_RUNNER_AERE_PERF_LONG=1`: the 60 / 100-tab probes.

## 9. Where things live

| Kind | Path |
|---|---|
| App code | `Aere Browser/` (Design/, Engine/, Persistence/, BrowserShell/, Features/<feature>/) |
| E2E tests | `Aere BrowserE2ETests/` (Harness/, Features/<Feature>E2ETests[+Topic].swift, Suite/, Smoke/). Add tests to the feature's class, never a new Adversarial / QA class. |
| Benchmarks | `tools/bench/`: `bench.py`, `browserbench.py` + `bbtool.swift`, `display/` (60 / 120 Hz switch), `build-bench-app.sh`, `cleanup-bench-app.sh` |
| Results (not durable) | `/tmp/aere-bench-results/…`, `/tmp/aere-e2e-snapshots/`, `/tmp/aere-dd*/Logs/e2e/` |
| Release output | `dist/` (gitignored) |
