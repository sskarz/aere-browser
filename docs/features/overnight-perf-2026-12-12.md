# Overnight performance run, 2026-12-12

Branch `claude/project-thread-1kqrfm`: 16 performance commits (written in a Linux container without a Swift compiler)
on `main` at 8231af9, then compiled, tested and benchmarked on the Mac mini (Apple M4 Pro, macOS 27.2.1, Xcode 27.2)
overnight. "Aere before" = 8231af9, "Aere" = c20f3ec (the branch with the two fixes below).

## What each commit changed

| Commit | Area | Change |
|---|---|---|
| 216b47e | Page speed | Site-specific hiding rules (`if-domain` + `css-display-none`) go into their own 5,000-rule shards; a page gets only the shards whose sites its top-level address can match (`FilterListConverter.siteHidingDomains/siteHidingKeys`, `FilterListManager.skippedSiteHidingShards`, `WebContentServices`). Re-attached on a commit to another site; a cached placeholder plan attaches every shard until the background conversion gives it domains |
| 5f18c31 | Launch | A window opened for links starts loading the links' tabs before it is ordered in |
| 7caf514 | Launch / idle | The start page's SwiftUI hosting view is built the first time the card shows no tab |
| 2815c46 | Launch / memory | A sidebar row makes its loading mark the first time its tab loads |
| 0546e85 | Idle | The Aere mark stops its display link while it (or an ancestor) is hidden |
| 28e715d | Shell | No whole-sidebar layout on every window layout pass (`headerInset` only lays out on a change); no window layout per page-tools update |
| 16d078e | Shell | Address pill, tab rows and Reload button set text, tooltips and accessibility only when they change |
| 8e9311e | Memory | Texture-tile (64) and Space-icon (256) caches are capped (they only ever grew) |
| 305ee50 | Agents | Agent pane text views restyle and replace only the changed tail of a streamed answer |
| 8e2efd5 | Agents | A streaming code block is coloured and laid out from the old text's last line only |
| 66b5bb0 | Agents | A streamed answer and its activity row grow in place (no copy per chunk) |
| 7af0136 | Agents | `AgentAttentionCaption.singleLine(limit:)` folds only the head of a long text |
| 23cd7a8 | Agents | `AgentChatProcess` reuses one 64 KiB stdout buffer; whole lines are copied once at their own size |
| 0a725b3 | Agents | Agent page scripts are compacted on first use, not at launch |
| a93d6a8 | Agents | MCP and command-line answers (base64 screenshots, resources) are encoded on the connection's write queue |

## Compile and fixes

The branch compiled as written: app and E2E target, 0 errors, and no new warnings in any file it touches. Nothing was
reverted. Two regressions were found by the tests and fixed in **c20f3ec**:

- `BrowserShellE2ETests/testDownloadStartFliesIntoButtonAndTagFollowsItToDone` (the tag's tip at x −50, not at the
  button's 202): after 28e715d the root view no longer laid the sidebar out on every pass, and no later window layout
  came to re-place the download tag, which reads the Downloads button's frame from the sidebar's own layout. The root
  view now calls `sidebar.layoutSubtreeIfNeeded()` right before `layoutDownloadTag` (a no-op unless the sidebar is due).
- `PerfAndDeadCodeE2ETests/testShellQAParkedRowsEqualFreshRows`: with 2815c46 a parked row of a tab that has loaded
  holds one more (hidden) subview than a fresh row. The test now leaves hidden `AereBrowserMarkView`s out on both sides.

Tooling (**90f39ba**): `browserbench.py --no-ax` (opt-in: Aere, Chrome and Zen with Screen Recording alone, with no
window fit, no raise and OCR only; Safari refused) and `--max-quiet-wait N`. Both are off by default.

## Tests

`tools/e2e.sh --slot 8`, 17 classes (ContentBlocking, PerfAndDeadCode, Performance, AgentPane, AgentMonitor,
AgentBridge, AgentDriver, BrowserShell, SidebarCollapse, SpaceSwitch, SpaceIcons, PageRobustness, DesignSystem,
CrossFeature, PrivacySurfaces, DevMode, PageAI): **702 tests, 680 passed, 6 failed, 16 skipped.** Each failure was run
again alone on the branch and on 8231af9:

| Test | Branch | 8231af9 | Verdict |
|---|---|---|---|
| BrowserShell…DownloadStartFliesIntoButton… | failed twice | passed | regression, fixed (c20f3ec) |
| PerfAndDeadCode…ShellQAParkedRowsEqualFreshRows | failed | — | test expectation, fixed (c20f3ec) |
| AgentMonitor…CaretBlinksUnlessReduceMotion | failed | failed | pre-existing (known) |
| AgentPane…QAHostileFloods… | passed alone | failed | known flaky |
| BrowserShell…BackSwipe…DraggedSidebarWidth… | failed alone, then passed | failed | flaky / pre-existing |
| PerfAndDeadCode…ExtensionWindowsCreateRefusals… | passed alone | — | flaky under load |

After the fix: BrowserShell + SidebarCollapse + PerfAndDeadCode + SpaceSwitch gave **172 tests, 159 passed, 0 failed,
13 skipped.** The full E2E suite was not run (no time left).

## Cross-browser bench (`bench.py`, 100 tabs)

`tools/bench/bench.py --browsers aerebase,aere,safari,chrome --runs 4 --max-tabs 100`, with Release bench builds of
both commits (raw data: `m17-bench-results/2026-12-12-overnight-runs.jsonl`). **The run is incomplete:** the session
driving it ended during run 3's Chrome, so 11 of 16 records exist. With run 1 left out as the warm-up: Aere before 2
measured runs, Aere 2, Safari 2, Chrome 1. Zen isn't installed on this Mac. Each cell is the median, with min–max:

| Measure | Aere before | Aere | Safari | Chrome |
|---|---|---|---|---|
| Cold start to first paint | 660 ms (571–748) | 868 ms (816–919) | 2209 ms (2097–2321) | 4523 ms |
| Article load (median of 5 tabs) | 11 ms (10–12) | 10 ms (9–10) | 56 ms (55–56) | 20 ms |
| Memory, 10 tabs | 367 MB (367–368) | 379 MB (378–379) | 991 MB (963–1020) | 583 MB |
| Memory, 30 tabs | 416 MB (413–419) | 405 MB (402–409) | 2130 MB (2051–2209) | 1042 MB |
| Processes, 30 tabs | 16 | 16 | 49 | 36 |
| Idle CPU, 10 tabs | 1.7 % (1.6–1.8) | 1.9 % (1.9–1.9) | 2.5 % (2.5–2.5) | 3.8 % |
| Idle CPU, 30 tabs | 1.9 % (1.9–1.9) | 1.7 % (1.4–1.9) | 4.1 % (3.7–4.6) | 4.5 % |
| Idle energy, 10 tabs | 2.3 mW | -7.6 mW (-18.2–3.0) | -8.1 mW (-16.0–-0.2) | 3.4 mW |
| Idle energy, 30 tabs | 2.7 mW (2.6–2.8) | -6.1 mW (-15.0–2.8) | -14.6 mW (-17.1–-12.0) | 6.4 mW |
| Idle wakeups/s, 30 tabs | 178 (175–181) | 179 (179–180) | 326 (297–354) | 193 |
| Memory, 60 tabs | 401 MB (399–402) | 367 MB (346–388) | 3769 MB (3602–3937) | 1818 MB |
| Memory, 100 tabs | 439 MB (438–441) | 424 MB (418–430) | 5325 MB (4841–5809) | 2789 MB |
| Processes, 100 tabs | 16 | 16 | 120 | 107 |
| Idle CPU, 60 tabs | 0.3 % (0.2–0.4) | 0.2 % (0.1–0.2) | 4.7 % (4.4–5.1) | 2.2 % |
| Idle CPU, 100 tabs | 1.9 % (1.9–2.0) | 1.9 % (1.9–2.0) | 6.1 % (3.3–8.9) | 6.2 % |
| Idle energy, 100 tabs | 2.2 mW (2.2–2.3) | 2.9 mW (1.9–3.9) | -3.0 mW (-5.8–-0.2) | 7.6 mW |
| Idle wakeups/s, 100 tabs | 179 (174–184) | 188 (181–196) | 460 (348–573) | 228 |
| JS + DOM workload (lower is better) | 38 ms (37–38) | 36 ms | 36 ms (36–37) | 40 ms |

Idle energy for Aere and Safari came out negative in several windows. The counter is unreliable here, so trust CPU and
wakeups over mW.

**Reading.** Memory is flat to slightly lower after the branch (−11 MB at 30 tabs, −34 MB at 60, −15 MB at 100), and
idle CPU and wakeups are unchanged. Article load and the workload are within a millisecond. Cold start reads slower
after the branch (868 vs 660 ms), but that comes from 2 runs each, with spreads of 100–180 ms, on a machine that two
sibling sessions were building and testing on. It is not a result either way; the quiet re-run below settles it.

### Cold-start check: Aere only, quiet machine (2026-12-12 04:46–05:14 PST)

The cold-start gap above touches 5f18c31 and 7caf514, so it was checked again with the two Aere builds alone:
`bench.py --browsers aerebase,aere --runs 5 --max-tabs 30`, load average 2.7 at the start and 1.3 at the end, with no
builds or tests running (raw: `m17-bench-results/2026-12-12-overnight-ab-coldstart-runs.jsonl`). Run 1 was the warm-up
(before 1506 ms, after 824 ms). Runs 2–5: before 779, 521, 535, 632 ms; after 501, 528, 522, 536 ms.

| Measure | Aere before | Aere |
|---|---|---|
| Cold start to first paint | 584 ms (521–779) | 525 ms (501–536) |
| Article load (median of 5 tabs) | 10 ms (9–10) | 10 ms (9–10) |
| Memory, 10 tabs | 414 MB (411–426) | 412 MB (410–419) |
| Memory, 30 tabs | 413 MB (403–429) | 425 MB (401–454) |
| Processes, 30 tabs | 16 | 16 |
| Idle CPU, 10 tabs | 1.9 % (1.9–2.0) | 1.9 % (1.9–2.0) |
| Idle CPU, 30 tabs | 1.9 % (1.9–2.0) | 1.9 % (1.9–1.9) |
| Idle energy, 10 tabs | 1.7 mW (1.6–1.7) | 1.7 mW (1.7–1.8) |
| Idle energy, 30 tabs | 1.7 mW (1.6–1.7) | 1.7 mW (1.6–1.7) |
| Idle wakeups/s, 30 tabs | 233 (231–238) | 237 (234–240) |
| JS + DOM workload (lower is better) | 37 ms (36–38) | 36 ms (34–36) |

**The branch doesn't slow cold start.** First paint is 525 ms (501–536) after against 584 ms (521–779) before, and the
after build is the steadier of the two. The 868 ms in the loaded overnight run was noise. Memory, idle CPU,
wakeups and the workload are unchanged within run-to-run spread.

## Speedometer / MotionMark

**Not measured.** This terminal has Screen Recording but not Accessibility (`browserbench.py --check`), so the standard
session can't run. The `--no-ax` session (Aere before vs after, each with its own kept and compiled filter lists,
plus Chrome, 3 rounds, at 60 Hz) was prepared but never started, because bench.py didn't finish. The script is
`/tmp/aere-overnight-perf-tools/speedometer-noax.sh` on the Mac mini. The site-hiding shards (216b47e) are the change
expected to move Speedometer (the 2026-12-09 bisect put about 2.7 points on site-specific hiding), so that measurement
is still open.

## Caveats

- The machine was not quiet: the cleanup and security overnight sessions were building and running E2E tests at the
  same time (load average 9–22 during the tests and the first bench runs).
- Safari is the owner's Safari (its normal window), as in earlier rounds.
- The display stayed at its own mode (240 Hz). No 60 Hz session ran.
