# Performance and dead code (2026-12-06)

Owner's request: "performance and optimization improvements, getting rid of dead code". Base b76938f. Benchmark that
set the targets: `docs/features/m17-bench-results/2026-12-06-part1-runs.jsonl` (bench.py, 4 runs, run 1 warm-up;
"Aere before" = 7c23143, end of M17; "Aere" = b76938f).

## Outcome

- Full E2E suite on orch/app (2c37dd0, slot 1): 1412 tests, 1341 pass, 71 opt-in skips (68 before + the 3 long
  idle probes behind `TEST_RUNNER_AERE_PERF_LONG=1`), 0 failures, 0 WebKit data stores left.
- Performance: no regression since M17 (bench). With AI off (the default) the AI engine, availability watcher and
  power source are never built (−1.6 ms main-thread launch time, no Observation watcher / IOKit source) and page loads
  / the History card no longer build the history index. The idle growth with tab count is WebKit's hidden WebContent
  processes (pages shown once, then hidden), not app code; see below.
- Dead code: −29 Swift lines; the linker (single-file Release map) found nothing more. Release binary unchanged.
- Bench: `browserbench.py` round-1 failures (a)–(f) fixed, ~69 min default plan, `--self-test` / `--dry-run`;
  `bench.py` idle windows now carry a per-process-kind `breakdown`. Neither was run for real (the lead schedules runs).

## Performance

### What was measured and how

`Aere BrowserE2ETests/Suite/PerfAndDeadCodeE2ETests.swift` is an in-host version of bench.py's idle window: N tabs in
the bench's 2:1 article / dashboard mix (the dashboard has the bench's 250 ms + 1 s timers and 400-row table), settle 8-20 s,
then 15 s of `proc_pid_rusage` deltas over the test host AND every process responsible to it
(`responsibility_get_pid_responsible_for_pid`, as `tools/bench/procstat.c`), printed as `PERF-METRIC` lines with a per
process-kind split. Run: `tools/e2e.sh --slot 1 -only-testing:"Aere BrowserE2ETests/PerfAndDeadCodeE2ETests"`
(`TEST_RUNNER_AERE_PERF_LONG=1` added the 60 / 100 tab probes; since 2026-12-15 it runs the two 10-tab ones, `TEST_RUNNER_AERE_PERF_WINDOW=<s>` the window). Caveats: a
Debug host (not the stripped Release app), windows ordered back, the machine not quiet, so compare lines of one session
only. The wakeup column that matches Activity Monitor is `ri_interrupt_wkups` (`ri_pkg_idle_wkups` read ~0 here).

### Why the idle curve is 5.8 / 6.7 / 2.6 / 10.0 % (10 / 30 / 60 / 100 tabs)

It is the front tab, not the tab count. `tools/bench/bench.py` opens each step's tabs in the order article, article,
dashboard, ... and the new tab is selected. At 10 and 30 tabs the last tab opened is a dashboard, at 60 it is an article
(`opened % 3 == 2` picks `/app` only for the 59th tab's index 58 % 3 = 1 -> article), at 100 it is a dashboard again.
A visible dashboard (a text change every 250 ms) keeps WebContent + GPU + the app's layer-tree commits busy; a visible
article is idle. Chrome shows the same shape (5.0 / 5.4 / 1.9 / 6.5 %).

In-host confirmation (median of 2-3 runs, `PERF-METRIC` lines):

| tabs | front | CPU % (all processes) | interrupt wakeups/s | app / GPU / WebContent CPU % |
|---|---|---|---|---|
| 10 | article | 0.4 | 21 | 0.34 / 0 / 0.04 |
| 10 | dashboard | 5.6 | 156 | 1.34 / 2.3 / 1.9 |
| 30 | dashboard | 5.0-5.8 | 158 | 1.3-1.4 / 2.1-2.5 / 1.6-1.9 |
| 60 | article | 0.5 | 20 | 0.50 / 0 / 0.02 |
| 100 | article | 0.4 | 17 | 0.41 / 0 / 0.01 |
| 100 | dashboard | 6.3 | 151 | 1.57 / 2.8 / 1.95 |

So 90 hidden tabs (30 of them dashboards whose timers WebKit throttles) add about 1 point of CPU and no wakeups, and
the app process itself does not grow with the tab count (0.4 % static, 1.3-1.6 % while a dashboard commits layer trees
4 times a second). A `sample` of the host (30 tabs, dashboard in front) shows the app main thread running 6 samples of
9,891 in WebKit's `RemoteLayerTreeDrawingAreaProxy::commitLayerTree`; nothing of ours ran. Per commit WebKit's own
`DisplayLink` starts a `CVDisplayLink` thread (one thread per page that committed lately), which is where the app's ~110
wakeups/s come from. None of it is in our code; the remaining gap to Chrome at 100 tabs (10.0 vs 6.5 %) is the cost of
rendering one ticking page through WebKit's remote layer tree into the window server, not tab bookkeeping.

### Changes

- **AI off is zero work (H1).** `AereAppController.init` always built `AIService`, which built `AppleFoundationEngine`,
  read `SystemLanguageModel.default.availability` on the main thread, armed an Observation watcher
  (`availabilityUpdates`) and started `SystemAIPowerSource` (an IOKit run-loop source plus two notification observers),
  although `aere.ai.enabled` is off by default. `AIService` now takes factories and builds the engine, the power source
  and the watcher on first need (`activate()`): the master switch on (at init, or through the settings notification), a
  `modelAvailability` / `engine` / `power` read, or a request past the switch checks. `status` and `refusal` with the
  switch off touch nothing; Settings ▸ AI no longer asks the model while the switch is off. `AIService.make(for:lazily:)`
  is lazy outside tests and eager under the test host (tests script the fake at once). Files: `Features/AI/AIService.swift`,
  `Features/AI/AISettingsPage.swift` (operand order only). Measured in-host (`testEagerAIStartupCostThatLazyServiceRemoves`,
  real engine constructed, no request made): 1.0 ms for the first availability read + 0.6 ms watcher + power source = 1.6 ms of
  main-thread launch time and a permanent watcher plus run-loop source; so the launch gain is small, the idle gain is
  "nothing registered". Proven by `testAIServiceBuildsNothingUntilTheSwitchIsOn`, `testAIServiceBuildsOnDemandAndWhenAlreadyOn`,
  `testLaunchPathStaysLazyAndPageLoadsDoNotBuildTheHistoryIndex`.
- **The history index is not built by page loads with AI off (H2).** `Workspace.tabDidFinishNavigation` /
  `tabDidChangeTitle` touched the lazy `historyIndex` (creating a `HistoryVectorIndex`) on the first page load, only for
  `noteVisit` to return at once. They now check `AereSettings.shared.aiFeatureEnabled(.historySearch)` first;
  `Workspace.historyIndexIsBuilt` lets tests prove it. File: `Features/Workspace/Workspace.swift`.
- **Examined, nothing to cut.** Launch path (H6): archive expiry, Live Folder catch-up, `EaselImageStore` / `CaptureStore`
  (path joins only) run asynchronously or are trivial; the settings observer's `refreshRatePreferenceDidChange` already
  returns at once unless the one setting changed. Timers alive at idle: hibernation 60 s, archive 300 s, expiry 3 h, Live
  Folders 30 min: under 0.1 wakeups/s together. Space warming and prepared previews only act after a Space change.
- **120 Hz (`aere.rendering.matchDisplayRefreshRate`).** The host's display reports `maximumFramesPerSecond=120`. Setting
  on vs off, bench-like pages, 10 tabs: article 0.39 vs 0.37 % (0.43 / 0.41 in the second run), dashboard 5.68 vs 5.55 %
  (5.57 / 5.87). No difference: those pages never use requestAnimationFrame or animations, so the feature (which only
  changes the rate of animation frames) has nothing to do at idle. The 1.6-1.8x cost from M17 pass 2 applies to
  animating pages only. Default unchanged.

### Round 2: the growth with tab count (reproduced) and where it sits

Round 1's probe opened its tabs in the background, so they never entered the window. The bench opens every URL through the
external-link path, which selects the new tab: each page is shown for a moment and then hidden by the next. The probe
now does the same (`visitEach`, 0.6 s apart, 20 s settle, 45 s window via `TEST_RUNNER_AERE_PERF_WINDOW=45`, an extra window
90 s later) and splits the result per process kind (front WebContent from `_webProcessIdentifier`, hidden WebContent
summed, GPU, Networking, app). Medians-of-one run, Debug host:

| tabs | front | CPU % | wakeups/s | app | GPU | WebContent front | WebContent hidden (n) |
|---|---|---|---|---|---|---|---|
| 10 | dashboard | 4.6 | 140 | 1.17 | 1.85 | 1.37 | 0.24 (9) |
| 30 | dashboard | 3.3 | 136 | 0.75 | 1.18 | 0.58 | 0.76 (29) |
| 30, never shown | dashboard | 4.3 | 111 | 1.07 | 1.83 | 1.35 | 0.00 (29) |
| 60 | article | 2.9 / 2.3 (90 s later) | 168 / 156 | 0.62 | 0.69 | 0 | 1.59 / 1.24 (59) |
| 100 | article | 4.1 / 5.3 | 247 / 225 | 0.72 | 0.87 | 0 | 2.55 / 3.58 (99) |
| 100 | dashboard | 9.0 / 9.9 | 334 / 315 | 1.74 | 3.10 | 1.81 | 2.34 / 3.24 (99) |

This matches the bench (60 tabs article 2.6 %, 100 tabs dashboard 10.0 %). The growth is the hidden WebContent
processes of pages that were shown once: about 0.03 % CPU and 1.6 wakeups/s each, whatever the front page is, and the
GPU process grows a little with them. Pages never shown cost nothing.

Findings about those hidden processes:
- Their JS timers are not the cause: hidden dashboards tick 0.05 times/s (`testHiddenDashboardTimerRate`, unthrottled 4/s),
  the same for pages shown once and never shown, and the same for 40 s more hidden time. The timer back-off works.
- `sample` of the two busiest hidden WebContent processes (12 s each, 60 tabs): 0 non-wait samples. The CPU is
  short bursts spread over all processes (~1.5 ms/s each, 2-3 wakeups/s each), not a loop in one page. Per-process housekeeping
  in WebKit's WebContent process (not in the app: the app row does not grow with tabs) that a Debug host with ad-hoc
  signing may not suspend (WebKit logs "Failed to acquire RBS assertion ... entitlement" for the WebContent processes).
- Nothing in the app process scales with tab count (0.6-0.9 % at 60-100 tabs with an article in front).
So what is left is WebKit's per-process cost of keeping 100 rendered WebContent processes alive; Safari and Chrome share
processes between tabs (Chrome per site; Safari per page group with suspension), Aere gets one process per web view.
A repeat of the 60-tab run with 100 s windows (20 s settle, then a second window 90 s later): window 0 2.84 % CPU / 149 wakeups/s (hidden WebContent 1.84 % / 87 w/s), window 1 1.73 % / 41 w/s (hidden 1.05 % / 18 w/s): the hidden cost decays over the first minutes (timer back-off and WebKit housekeeping), so a bench that measures 20 s after the last tab load sees the early, higher figure; the 45 s windows of run 1 showed no decay at 100 tabs (2.55 -> 3.58 %) because the 100-tab load itself took over a minute.\nNot measured: whether the signed Release app suspends hidden processes (the bench says its hidden cost is similar).

`tools/bench/bench.py` idle windows now carry `breakdown` (app, contentBusiest, contentOthers, gpu, networking, other; count,
CPU %, idle and interrupt wakeups, energy) and `summarize.py` prints it. `idleWakeupsPerSec` keeps meaning
`ri_pkg_idle_wkups`; new `interruptWakeupsPerSec` was already there and summarize.py already adds the two.

### QA of the lazy AI service and the history-index gate

Tests in `PerfAndDeadCodeE2ETests` (QA section), all through the real `AIService` / `Workspace` / web views with the fake
engine; a relaunched session can be made lazy like the real app with `AIService.lazyOverride = true` (reset in `tearDown`):

- `testRapidToggleBuildsOnceAndStatusIsRightEachTime`: 60 on/off flips; engine and power source built once, power started once, `status` and `refusal` right every time.
- `testShutDownBeforeActivationLeavesNothingRunning` / `testShutDownAfterActivationStopsPowerAndWatcher`: shutdown before activation builds nothing and a later switch change does nothing; after activation the power source is stopped once and the availability watcher is cancelled.
- `testRequestsWhileOffAreRefusedWithoutBuilding`: `respond` and `stream` for every `AIFeature` fail with `.turnedOff` and build nothing; incognito still refuses first; `.featureOff` and a normal answer once on.
- `testTurningAIOnWithAWindowOpenMakesFeaturesUsable`: a lazy relaunched session with a window and the Settings AI page open; off: status "turnedOff", button hidden, service not built (also after loading a page); on: each fake availability state shows the right status code, button visibility and refusal, a request answers, and turning it off again hides the button.
- `testTidyTabsOnLazySessionAndHistorySearchOff`: Tidy Tabs refused `unavailable.turnedOff` without building the model; works once AI is on with history search off (it builds the index only to borrow its embedder).
- `testHistorySearchTurnedOnLaterAndOffAgain`: pages visited with AI off build no index; after switching history search on the next visit builds it and the earlier pages arrive through the backfill; a title change is indexed; a dwell wait starts; switched off again nothing new is indexed and no dwell starts; incognito never has an index.

Problem found and fixed (AIService.swift): after `shutDown()` any later read of `status`, `engine` or `power` still ran `activate()`,
which started the power source (IOKit run-loop source) and the availability watcher with nobody left to stop them. `shutDown()` now sets
`isShutDown`; `activate()` then builds the engine only (callers need a non-optional one) and starts neither.
Not changed, needs another file: `BrowserWindowController.showHistory` evaluates `workspace.historyIndex != nil` before
`aiFeatureEnabled(.historySearch)`, so opening the History card with AI off builds the (idle, timer-free) index; reorder the two
conditions there. `engineAvailability` starts as `.unavailable(.turnedOff)` before activation; every reader goes through `status`,
`modelAvailability` or `refusal`, which activate first, so nobody sees the placeholder.

Bench breakdown review (`tools/bench/bench.py`, `summarize.py`, static plus synthetic data): fixed a reused pid (another name, or
counters lower than in the first sample) giving a negative delta; it now counts from 0. A process that exits inside the window drops out
of the second sample, so the breakdown (and the old total) undercounts its CPU; new processes count from 0. Classification:
Aere / Safari `com.apple.WebKit.WebContent|GPU|Networking`, Chrome `Google Chrome Helper (Renderer|GPU)`, Zen `plugin-container`
(its GPU, socket and utility processes use that same name, so they land in "content"; Chrome's network service is a plain
`Google Chrome Helper` and lands in "other"). `summarize.py` leaves old runs (no `breakdown`) untouched and prints the new table only
when a row has one; `2026-12-06-part2-browserbench-failed-runs.jsonl` (browserbench rows, no `run` key) never worked with it.

### Not measured

The Release app on a quiet machine with a real compositor (the 100-tab 10.0 % vs 6.3 % in-host difference is the Release
vs Debug host, window visibility and a busier bench machine); real ProMotion animation pages; real Apple Intelligence on
(only the construction cost of the real engine was measured).

## Dead code

(Dead-code stream, branch orch/app-deadcode, base 6c327cb. Method: a token scan of `Aere Browser/` for declarations whose name appears once in the app and never in the tests, then a manual check of each hit; every removal compiled with `build-for-testing` for all three targets.)

Removed (all unreferenced anywhere in the app, tests and tools):
- `AITokenBudget.legacyContextSize`, `AIAvailability.isAvailable`, `AITask.promptVersion` (a cache-key idea that was never wired up), `AskCommands.isWorking`.
- `AddressSuggestionRowView` typealias (the password one is used by tests and stays).
- `ExtensionManager.toolbarIcon(for:inPrivate:)`: the toolbar uses `toolbarEntry`; it is not a `WKWebExtension` requirement.
- `LibraryViews` `shownPreview`, `NoteTextView` local `nextState` (computed, never read), `SidebarView.finishRowBlend`, `ClosedItemsStack.hasEntries(profileID:)`.
- Two compiler warnings that were dead code: an unused `let root` binding in `SpaceSlideController.setProgress` (now a nil check) and a no-op `as? NSView` downcast in `SidebarView`.
- Comments that described the removed compact mode (FloatingSidebar, BrowserWindow, SidebarLayoutCommands, SidebarView x2, BrowserWindowController, SidebarResize) now say "collapsed sidebar". The legacy-key migration (`legacyCompactModeKey`, `legacyCompactModeWasOn`) is untouched.

Looked at and kept:
- `AereBrowserMarkGeometry.ditherCell / linePath / squareBox`: `tools/make-aere-browser-icon.swift` uses them (the file is compiled into the icon generator).
- `AddressResolver.isScheme` is used (the scan missed the call); `AereMotion.Timing` aliases (`sidebarAnimationSeconds`, `slideSeconds`, `blendPaintGrace`, `settleBase`, ...) are asserted by `MotionTokensSmokeE2ETests` and the demo video tests, so they stay.
- Delegate / protocol / `@objc` methods, `makeCoordinator`, C enum constants: false positives of the scan.
- Test-only members (`TESTONLY` in the scan) are test seams and stay.
- Duplicate function bodies: only four pairs of 4-11 line functions are byte-identical (`setStatus`, `updateCloseVisibility`, `runCaptureScript`/`runMarkScript`, `itemID`/`draggedItemID`); each differs in the types it touches, so no shared helper was made.

Pass 2 removed `BrowserRootView.finalContainerFrame` (private, unreferenced) and reworded the header comment of `BrowserRootView.swift` that mentioned Zen's compact mode.

Pass 2: finding dead code with the linker (reusable method).
1. Build Release with **`SWIFT_COMPILATION_MODE=singlefile`** and a link map: `xcodebuild -configuration Release -destination "generic/platform=macOS" -derivedDataPath /tmp/aere-dd-app-dc AERE_FLAVOR=dev CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES SWIFT_COMPILATION_MODE=singlefile LD_GENERATE_MAP_FILE=YES LD_MAP_FILE_PATH=<dir>/link-map.txt build`. The default whole-module build is useless for this: the compiler already deletes unreferenced internal functions, so the map's `# Dead Stripped Symbols:` section holds only compiler noise (7k symbols, none a real member). In single-file mode internal members keep external linkage, so `DEAD_CODE_STRIPPING` has to find them.
2. Read the `<<dead>>` lines of that section (about 69k, 27k Swift symbols), keep `_$s` symbols of the app's own `.o` files, demangle with `xcrun swift-demangle --simplified`, drop witnesses, metadata, thunks, outlined copies and `__derived_*` equality.
3. Reduce to `Type.member`, then drop every name that a test or `tools/` file mentions (test hooks are live in Debug) and every override / delegate method. About 1,400 members remain.
4. This list is still dominated by false positives: with `-O` the optimizer inlines small members and constants into their callers, so the original symbol is "dead" although the code is used (all `max*` / `*Delay` / `*Seconds` statics, `SpaceSwipeModel` thresholds, `TidyPrompt` strings, ...). Triage by token count: a name that appears once in the app and never in tests is dead; a name whose every other reference sits inside another dead member is a chain (checked with a script that finds the enclosing member of each reference).
Result: no call chain or whole type turned up. The 30 members with a second reference were all live (constants read once, members called from live code); enum cases declared once and never used: none. The one-reference scan of pass 1 had already found everything the linker could prove, so the code base has very little dead code left.

Size: Swift lines in `Aere Browser/` 68,267 -> 68,243. Release binary (universal, `AERE_FLAVOR=dev`, unsigned) 18,519,648 -> 18,519,648 bytes: unchanged, because `DEAD_CODE_STRIPPING` already dropped these unreferenced members from the Release build, so the cleanup is about the source, not the binary.

Tests: 13 E2E classes over the touched features (Library x2, Notes x2, Addresses x2, Ask page, Web extensions, extension events, interactive Space swipe, Space wrap and push, sidebar layout, Easel sidebar): 129 passed, 0 failed, 0 data stores left.

## Benchmark harness (browserbench.py)

Round 1 of the real run (2026-12-06, 1 h 46 min) failed in six ways; each root cause, fix and check is below. Files: `tools/bench/browserbench.py`, `tools/bench/bbtool.swift`, `tools/bench/cleanup-bench-app.sh`. Nothing was run against real browsers for the fixes; `browserbench.py --self-test` (parsers, sanity checks, plan, Aere path matcher, viewport fit against a fake browser) and `--dry-run` (plan + estimate) launch nothing.

| | Root cause (evidence) | Fix | Checked by |
|---|---|---|---|
| (a) Aere "browser did not start", three bench apps left running | `/tmp` is a symlink to `/private/tmp`; `ps -o comm` shows LaunchServices' REAL path (`/private/tmp/aere-bench-apps/now/...`) but the harness compared against the path as typed (`/tmp/...`), so the pid was never found. `wait_new_pid` raised before `started.append`, so nothing was killed (3 launches, 3 strays). | Matcher compares `realpath`s (`Session.aere_match`); `aere_app` is realpath'd at start; `wait_new_pid` terminates every new matching pid before raising; the session `finally` sweeps bench-app pids not running at session start; a browser that did not start skips its other benchmarks that round. `cleanup-bench-app.sh` also refuses on the `--skip-onboarding` command line (its old pattern missed `aere-bench-apps`). | self-test with an app under a symlinked folder; grep of both patterns on sample command lines |
| (b) JetStream timed out after 1500 s on Safari, Chrome, Zen | JetStream 3.0 has no `startAutomatically` parameter; its driver starts itself only with `?startDelay=<ms>` (after prefetching), else waits on "Start Test". The page sat idle: Safari / Chrome never reached the busy-CPU gate (no `axReadBeforeDone` in their records, 293 / 294 polls), Zen's gate fired but its accessibility tree was empty (152 failed reads). | URL `?startDelay=2000`. Fail fast: CPU busy < 20 s after 150 s = "did not start" with a screenshot. Completion = CPU busy >= 120 s then idle, then the score from the page's accessibility text; `bbtool axtext` now sets `AXManualAccessibility` (Chrome) / `AXEnhancedUserInterface` (Zen) first, and after 2 empty reads falls back to OCR of "Score". Caps: JetStream 900 s, Speedometer 300 s, a MotionMark test 120 s. | Source of the driver read (startDelay / Start Test / `#result-summary.done`); parsers on synthetic text. The real completion signal is only confirmable on a run. |
| (c) Zen MotionMark window 1200x800 | Zen opens a page handed in by `open -a Zen <url>` in a "Little Zen" window (title ends "— Little Zen", screenshot shows "Opened in Little Zen"); its size is the `zen-little-window` xulstore entry (default 1200x800), not `main-window`. Each MotionMark test opened a new Little window. | xulstore gets `zen-little-window` width/height; the viewport fit (d) resizes every window; if a browser refuses, the error names the sizes. | self-test fit against a fake browser that refuses to grow |
| (d) Safari viewport 1160x894 vs 1400x9xx | Same window frame, different chrome: the owner's Safari shows its tab sidebar (and 406 tabs); Chrome a tab strip; Zen no toolbar. | Common PAGE size `--viewport 1160,850` (the narrowest, Safari with its sidebar): the waiting page reports `innerWidth/Height` every 0.5 s, the window is resized by the difference (accessibility, window only) up to 6 times; a run whose beacon viewport differs by > 2 px is an error. Recorded in `viewport` / `windowFrames`. | self-test (Safari-like, Chrome-like offsets) |
| (e) Zen Speedometer 468.0 | Vision read the score as `46,8` (comma); `number()` stripped commas as thousands separators. Verified on `shots/r1-zen-speedometer.png`: first read `46,8`, enlarged crop read `46.8`. | `speed_number`: one decimal, comma or point; a number without a decimal is refused. A second independent read (`bbtool ocrcrop`, 2x enlargement of the number's box) must agree within 0.05; 4 disagreements = error. Plausible range 3-300 (`check_plausible`, also applied by `--summarize`, which now drops old 468.0). MotionMark needs a 2-decimal score; a test below 10 (Chrome Multiply showed 1.00 at 0% ramp) is run once more and flagged `suspect` if it stays. | all four saved Speedometer shots re-read with the new code: 59.8 / 41.7 / 46.8 / 40.7 |
| (f) Time | 1 h 46 min: JetStream 3 x 25 min timeouts, 51 s per MotionMark test (waited for the 45 s fallback) | Defaults below; MotionMark polls from 30 s on and ends when the score is on screen. | `--dry-run` estimate |

### Defaults and estimate (round 1; superseded by the rerun fixes below)

`--plan speedometer:1,jetstream:1,motionmark:1`, MotionMark at 120 fps only for `--mm120 aere,chrome` (and only if the page rAF measured >= 100 Hz), settle 8 s (MotionMark tests 2 s), cooldown 6 s, poll 3 s, `--budget-min 100` (no new run starts after it). Estimate (`--dry-run`): Speedometer 4 runs ~7 min, JetStream 4 runs ~30 min (assumed 7 min each: JetStream 3's real duration is not known yet), MotionMark 6 passes ~33 min, total about 69 min. `--rounds N` or `--plan speedometer:3,...` adds rounds; `--benchmarks` trims.

### QA pass over the harness

Found by review and fixed (all checked by `--self-test`, now 100+ pure checks; nothing was run against browsers):

- **Strays were not filtered by profile.** After a failed start `wait_new_pid` stopped every new process matching the executable, so an owner's own Chrome / Zen opened meanwhile could be killed. The stray list now uses the same filter as the search (`Session.new_matching`: new pid AND executable AND the needle: our profile path for Chrome / Zen, `--skip-onboarding` for the bench app). The final bench-app sweep uses the same filter; `quit` signals only pids in `self.started`.
- **Safari ownership is decided per launch**, not at session start: a Safari running when a run starts is the owner's (even if opened after the session began), is never quit or signalled, and its window is closed only if no other window of that app has the same frame (the close is by frame, +-3 pt).
- **A browser launched but never returned by `go`** (no window, no beacon, viewport refused) was left running until the session ended; `run_one` now quits every pid started during the run.
- **Cleanup robustness:** `aere_before` is captured before anything starts and the sweep only runs when it was captured; each `finally` step is isolated, so one failure or a second Ctrl-C cannot skip releasing `QUIET`.
- **Parsers:** `number()` treated "46,8" as 468 (JetStream OCR fallback) and accepted "nan"; a comma followed by three digits is now a thousands separator, a lone comma is a decimal comma, anything else is refused. MotionMark's "1,234.56 @ 60 fps" read as 234.56. A Speedometer "46.8 ± 1.2" on one line is read as 46.8. An empty OCR line no longer matches the confidence prefix test.
- **Arguments:** `--plan jetstrem:1` silently scheduled nothing, `--plan speedometer:x` was a traceback; unknown / repeated browsers, benchmarks, `--budget-min <= 0`, bad `--frame` / `--viewport` / `--mm120` are one-line errors before anything starts.
- **Summary:** a cell whose values were all dropped as implausible says so ("1 implausible dropped"); a MotionMark test below 10 is marked "did not ramp?"; a missing rAF reads "?".

Only a real run confirms: JetStream's duration and that `startDelay` starts it in all four browsers; that the accessibility read (with the new `AXManualAccessibility` / `AXEnhancedUserInterface` request) returns JetStream's summary, else the OCR fallback finds it on screen; that Zen's Little window takes the xulstore size and every window reaches the 1160x850 page (Safari with a different sidebar state, Little Zen's minimum size); the Aere start (the app under `/tmp/aere-bench-apps` found by real path); that the retry of a failed MotionMark ramp helps; the 120 fps Aere pass. Safari is still the owner's own profile with 406 tabs and its sidebar open: its numbers carry that load.

### Fixes for a fair rerun (2026-12-07)

Two independent reviews of the 2026-12-06 run (`/tmp/aere-bench-results/2026-12-06-browserbench/`, log `browserbench-2.log`) found nine problems. Files: `tools/bench/browserbench.py`, `tools/bench/bbtool.swift`. Nothing was run against a browser; `--self-test` (now also run_one end to end against fakes, and OCR of the saved Aere 120 fps Multiply screenshot with a freshly compiled `bbtool`) and `--dry-run` launch nothing.

| | Root cause (evidence) | Fix |
|---|---|---|
| 1. MotionMark Multiply "1.00" (Aere, Chrome at 60 fps) and Chrome's 120 fps Design 45.00 | The harness forced `frame-rate=60&system-frame-rate=60` on pages whose rAF was 120 Hz. Multiply then saturates at its tile cap and MotionMark prints its floor: score 1.00, raw complexity "1.00 ± …", CI "1.00 - 1.00". Chrome's Design 45.00 had CI 1.00 - 210.34 (-97.78 % / +367.43 %) and raw complexity 1.00. The official runner sets both parameters from `determineFrameRate` (the measured rAF). | The bb-go page measures rAF and replaces a `__FPS__` placeholder in the test URL with the rate rounded to 60 or 120 (`fpsTarget`), for both parameters; the result label is "MotionMark 1.3.2 (<target> fps)". The separate forced 120 fps pass (`--mm120`) is gone; `--mm-fps 60\|120` forces a rate for diagnostics only. Gate per test (`mm_test_entry`): FAILED when score < 10, raw complexity 1.00, CI lower bound <= 1, CI width > 100 % of the score, or the page ran at another rate than its target; never retried, never in a mean. A run's 8-test geometric mean exists only when all 8 are valid (else `scoreNote` "n/a (k valid)", verdict PARTIAL). The summary adds per pass a like-for-like geometric mean over the tests valid in every run of every browser of that pass. |
| 2. Aere's finished 120 fps Multiply "timed out" | Vision returned "@ 120fps" at y 368 and "3880.05" at y 369; `bbtool ocr` sorted by (y, x), so the joined text read "@ 120fps … 3880.05" and the parser (needs "number @ fps") never matched. | `bbtool ocr` groups lines into rows (a line joins the row whose seed line it overlaps vertically by >= half the smaller height), rows top to bottom, each row by x, and adds a `row` index. The parser does the same grouping (`ocr_rows`) and, failing that, pairs a bare score with an "@ N fps" box at the same height in any order. The results-table row is parsed too (`parse_motionmark_detail`: score, CI, time and raw complexity; OCR reads ± as +, ‡ or ÷ and merges cells). Any timeout saves `<tag>-timeout.png` and the last 40 OCR lines (`timeoutShot`, `timeoutOcr`). Self-test: the exact round-1 boxes, reversed order, and the saved PNG. |
| 3. Speedometer ± missing for Aere and Safari | The grey "± 5.3" under the score is often not in the full-window OCR. | Two more reads of the strip between the score and "Details" (2x; plain and with grey levels stretched / inverted, `bbtool ocrcrop … contrast`); the button's bright border must stay out of the crop (with it, both reads failed). The value two of three reads agree on is kept (`pick_agreed`); else the accessibility text after the run. On the four saved shots: 5.3 / 2.2 / 4.5 / 3.7 (Aere / Safari / Chrome / Zen), each from two agreeing reads. |
| 4. Budget ran out before Speedometer's extra rounds | Rounds were round-major: JetStream (3 x 15 min timeouts) ran in round 1. | Default `--benchmarks speedometer,motionmark`, `--plan speedometer:5,motionmark:3`; `schedule()` runs every round of the cheapest benchmark (by `estMin`) before the next benchmark, order rotated each round. `--budget-min` defaults to the estimate + 30 %. MotionMark `estMin` 7.5. A benchmark selected but not named in `--plan` gets 1 round. |
| 5. Safari fairness | The owner's normal Safari has Bitwarden and pinned Gmail / X / GitHub tabs. | Private window through accessibility only (no Apple Events: the terminal has Accessibility and Screen Recording, not Automation): `open -a Safari` with no URL, 60 s settle (`--safari-settle`) when we started it, `bbtool newprivate` presses File ▸ New Private Window (title, else ⇧⌘N) and returns the new AX window and the chrome strings that say "Private"; the normal windows that appeared at OUR launch are closed (never when Safari was already running); `bbtool seturl` sets the address field (identifier `WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD`, else the first text field outside the web area) and sends AXConfirm, then after 6 s without the page one Return key event posted to Safari's pid. Each further MotionMark test: raise our window, File ▸ New Tab, `seturl`. The chrome is read again after the run (`chromeinfo`, web areas never entered). Recorded: `safariMode`, `safariWindow`, `privateCheck` (menu item, markers at open / after run), `normalWindowsClosed`, `addressConfirm`. No "Private" marker = INVALID; `--safari-private-check menu` accepts the menu press + new window; `--safari-normal` is the old normal-window path. `--probe-safari-private` (about a minute, opens Safari) shows whether it works before a session. |
| 6. Refresh rate | 120 Hz pages vs Safari's 60. | `--expect-fps N`: a page whose measured rAF is more than 3 Hz from N makes the run INVALID (`refreshTarget` recorded); the rerun passes `--expect-fps 60` with the display at 60 Hz. |
| 7. Zen in "Little Zen", MotionMark 2-20x lower | Zen opens every URL from another app in a Little Zen window. The route is not a pref: `ZenSpaceRoutingManager` keeps `defaultRouteExternal` (default `"little-window"`) in `<profile>/zen-space-routing.jsonlz4`. | Zen starts with no URL; `user.js` sets `browser.startup.page = 1` and `browser.startup.homepage` = the bb-go page, so it loads in the main window; the profile gets `zen-space-routing.jsonlz4` with `defaultRouteExternal: "most-recent-space"` (a literals-only mozLz4 block, round-tripped in the self-test), so MotionMark's `-new-tab` pages open in the main window too; xulstore keeps only `main-window`. If the home page does not show within 25 s the URL is handed in (`zenHomepageFallback`). Any page whose window title says "Little Zen" sets `zenMainWindow=false` = INVALID. |
| 8. JetStream (its own later session) | The idle-after-busy rule was the only completion signal; timeouts kept nothing. | OCR every `--jetstream-ocr-every` 30 s: "Running..." = running, "Test Again" or the score summary = done (then accessibility, else OCR); per-poll `cpuTrace`, `busyS`; a timeout or "did not start" saves a screenshot and the last OCR lines. `--jetstream-diagnostic --browsers <one>`: 30 min cap, a screenshot every 60 s (`diagnostic` list with status and busy seconds), no fail-fast. The comment that called `startAutomatically` a Speedometer-only parameter was wrong: it is a JetStream 3.0 parameter too (the URL still uses only `startDelay=2000`). |
| 9. Records | | Every line: `refreshTarget`, `rafFps` / `rafFpsPages`, `fpsTarget` / `fpsTargets` (MotionMark), `safariWindow` + `privateCheck` (Safari), `zenMainWindow` (Zen), `validity` = {verdict: valid / partial / invalid, reasons}. `--summarize` re-assesses every row (older rows get the score gate and "note:" lines); `--summarize DIR --reocr` re-reads older MotionMark screenshots for CI / raw complexity (bbtool compiled into a temp folder; the results folder is not written); `--summary-out FILE`. |

Re-summary of the 2026-12-06 run with these gates (copy of the folder, `--reocr`, 40 of 40 test rows read): Aere and Chrome Multiply 1.00 FAILED (score < 10, raw complexity 1.00, CI lower bound 1.00), Chrome 120 fps Design 45.00 FAILED (raw complexity 1.00, CI 1.00 - 210.34 = 465 % of the score), and also Safari Leaves 3328.97 FAILED (CI 481.04 - 6629.13 = 185 %). 8-test means: Aere / Safari / Chrome n/a (7 valid), Zen 2,327.42 (but in Little Zen); like-for-like over the 6 tests valid everywhere at 60 fps: Aere 13,932, Safari 13,385, Chrome 10,753, Zen 2,216. Speedometer is unchanged (58.3 / 42.1 / 59.6 / 47.0, one run each).

Rerun (display at 60 Hz): `tools/bench/browserbench.py --aere-app <bench app> --expect-fps 60 --out <dir>`; `--dry-run` estimate 140 min (Speedometer 20 runs ~41 min, MotionMark 12 runs ~99 min), budget 182 min.

Only a real run confirms: that Safari's private window chrome exposes a string containing "Private" to accessibility (unknown; `--probe-safari-private` answers it in a minute, `--safari-private-check menu` or `--safari-normal` otherwise), that AXConfirm (or the posted Return) loads the address, whether closing the launch windows asks for confirmation (recorded as `normalWindowsClosed`), and that closing them does not cost the owner tabs in a restored session (pinned tabs are per Safari, not per window); that Zen honours the startup home page and the routing file; JetStream's page texts ("Running...", "Test Again") as OCR reads them.

### Rerun results (2026-12-07, display at 60 Hz, verified)

Run `/tmp/aere-bench-results/2026-12-07-browserbench` (00:34–02:32, `bbbcfed`, bench app built from `7a7e31a`). `--probe-safari-private` first: the private window's title reads "…, Private Browsing" (verified); Safari here opens a plain new window at launch (no `AlwaysRestoreSessionAtLaunch`), so closing it costs no tabs. Display set with CoreGraphics `CGConfigureDisplayWithDisplayMode(…, .forSession)` (60 Hz mode 55, 120 Hz mode 54) and confirmed with a CVDisplayLink count (60.0 / 120.0 per second) before and after. Two read-only checkers: every one of 120 screenshots matches `runs.jsonl` (18 Speedometer runs, 64 MotionMark test rows); summary medians recomputed; MotionMark means are geometric, as MotionMark's own score.

| | Aere | Safari (private, owner's extensions on) | Chrome | Zen |
|---|---|---|---|---|
| Speedometer 3.1, all 5 runs as on screen | **57.2** (57.1–57.4) | 46.3 (46.2–46.5) | 56.9 (56.7–57.1) | 47.1 (46.8–47.2) |
| MotionMark 1.3.2 @ 60, 8-test geomean | 11,498 (n=2) | 11,191 (n=2) | n/a: Design fails at complexity 1 | 2,333 (n=3) |
| MotionMark, 6 tests without Multiply / Design, per run | 18,057 / 18,801 | 18,598 / 18,014 | – | – |

Reading: Speedometer Aere = Chrome (0.5 % apart, inside ±), both ~23 % above Safari and ~21 % above Zen. MotionMark Aere = Safari (tie within run-to-run spread). Zen's MotionMark is low on canvas tests (~20×) and 2–3× on CSS / DOM: stock Gecko accelerated-canvas behaviour on macOS, no harness pref throttles it. Chrome's Design is a real Chrome result (window key, rAF 60, failed at 14 and 33, and at 45 at 120 fps on 12-06).

Caveats found by the checkers:
- Safari is not a clean engine comparison: a content blocker extension is active in the private window (its toolbar icon is lit in every shot); Aere and Safari report the same WebKit (`Version/27.3`). A fair Safari number needs extensions off in Private Browsing or a clean macOS account.
- Harness bugs that threw out good runs (scores above include them, read from the screenshots): Speedometer's second (enlarged) ± crop returning nothing rejects a run whose score read identically 4 times (Aere r1, Safari r3); Zen's "Details" OCRs as "Det1ils", so Zen r1/r2/r4 waited out 301 s with the score on screen; Chrome r1 MotionMark Images read "60fpśłąłą" and failed `MM_HEAD`.
- Real failures: round-1 Suits in Aere and Safari still animating at the 121 s per-test cap (other rounds 44–52 s).
- Multiply at MotionMark's ceiling passes the gate: Chrome 8,325.00 in all rounds (upper CI +0 %, raw 261–311), Aere 7,925 / 7,941 (CI from ~2,450). Gate should also fail score ≥ 8,000 on Multiply or |raw − score| / score > 50 %.
- Owner's decision (2026-12-07): keep this Safari number, labelled "extensions on". **Next benchmark:** before it, the owner unticks "Allow in Private Browsing" for every extension in Safari ▸ Settings ▸ Extensions (agents never change Safari settings), then a Safari-only run (`--browsers safari`, ~25 min) gives the clean engine number; tick them back afterwards.
- Fixes for next time: loose "Details" match + AX fallback for the ± read, Suits cap 180 s, Multiply ceiling gate, record per-test results of runs that time out, log `pmset -g therm` and system idle per run, save Zen's compositor / `gfx.canvas.accelerated` from about:support, 4–5 MotionMark rounds. JetStream still needs its own diagnostic session (`--jetstream-diagnostic`).

## Sidebar inserts and capture pruning (round 3)

Asked for by the tests area (measured while consolidating `LibraryPerformanceE2ETests`): filling a Space one item at a
time was O(n²), and so was saving captures.

### Where the time went (Debug, one Space, real Workspace + store + open window, `PerfAndDeadCodeE2ETests`)

Per 100-insert batch, 5 batches (500 rows), base `2c8ae78`:

| | batch 1 | 2 | 3 | 4 | 5 |
|---|---|---|---|---|---|
| `newEasel` ×100, a window notified per insert | 146 | 376 | 568 | 839 | 1,064 ms |
| `newNote` ×100 (batched, see below, on base = same code path) | 173 | 497 | 846 | 1,071 | 1,509 ms |
| `openTab(load: false)` ×100 | 93 | 166 | 260 | 320 | 462 ms |

The split for the Easel case, from timers placed around each step (removed again): `Workspace.notify()` → each window's
`workspaceDidChange` → `reloadSidebar` → `SidebarView.apply` was 2,700 of the 2,900 ms; inside `apply`, `layoutSubtreeIfNeeded()`
was 2,342 ms (every `EaselRowView` / `NoteRowView` set `needsLayout = true` in `configure`, which runs for every row on every
rebuild, and its layout measures the title label). The main-thread cost of `renumber` + `save` was ~0 ms: the rows are
queued, not written, on the main actor. The writes show up as queue time instead: 2,000 inserts made 2,000²/2 = 2 million
row upserts, which is the owner's "`store.close()` took 31 s" (base: 2,000 easels took 51.6 s to insert, in a Debug host
whose store queue competes with the main thread for a core). `children()` (a filter + sort of the whole Space per insert) and
`uniqueName` (lower-casing every Easel name, then probing "Easel 2", "Easel 3"… one string at a time) were the smaller O(n)
parts left once the first three were gone.

Captures: `CaptureStore.save` ran `pruneNow` after every save, which lists the folder and decodes every sidecar:
1,000 saves took 36.3 s on this host (9.8 s in the tests area's run).

### What changed

- **Only rows that moved are written** (`Workspace.renumber`, `SidebarItem.placement` / `savedPlacement`). An item remembers
  the placement (profile, Space, section, parent, sort order) it was last saved with; a re-numbering saves only the rows whose
  placement differs, and an item never written always differs. `Workspace.save` is the one place that stamps it.
- **A new item at the top of Today writes one row** (`placeToday(isNew:)`, used by `openTab`, `adoptTab`, `newEasel`, `newNote`):
  it takes `lowest − 1` (one scan, no sorted copy), so no other row changes. Opened after its opener it takes `opener + 1` when the
  next row is further away, else the tail is re-numbered and only the tail is written. Restore from the archive and Unpin keep
  the dense 0…n−1 re-numbering (they are one-offs, and tests assert the dense sequence after them).
- **Closing leaves a gap** (`remove`, `archive`, `pruneEmptyTodayFolders`, and the old-container renumber in `pin`, `unpin`,
  `addToFavorites`, `move`). Closing a gap shifted every row after it (every row of Today for the top row). The order of the rest
  is unchanged. Explicit placements (a drop, a move to an index, a folder around an item, Delete Folder) still re-number the
  container they place into to 0…n−1, now writing only what changed.
- **The invariant changed from "0…n−1" to "strictly increasing in display order".** Every reader orders by
  `(sortOrder, createdAt)` (`Workspace.ordered`, the store's `ORDER BY sort_order, created_at`); nothing indexes by the value
  (drag and drop uses array positions; importers use `max + 1`; Live Folders and Tidy Tabs assign their own values). Negative and
  gapped values reload as they are (`sort_order INTEGER NOT NULL`, no constraint, no schema change).
- **`Workspace.performBatch { … }`** defers the windows' notification to the end of the block (nested batches: the outermost
  notifies). A window rebuilds one row view per item on every notification, ~10 µs per row in Debug: N inserts cost N rebuilds,
  one batch costs one. It is opt-in because windows, tests and features read the sidebar synchronously right after a mutation;
  nothing in the app uses it yet (imports and Tidy already notify once). Seeding code (tests, a future bulk import) should.
- **Rows no longer re-layout on every rebuild** (`EaselRowView` / `NoteRowView.configure` set `needsLayout` only when the name,
  depth or pinned state changed): the rebuild of a window with 500 rows went from ~5 ms to ~1 ms in the one-by-one case.
- **`uniqueName`** reads the used numbers in one pass instead of probing.
- **`CaptureStore`** keeps a running (count, bytes) per profile on its queue. A save that leaves both inside the caps cannot
  make the prune remove anything, so it skips the scan; the first save of a profile, any save that crosses a cap by the
  running total, a `delete` and a `removeProfile` do the full scan, which also re-reads the real totals (so an outside delete
  only costs one extra scan, never a wrong prune). Which captures go is decided by the same code as before.

### Numbers (same tests, base `2c8ae78` → now; Debug host, one run each unless stated)

| | base | now |
|---|---|---|
| 5 × 100 Easels, windows told once per batch | 138 / 372 / 571 / 831 / 1,048 ms | 24 / 32 / 40 / 47 / 56 ms (rows written 500) |
| 5 × 100 Notes, windows told once per batch | 173 / 497 / 846 / 1,071 / 1,509 ms | 21 / 24 / 26 / 28 / 30 ms |
| 5 × 100 tabs (`openTab(load: false)`), batched | 93 / 166 / 260 / 320 / 462 ms | 44 / 47 / 51 / 54 / 56 ms |
| 5 × 100 Easels, one notification per insert | 146 / 376 / 575 / 839 / 1,064 ms (median of 3) | 63 / 125 / 177 / 233 / 311 ms (median of 3) |
| 2,000 Easels (batched) | 51.6 s | 1.83 s (median of 3), `store.close()` drain 3 ms |
| 1,000 capture saves under the caps | 36.3 s | 0.45 s (median of 3) |

What is left: the one-by-one case still grows (the window rebuilds its row views for every notification; rows are real views, not
virtualized): 3.1 ms per insert at 500 rows against 10.6 ms before. A batched fill still grows slightly (`newEasel` scans the
Space's Easel names for a free number, an O(k) pass of cheap string work; 2,000 Easels: 0.9 ms each).

### Tests (`PerfAndDeadCodeE2ETests`)

`testEaselInsertsDoNotGrowWithTheListAndWriteOneRowEach`, `testNoteInsertsDoNotGrowWithTheList`,
`testTabInsertsDoNotGrowWithTheList` (last batch < max(3 × first, first + 400 ms); one row written per insert),
`testEaselInsertsOneByOneWriteOneRowEach`, `testTwoThousandInsertsDrainQuicklyOnClose`,
`testOrderIsTheSameAfterEveryKindOfChangeAndARelaunch` (24 tabs, 5 Easels, 5 Notes, openers, pin / unpin / favorites,
folders, drops, closes, archive + restore, ⇧⌘T, then a relaunch with the same storage id: every container in the same order;
the printed outline is identical on base `2c8ae78` and now), `testCaptureSavesDoNotScanTheFolderEachTime`,
`testCaptureCapsPruneTheOldestExactlyAsBefore` (count cap, byte cap, the newest always stays, per profile, an older-dated
capture saved last goes at once, no orphan files), `testCapturePruneStillRightAfterOutsideDeletesAndStoreDeletes` (outside
deletes, `delete`, `setLimits`, `removeProfile`), each against a model of the old prune rule.

### QA pass (insert stream)

Read of `5e4d5e7` plus eight more tests in `PerfAndDeadCodeE2ETests` (class default run 11 s with the idle probes skipped);
no production bug found. What was checked and how:

- `testSparseAndDenseOrdersFollowAModelAcrossRelaunches`: top inserts (negative orders), openers with and without room,
  closes (gaps), drops to the middle, pin / unpin, archive / restore, Easel + Note, a Today folder around a row, an opener
  inside it, the folder emptied by closing, a batched insert; Today and Pinned compared with an array model after every step,
  then after two relaunches (the second after more inserts on loaded negative orders).
- `testMovesBetweenContainersPersistEveryRow`: same-order moves between Spaces (there and back is the identity), to another
  profile, favorites, Today of another Space, a folder with children across Spaces and a profile; everything identical after a relaunch.
- `testEqualOrderNumbersKeepCreationOrderAcrossRelaunch`, `testTidyApplyAndUndoPersistAfterGaps` (apply, undo, apply on a
  list with gaps, relaunch), `testPerformBatchNestsAndSurvivesAThrow` (counting observer: nested = one announcement, a throw still
  announces, an inner caught throw does not announce early), `testUniqueNameMatchesTheOldRule` (20 name sets incl. "Easel 02",
  "Easel +2", "Easel -1", 2^63-1, 20-digit numbers, Arabic and full-width digits, 300 names, against a copy of the old loop).
- `testDenseOrdersFromAnOlderBuildTakeNewInsertsAndKeepTheOrder` (review): a Today list stored 0…n−1 as older
  builds wrote it, loaded after a relaunch; an opener insert with no gap writes the new row and the rows below it only, a top
  insert takes −1 and writes one row, and a relaunch keeps the order.
- Capture: caps at exactly the count / byte limit, limits lowered then raised between saves, a picture over the byte cap,
  crash leftovers (orphan png, stray sidecar) removed by the first save, 60 concurrent saves, a second store over the same
  folder, delete then save; each against the old rule applied after every save.
- `created_at` is stored as a REAL (seconds, double), not milliseconds, so items created in the same millisecond keep distinct
  times after a relaunch. Ties need hand-made equal order numbers (an older database); no production path creates one
  (top insert is `lowest - 1`, opener insert needs a gap of more than 1).

### Behaviour risks checked

- Same visible order and same order after a relaunch (outline test, identical on base and now).
- Existing tests that assert the dense sequence (`SidebarDragDrop` 0…n−1 after drops, Tidy Tabs "dense inside the folder" /
  "orders stay dense at every level") pass: drops, moves and restores still re-number the container they place into.
- Not covered by a gap: anything that would read a sort order as an index (none found; grep of `sortOrder` over the app and the tests).
- Closing no longer touches the other rows, so a crash between a close and the next write cannot leave half a re-numbering.
- Untested: a store opened from a database written by an older build with duplicate sort orders (unchanged: ties fall back to `created_at`).

## Lessons #760–#779

- **#760** `ri_pkg_idle_wkups` (what `procstat.c` and the bench call idle wakeups) read 0-4/s for a host with a ticking dashboard,
  while `ri_interrupt_wkups` read 150/s; sum or print both before concluding a page is quiet.
- **#761** The bench's "10 -> 30 -> 60 -> 100 tabs" idle curve is mostly which tab was opened last (an article at 60,
  a dashboard otherwise); compare browsers at the same front page, never at the same tab count alone.
- **#762** `tools/e2e.sh` vanished from the worktree once between two runs (reappeared via `git checkout`); a missing
  script shows as `lockf: <path>: No such file or directory`, not as a test failure.
- **#763** A probe that opens its tabs in the background never shows them, and a never-shown page costs nothing hidden;
  the bench's foreground opens show each one briefly, which is what makes 99 hidden WebContent processes cost 2.5-3.6 %.
- **#764** A lazily built service must also stay unbuilt-and-quiet after `shutDown()`: any late read of `status` / `engine` re-ran the build and started a power source and watcher nothing would stop.
- **#765** `Workspace.historyIndex` is `lazy`: merely evaluating `historyIndex != nil` (or `historyIndex?.embedder`) builds it, so gate on the AI switch before touching it.
- **#766** `procstat` pids can be reused between the two idle samples; key a delta on pid AND name and treat a counter that went down as a new process.
- **#767** `plugin-container` is every Firefox / Zen helper (content, GPU, socket), so name-based process kinds overstate "content" for Zen.
- **#769** A token scan finds few real leftovers in this code base (about a dozen unreferenced members in 68k lines); the linker had already stripped them from Release, so the binary did not shrink. Measure source lines, not bytes, for this kind of work.
- **#770** `xcodebuild -quiet` prints `error: the following command failed with exit code 0 but produced no further output` several times on a good build; check the exit code and the product's timestamp, not that line.

- **#771** Dead-stripped symbols only show real dead members when the Release build is single-file (`SWIFT_COMPILATION_MODE=singlefile`); a whole-module build deletes them in the compiler first, and an optimized single-file build still lists inlined constants as dead. Never delete from that list without a token search of the app, tests and tools.
<!-- perf: #760–#768, dead-code: #769–#773, bench: #774–#777, spare: #778–#779 -->
- **#774** `ps -o comm` prints the real path of a LaunchServices-started app: an app under `/tmp` (symlink to `/private/tmp`) was never found, every Aere run failed "did not start", and because the pid was never recorded the three launched copies were never killed. Compare real paths, and make every failed start kill what `open` started.
- **#775** `?startAutomatically` is Speedometer's parameter; JetStream 3.0 starts itself only with `?startDelay=<ms>`, otherwise it waits on "Start Test" with an idle CPU, and a done-detector based on "CPU busy then idle" waits for the full timeout (25 min per browser). Give every wait a "did it ever start" check that fails in minutes.
- **#776** Vision OCR reads the decimal point of a big number as a comma ("46,8"); stripping commas as thousands separators turned 46.8 into 468.0. Parse the score by its known shape (one decimal), refuse anything else, and confirm with a second read of the enlarged number.
- **#777** A common window frame is not a common page: Safari's sidebar, Chrome's tab strip and Zen's "Little Zen" popup (own size in the `zen-little-window` xulstore entry) gave viewports from 1160x894 to 1400x954. Size the window until the page itself reports the target viewport.
- **#778** A "kill the strays" step must use the same filter as the "find my process" step: matching the executable alone (Chrome, Zen) would take an owner's own instance started in the same seconds. Anything that signals a process needs an identity only this run can have (its profile path, its `--skip-onboarding`), and ownership of a shared app (Safari) is decided at the launch, not at session start.
- **#800** A re-numbering that saves every sibling is quadratic in the store queue, not on the main thread: `save` only enqueues, so the main-thread timer read 0 ms and the cost surfaced as a 31 s `store.close()`. Count rows written (`Workspace.itemRowsSaved`) and time the drain, not the call.
- **#801** "Dense 0…n−1" was a convention, not a requirement: every reader orders by `(sortOrder, createdAt)`. A top insert at `lowest − 1` writes one row; the three tests that assert density only run drops, moves and a restore, so those paths (anything that places at an index) keep re-numbering the container they place into.
- **#802** Telling every window on each of N inserts is N sidebar rebuilds (a row view per item): `Workspace.performBatch` notifies once. It has to be opt-in; tests and features read the sidebar right after a mutation.
- **#803** Closing a gap is the same quadratic as inserting at the top (the top row's close shifted every row). Gaps are harmless for ordering; leave them.
- **#804** `EaselRowView` / `NoteRowView.configure` set `needsLayout = true` unconditionally and it runs for every row on every rebuild, so every notification laid out every row (a text measurement each): 2.3 s of 2.9 s for 500 inserts. Mark a view for layout only when what its layout reads changed.
- **#805** A `renumber` that compares only `sortOrder` skips a row whose container changed but whose index happens to be the same (Delete Folder moves children up; a drop keeps its old index): compare container + order (`SidebarItem.placement`), stamped by `save`.
- **#806** A byte or count cap that is checked after every write needs a running total, not a scan: when a save leaves both totals inside the caps nothing can be pruned. Keep the total per profile on the queue; unknown after a delete or profile removal; a total over a cap runs the full scan, which re-reads the real numbers (so an outside delete costs one extra scan, never a wrong prune).
- **#807** `uniqueName("Easel", …)` lower-cased every taken name and probed "Easel 2", "Easel 3"… one string at a time: the Nth Easel cost O(N) string builds. Read the used numbers in one pass.
- **#808** A before/after test of persistence is stronger as a printed outline: the same script on the base commit (the app's sources stashed, a two-line shim for the new test hooks) printed a byte-identical order, which checks "same visible order" without knowing the new storage format.
- **#809** Check a tie-break column's precision before worrying about it: `created_at` is a REAL in seconds (microsecond resolution), so rows created in the same millisecond still order the same after a relaunch. The model tests for an order-changing change are cheap (0.2 s for a 40-step script with two relaunches) because a relaunch with the same storage id reloads only the SQLite file.
