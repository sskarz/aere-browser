# Performance

How Aere stays fast and light, the rules that keep it so, what was tried and dropped, and how to measure. The logs of M17 and of the rounds of 2026-12-06 to 2026-12-12 are in Git. Lessons (#123) are in [bugs-and-lessons.md](../bugs-and-lessons.md).

**Numbers against other browsers** are not kept here:

- newest speed, power and Speedometer: [speed-and-power-2026-12-23](speed-and-power-2026-12-23/README.md); the round before, with corrections: [speed-and-power-2026-12-22](speed-and-power-2026-12-22/README.md);
- the big run against five and more browsers: [benchmark-2026-12-18-results](benchmark-2026-12-18-results/README.md) ([launch and tabs](benchmark-2026-12-18-results/round3/summary.md), [memory as shipped](benchmark-2026-12-18-results/round3/as-shipped.md));
- raw data of the older runs: [m17-bench-results](m17-bench-results/) (see "Older raw data" below).

**Neighbouring pages:** [many-tab idle and tab sleeping](many-tab-idle.md), [switching Spaces](zen-space-swipe.md), [sidebar collapse](ui-fixes-sidebar-layout.md), [outline corners](outline-corners.md), [fades](state-blending-transitions.md).

Numbers below say what a change was worth when it was made. "Debug" means the test host: good for comparing two builds, not for quoting.

## Rules

1. **Idle means nothing runs.** A window with a loaded page draws nothing: 0 `draw` and `updateLayer` calls. No polling. A new timer must be one-shot, or slow with a tolerance and a reason.
2. **Measure first, then change.** Run `sample <pid> 10` before you optimize. The app's own idle CPU turned out to be WebKit's (#262), and coalescing download progress changed nothing (#1004).
3. **Compare like with like.** Same front page, same display rate, same machine state, builds alternated (#761).
4. **Set a drawn property only when it changes.** `didSet { needsDisplay = true }` also fires for equal values. Compare with `oldValue`. For an overridden `NSControl` property don't pass an equal value on to `super` (#1033).
5. **Set `needsLayout` only when something the layout reads has changed** (#804). Don't measure text in `layout()` without a cache (#1036).
6. **A hidden animation must be off, not only hidden** (#260).
7. **No big bitmap for a thin decoration.** A layer-backed view that overrides `draw(_:)` gets a bitmap as big as its bounds, and keeps it while hidden (#272).
8. **Layer pictures are made in the window's colour space, BGRA** (#1020).
9. **No per-item hops to the main actor.** Collect a turn's work, do it off the main actor, apply it in one pass (#1002).
10. **A feature that is off builds nothing,** and stays quiet after `shutDown()` (#764). Merely reading a `lazy var` builds it (#765).
11. **Saving N items writes N rows, not N squared** (#800). Making many items at once goes through `Workspace.performBatch` (#802).
12. **Caches have a limit,** and a cache of misses lists what clears it (#1003).
13. **A question to a web process needs a timeout, and every condition is checked again when the answer arrives** (#271, #818 to #820).
14. **Private WebKit settings sit behind `responds(to:)`**, so a WebKit without them still works.
15. **An optimization changes no look, id, default or stored format.** If it must, the owner decides.

### Budgets the tests hold

They are generous on purpose, so that a Debug build on a busy Mac passes: they catch a change of an order of magnitude. The printed lines carry the real numbers.

| What | Budget | Typical (Debug) |
|---|---|---|
| Tab switch, median, 20 loaded tabs | < 250 ms | 2 ms without the commit, about 8 ms with it |
| Space switch, median | < 500 ms | 9 ms |
| Sidebar reload, 300 rows | < 500 ms | 1.4 to 2.3 ms |
| Command Bar with 300 tabs: one key / opening | < 250 ms each | 1.9 ms / 29 ms |
| App process, 20 idle tabs | < 25 % CPU | 1.2 to 1.4 % (XCTest included) |
| Idle window | 0 draws | 0 |
| 500 inserts in one Space | at most 520 rows written; the last batch of 100 costs about what the first did | |
| `store.close()` after 2,000 inserts | < 3 s | 3 ms |
| 1,000 capture saves | < 6 s | 0.45 s |

## How it works now

### Pages and WebKit

- **Up to 120 Hz.** WebKit draws pages near 60 fps even on a 120 Hz display, in Safari too. `WebKitTabEngine.setMatchesDisplayRefreshRate` turns off its private feature `PreferPageRenderingUpdatesNear60FPSEnabled` for every web view, so pages follow the display of their window (#270).
  - Setting: Appearance, Motion, "Smoother scrolling on 120 Hz displays", key `aere.rendering.matchDisplayRefreshRate`, on by default.
  - A change reaches new web views at once and open tabs when they are next shown. The page on screen keeps its rate until it is hidden and shown again; a reload isn't enough.
  - Cost: a page that animates all the time uses about 1.6 to 1.8 times the CPU and energy. A page that changes now and then, and hidden pages, cost the same.
- **Hidden pages are slowed down by WebKit.** Only the selected tab's web view is on screen, so WebKit stops drawing the others and aligns their timers to 1 s. `enableHiddenPageTimerBackoff` sets the private `_hiddenPageDOMTimerThrottlingAutoIncreases`, as Safari does, so that a hidden page's timers get slower the longer it is hidden (#261). Idle wakeups with 30 tabs fell from about 350 to 200 a second.
- **The page left last stays in its window, hidden,** for up to 60 s (`WebViewHostContainerView.keepReady`), so going back to it doesn't wait for WebKit. Ask `shownWindow`, not `window`, whether a page is on screen. Details: [speed-and-power-2026-12-23](speed-and-power-2026-12-23/README.md).
- **Injected scripts are compacted once per launch** (`AerePageScript.compact`: no indentation, blank lines or whole-line `//` comments). A script whose kept lines contain a backtick is left as it is (#252), so keep backticks out of page scripts. Password and address code share one prelude (visibility, focus tracking, submit watching).
  - The big "aere" script runs only in the main frame, and its parts only register listeners at document start: 0.145 ms for 40 KB (#1040). Keep it that way: no DOM walk, observer or timer before the person does something.
  - Only the notification shim runs in every frame, at most 0.1 ms a frame. Its template is cut at its placeholder once (`NotificationPageScript.source(bake:)`); searching it for every web view cost 104 µs, now 1.8 (#1041).
- **After a page load** the one recurring native cost is language recognition, 1.2 to 1.7 ms off the main actor. It can't be skipped for pages in the person's own language without changing when a wrong `lang` is corrected (#1042, #147).

### Ad blocking and page speed

What makes pages slow is `css-display-none` rules, not blocked requests or scripts. WebKit turns a list's hiding rules without a site into one style sheet that it tests against every element (#1070 to #1074).

- **Generic hiding is off by default** ("Hide ad boxes on every site", `content_blocking_generic_hiding`), the owner's decision of 2026-12-09, like uBlock Origin Lite's default mode. It had cost about 5 points of Speedometer 3.1, and more than half of MotionMark's Leaves score. Under the XCTest host it is on, because the fixture tests use `##.class` rules.
- **Site-specific hiding rules have shards of their own** (at most 5,000 rules each). A page gets only the shards that can name its site (`FilterListConverter.siteHidingDomains`, `FilterListManager.skippedSiteHidingShards`); they are attached again when a tab goes to another site. `.*` with `if-domain` is otherwise tested on every request of every page. The plan cache keeps the sites (`planCacheFormat` 5), so this works from the first page after a launch.
- **Shards are compiled once** and shared by all profiles and incognito windows. Switching a site, profile or Space compiles nothing (#1015, #1016).
- **Scriptlets, extended hiding rules and exceptions are filed by site** off the main actor (`SiteRuleIndex`), so a page load tests a few rules, not thousands.
- **Procedural hiding rules** run at most once per frame, wait longer after an expensive run, and don't run in hidden tabs, except once when a page finishes loading there (`ExtendedCssEngine`).
- After an `await`, `ContentBlocker` checks `isShutDown` again (#1008).

### Launch

- **A web process starts while the app launches** (`prewarmWebProcess()`, at the start of `applicationWillFinishLaunching`, right after the sign-in hook, never under tests). It uses the private `_warmInitialProcess` on a new `WKProcessPool`, and only the first web view takes that pool (#263).
- **A link comes first.** A window opened or restored for a link doesn't load its old selection first. Restored selections wake 0.5 s after the links started (`wakesSelection: false`, `deferredRestoreWakeDelay`, #264). The link's tab starts loading before its window is ordered in.
- **Built only when needed:** the start page's SwiftUI view (when a card first shows no tab), a sidebar row's loading mark (when its tab first loads), agent page scripts (first use), onboarding and importers.
- **AI off is no work.** `AIService` takes factories and builds the engine, the power source and the availability watcher on first need. `Workspace.historyIndex` is built only with AI and history search on; ask `historyIndexIsBuilt` first.
- **Site icons are read in one batch** (`FaviconStore`): the lookups of one main-actor turn are read and decoded in one background job and applied in one pass. For 100 icons that is 11 to 14 ms of main-thread CPU, was 39.6.
  - Origins without a file are remembered in `diskMisses`, cleared when an icon is stored or the profile's icons are removed.
  - A generation per profile drops work that began before `removeAll(for:)` (#1006). A file counts only if both PNGs decode and are at most 256 px a side (#1007).
- **Where a cold start goes** (Release, M4 Pro, 2026-12-04): about 230 ms before Aere's first line (macOS, dyld, SwiftUI), about 75 ms to `applicationDidFinishLaunching`, about 30 ms for store and window, about 100 ms from the link's `load` to the start of its navigation, 10 ms to first paint. With 100 tabs the extra time is building 100 sidebar rows (#1005, #1036).

### Memory

- **Tabs go to sleep** under three rules: a budget of loaded background tabs, an earlier sleep for tabs that were only glanced at, and an idle sweep. Setting: "Put unused tabs to sleep". All of it, with what keeps a tab awake: [many-tab-idle.md](many-tab-idle.md).
- **Memory pressure** (`MemoryPressureUnloader`, `Features/Workspace/MemoryPressure.swift`; always on, also when tab sleeping is set to Never). It only listens to macOS, and does nothing while the pressure is normal.
  - Warning: 25 % of the eligible tabs at once, then again every 30 s. Critical: 50 %, every 10 s. Rounded up, at least one. It stops when the pressure is normal again.
  - Least recently used first, over all windows, incognito ones too. The tab goes through `hibernate`: back/forward list and scroll position are kept, and it loads again when shown.
  - Never: tabs on screen (Split View panes and Space slides too), an open prompt or sign-in, a password or address offer, sound, playing media, picture in picture, camera or microphone, a tab an agent holds. Peek and Little Arc tabs have no sidebar item and are never candidates. Typed text and running downloads don't protect a tab here, unlike in the idle rules.
  - The checks run again after the tab has answered `checkCanHibernate` (#271). No page is kept ready while there is pressure.
  - Tests use `SimulatedMemoryPressureSource`; real pressure on a test Mac never touches a test's tabs.
- **Edge strips.** The Space bezel, the card's shadow and its ink outline are four thin strips each (`EdgeStripsView`), not window-sized bitmaps of 15 MB. That took the app process from 161 to 108 MB with one tab, and from 183 to 131 MB with 30.
  - `outset` lets the wobbly outline reach past the bounds. `cornerExtent` lets a size change stretch only the straight middle (#635).
  - `cacheDisplay` ignores layer masks and draws through `draw(_:)`, so `CardClipView.draw` fills a rounded rect.
  - The strips' colour space is the window's only when that is RGB, else sRGB (#1024).
  - `SidebarDropIndicatorView` has no layer contents while it shows no mark.
- **Drawing caches are capped** (they used to only grow): texture tiles 64, tinted Space icons 256.
- The app process hardly grows with the number of tabs. What grows is one web process per loaded page.

### Sidebar and window

- **Rows are reused by tab identity.** An unchanged reload draws nothing, and a selection change draws two rows, also with 300 rows.
- **The rows of the Space just left are parked** (`SidebarView.parkedRows`): out of the window, still bound to their tabs, reused when the person switches back. A Space switch with 40 rows went from 38.7 to about 17 ms (Debug).
  - Any change that isn't a Space switch drops them, so a closed tab is never held. Not parked: rows of a deleted Space, and the row under the pointer.
  - A reused row reads its tab's state at once (`refreshForReuse`); its `ObservationLoop` would be one turn late (#1023).
- **Redraw only what changed** (#1033): value guards in `ScribbleIconButton`, `ScribbleNSButton`, `GlyphView`, `AddressPillView.apply` and `TabRowView.apply`. A tab switch draws 5 views, was 17: the two rows, the web view and the title bar's text. Text, tooltips and accessibility values are also set only when they differ.
- **Title heights are cached** (`TabRowView.titleHeight()`): once for all plain ASCII titles of a font, scale and appearance, once per text for others. Text with a line break is measured every time (#1036).
- **The sidebar isn't laid out on every window pass.** `headerInset` lays out only when it changes, and `BrowserRootView` asks for a layout when the size changes. The download tag reads a button's place from the sidebar, so the root view lays the sidebar out just before it places the tag. Do the same if you read a sidebar frame.
- **A fade between two looks without a colour doesn't repaint the paper** (`colorFadeChanged`, #1021). Decide per view from what it paints, not from "a fade is running".
- **The Aere mark holds a display link only while it works and is visible.** A hidden mark, or one in a hidden parent, stops it (#260). The start page's rests after two rounds, and sooner while another app is in front.
- **Use the shared bases for new views:** `ScribbleDrawnView`, `FlippedDrawnView` and `ScribbleDrawnButton` (redraw when the appearance changes), `refreshHoverArea` (tracking areas), `PressableRowView`, `GlyphItemRowView`, `TransientCardView`, `SuggestionsLayer`, `UndoToastView`. A shared `NSView` base needs an explicit `nonisolated deinit {}` (#1030); inner buttons of a pressable row get clicks through `passesClick(to:)` (#1031).

### Saving

- **Order numbers strictly increase; they are not 0 to n-1** (#801). Every reader sorts by `(sortOrder, createdAt)`, and nothing may use the number as an index. Gaps and negative numbers are normal.
  - A new item at the top of Today gets `lowest - 1` and writes one row. After an opener it gets `opener + 1` if there is room, else only the rows that moved are written.
  - Closing leaves a gap (#803). A drop, a move to a place, a restore and Unpin still number their container 0 to n-1.
  - `renumber` saves only rows whose `placement` (profile, Space, section, parent, order) differs from `savedPlacement`; comparing the order alone misses moved containers (#805). `Workspace.save` is the only place that stamps it.
- **`Workspace.performBatch`** tells the windows once at the end; nested batches notify once. Don't read a window's sidebar inside the block. 2,000 new Easels took 51.6 s before all this, 1.8 s after.
- **`CaptureStore` keeps a running count and size per profile,** and lists the folder only when a cap is crossed, after a delete, or at a profile's first save (#806).
- **SQL runs on the store's own queue.** Only the drain at quit makes the caller wait. A visit takes 0.1 ms, a history search 0.2 ms (Debug).

### Agents

- A streamed answer grows in one buffer, and only the changed tail of a text or code block is styled again.
- Screenshots and other large answers are encoded on the connection's write queue, not on the main actor.
- Agent page scripts are compacted on first use.

### Release build

- App target, Release only: `DEAD_CODE_STRIPPING`, `DEPLOYMENT_POSTPROCESSING` and `STRIP_INSTALLED_PRODUCT` are `YES`, whole-module optimization, dSYM next to the app. This halved the binary (11.8 to 5.5 MB in M17) and changed no launch time. Debug isn't stripped: the test bundle links against the app.
- `ENABLE_CODE_COVERAGE` is off for Release, and `tools/check-no-coverage.sh` checks it. Counters skew every number.

## Where idle CPU goes

- **The front page, not the number of tabs.** With a page in front that changes every 250 ms, all processes together use about 5 to 6 % CPU and 140 to 150 wakeups a second; with a still article in front, 0.4 % and about 20. A curve over 10, 30, 60 and 100 tabs mostly shows which page was opened last (#761).
- **The app's share is WebKit's:** `RemoteLayerTreeDrawingAreaProxy::commitLayerTree` for the visible page, and a `CVDisplayLink` thread that WebKit starts for each update (#262).
- **A hidden page that was shown once** costs about 0.03 % CPU and up to 1.6 wakeups a second, less after some minutes. A page that was never shown costs nothing (#763). That is why sleeping tabs are the lever.
- **A workspace's repeating timers:** idle sweep (at most every 60 s), archive sweep (5 min), Live Folders (30 min), archive expiry (3 h). Together under 0.1 wakeups a second.
- **Waking a tab costs about 21 ms, 18 of them WebKit making the page.** Aere's configuration, observers and audio watcher add under 0.5 ms (#1001).

## Tried and dropped

Measured, or looked at and turned down. Don't try these again without a new reason.

| Idea | Why not |
|---|---|
| One `WKProcessPool` for all tabs | Best cold start (about 80 ms better), but crash cards stayed after a reload and a relaunched session put the password card in the wrong place (#263) |
| Prewarming a pool that no web view uses | No gain, the process is never used (#263) |
| A prewarmed process for waking a tab | Not faster: 25 to 36 ms against 18 |
| A web process started when the Command Bar opens for a new tab | The tab was there no sooner (141 ms both ways) |
| WebKit's `WebAnimationsCustomFrameRateEnabled` | Not needed for 120 Hz |
| A lower frame rate for the visible page | WebKit has no public setting for it |
| Coalescing download progress | 36.0 to 33.9 ms on a 48 MB download, noise (#1004) |
| `layerContentsRedrawPolicy`, own layers, `canDrawSubviewsIntoLayer` or whole-pixel moves against redrawn sidebar rows | AppKit redraws every row that moves anyway (#1022) |
| Forcing window layers to RGBA8 | 103 to 229 MB, same pixels, not faster |
| Shorter filter lists, or generic hiding without attribute selectors | Speedometer 47.8 and 50.2 against 48.1; 57.4 without lists (#1073) |
| No `wheel` listener for the back/forward swipe | Speedometer 61.9 against 61.5, and the swipe needs it |
| Splitting the scripts on pages with many frames | At most 2 ms per 20 frames, nothing to split |
| Loading frameworks lazily | They cost 0.7 ms of a cold start |
| Laying out the window before the first sidebar reload, so rows are laid out once at launch | Changes the order of the first layouts, and little is left to gain since #1036 |
| Merging the password and address cards, their row views or their save offers | They differ more than they match |
| One painter for all card faces | Changes pixels unless every radius, wobble and seed is passed through |
| Looking for dead code by name or in the link map | Finds next to nothing (#769, #1010); see below |

**Dead code.** Names with one reference are almost always AppKit or WebKit delegate methods, test hooks, or geometry for `tools/make-aere-browser-icon.swift` (`ditherCell`, `linePath`, `squareBox`). Keep those. The linker only helps in a Release build with `SWIFT_COMPILATION_MODE=singlefile`, `LD_GENERATE_MAP_FILE=YES` and `LD_MAP_FILE_PATH=<file>`: read `# Dead Stripped Symbols:`, then search app, tests and tools for each name, because inlined constants are listed as dead too (#771). Copies of whole small views are the better find: hash windows of six lines across folders (#1050).

## How to measure

Benchmarks open browsers on the owner's screen. Agree on a time first ([current-state.md](../current-state.md), "Benchmarks").

### Rules for a fair run

- Mains power, a quiet Mac, nobody building or testing. `/tmp/aere-bench/QUIET` tells others to wait. `browserbench.py` and `realworld.py` take and release it; for `bench.py` make and remove it yourself. Test it with `[ -e … ]`, never with `pgrep -f` (#254).
- Measure a Release build. Alternate the builds (A B B A), give the median with its range, drop run 1 as the warm-up.
- Speedometer and MotionMark: display at 60 Hz ([tools/bench/display](../../tools/bench/display/README.md)), `--expect-fps 60`, then back to 120 Hz.
- Keep the filter lists compiled (`--aere-keep-storage`), as in daily use. For a run without lists pass `--aere-arg=--blocklist-urls=https://none.invalid/list.txt`; an empty value is ignored and the default lists load (#1071).
- Trust CPU and wakeups over milliwatts. The kernel's energy counter went negative in several windows, and it leaves out what a browser makes WindowServer do.
- Sum idle and interrupt wakeups (#760). WebKit rounds `performance.now()` to 1 ms.
- Safari is the owner's own: no throwaway profile. Pages land in its history unless the window is private. For a clean number its extensions must be off in private windows, and only the owner changes that.
- Never run a browser's binary to ask its version (#280). Kill only what you started (#778).
- A Speedometer score comes from reading the screen. Look at the screenshots before you quote it.
- For a regression, build each merge and measure it. Reading diffs pointed at the wrong parts (#1070).

### Tools (`tools/bench`)

| Tool | For |
|---|---|
| `build-bench-app.sh <dest>` | Optimized copy with its own bundle id and storage. `AERE_BENCH_DD` sets the build folder |
| `cleanup-bench-app.sh` | Wipes that copy's data; refuses while it runs (#273) |
| `bench.py` | Local pages: cold start, article load, memory and idle at 10, 30, 60, 100 tabs, a small JS workload |
| `summarize.py` | Median tables from `bench.py`, with CPU and wakeups per kind of process |
| `browserbench.py` | Speedometer 3.1, MotionMark 1.3.2, JetStream 3.0 |
| `realworld.py` | Real sites, plus launch, tab switch, memory, idle and power on local pages |
| `chip_power.py`, `system_cpu.py` | Chip power above a browser's own idle; CPU of every process, WindowServer too |
| `new-mini-run.sh` | The whole round of 2026-12-22 as one script |

Each tool explains itself at the top of its file. Plan and limits of the real-site suites: [benchmark-2026-12-18-plan.md](benchmark-2026-12-18-plan.md). Trial switches for a throwaway build: `probe-switches.patch` in both speed-and-power folders.

**Two builds against each other:**

```sh
AERE_BENCH_DD=/tmp/aere-bench-dd-old tools/bench/build-bench-app.sh /tmp/aere-bench/old   # in the old worktree
AERE_BENCH_DD=/tmp/aere-bench-dd-new tools/bench/build-bench-app.sh /tmp/aere-bench/new   # in the new one
python3 -I -B tools/bench/bench.py --aere-base-app "/tmp/aere-bench/old/Aere Browser Dev.app" \
  --aere-app "/tmp/aere-bench/new/Aere Browser Dev.app" --browsers aerebase,aere --runs 5 --max-tabs 30 --out /tmp/aere-bench/ab
python3 -I -B tools/bench/summarize.py /tmp/aere-bench/ab --warmup 1
tools/bench/cleanup-bench-app.sh
```

- `-I -B` keeps `__pycache__` out of the worktree (#265).
- `--aere-args` passes launch arguments. A Bool setting needs a property-list value: `-aere.rendering.matchDisplayRefreshRate "<false/>"`. `NO` is a string, and the default wins (#270).
- `bench_server.py` also has `/raf` (frame rate), `/anim` (a page that always animates) and `/frames` (many frames).

**browserbench.py:** `--check` (permissions), `--self-test` and `--dry-run` (plan and time) launch nothing. It needs Screen Recording and Accessibility for the terminal; `--no-ax` does without Accessibility and without Safari. The default is Speedometer 5 rounds, then MotionMark 3; JetStream has its own session. `--summarize <dir> --reocr` reads old screenshots again.

- JetStream waits for a click unless its address has `?startDelay=<ms>`, which the harness adds (#775).
- MotionMark's Multiply often hits its tile cap (a score of 8,000 or more) and Design can fail to ramp in Chrome. Such tests are marked failed, and the 8-test mean is then "n/a": compare the like-for-like mean (#825).
- How it reads and checks scores: [many-tab-idle.md](many-tab-idle.md), "Benchmark harness fixes", and #774 to #778, #822 to #826.

### Inside the test host

Probes print lines that start with `M17-METRIC`, `PERF-METRIC`, `PERF-SHELL`, `PERF-FEATURES` or `PERF-PAGELOAD`.

```sh
tools/e2e.sh --slot N -only-testing:"Aere BrowserE2ETests/PerfAndDeadCodeE2ETests/testShellLaunchCost"
```

- `TEST_RUNNER_AERE_PERF_LONG=1` adds the two idle probes with 10 tabs; `TEST_RUNNER_AERE_PERF_WINDOW=<s>` sets their window (15 s by default).
- `TEST_RUNNER_AERE_SHELL_SAMPLE=<folder>` makes `testShellLaunchCost` record launches with `/usr/bin/sample`.
- Count idle wakeups inside a nested `RunLoop.main.run(until:)`. `await waitUntil` polls and wakes the run loop about 10 times a second (#1000).
- Count `draw(_:)` calls (`ShellDrawCounter`); don't read `needsDisplay` back (#1034). Draw counts are steadier than times on a shared Mac.
- Time the drain of the store queue, not the call to `save` (#800), and count rows with `Workspace.itemRowsSaved`.
- To prove that a refactor changed nothing, port the old code into the test and compare on hostile input (#1013, #1014).
- Without screen recording, compare pixels by rendering the window's root layer with `CALayer.render(in:)`. For memory read `vmmap`'s CoreAnimation line (#272).
- `xctrace --launch` hangs on the app. Use a throwaway build that writes a time at each launch step (#265).

### Older raw data

In [m17-bench-results](m17-bench-results/), one JSON line per browser and run. Tables: `tools/bench/summarize.py <file> --warmup 1`.

| File | What |
|---|---|
| `2026-12-03-baseline-runs.jsonl` | Before M17 (`3403a8b`). Runs 1 and 2 overlapped a test run: use `--warmup 2` |
| `2026-12-04-final-runs.jsonl` | Before and after M17 (`7c23143`) against Safari, Chrome and Zen |
| `2026-12-06-part1-runs.jsonl` | End of M17 against `b76938f` |
| `2026-12-06-part2-browserbench-failed-runs.jsonl` | Failed `browserbench.py` runs; `summarize.py` can't read them |
| `2026-12-09-overnight-runs.jsonl`, `…-browserbench-runs.jsonl` | `ae7795c` against `a946816`, up to 100 tabs; Speedometer and MotionMark before the hiding rules were fixed |
| `2026-12-12-overnight-runs.jsonl` | `8231af9` against `c20f3ec`, incomplete, busy Mac |
| `2026-12-12-overnight-ab-coldstart-runs.jsonl` | The same two builds, quiet Mac: cold start 584 and 525 ms |

## Limits

- **One tab added or closed above many rows redraws them all:** about 38 ms (Debug) with 300 rows. AppKit redraws every row that moves (#1022).
- **About 30 MB of paper bitmaps** remain (the window's background and the sidebar). They hold the dots and the Space colour, so they would need a tiled layer.
- **A sleeping tab loses `sessionStorage`.** More gaps of tab sleeping are in [many-tab-idle.md](many-tab-idle.md).
- **Rendering the visible page** (GPU process, its web process, layer commits) is WebKit's cost.
- **Not tested:** a window moved between displays with different refresh rates or colour profiles; trackpad scrolling at 120 Hz (a page can't see it); real memory pressure (only simulated, or the same path by another trigger).

## Open ideas

- **A sidebar that builds only the visible rows.** It would fix the redraw above and most of the launch cost of 100 tabs. It touches drag and drop, row blends (#487, #489), accessibility ids and the swipe preview.
- **Make a row's speaker, home button and unread dot when first shown.** They are hidden in nearly every row; tests look them up by id. A row costs about 0.25 ms to build (Debug).
- **Park the rows of more than one Space,** or across other changes. The sidebar would have to know that a parked row's tab still exists.
- **Cache a row's drawn box** per size and state: the largest single drawing cost left in a tab switch.
- **A spare web view per profile** to hide the 18 ms of page creation. It costs memory; measure in the real app first.
- **An index `history(profile_id, last_visit_at DESC)`** for the History card's unfiltered list, and a join instead of one lookup per hit in `nearestPages`. Needs a schema version.
- **The extension store script only on store pages.** Today every non-incognito main frame gets it (6.6 KB, ends at its first host check).
- **Skip the text sample for translation** when a page's `lang` is neither the preferred nor the target language, and a faster word filter in `TranslationLanguage.recognise` (0.28 ms), if it matches `Character.isNumber` and `isWhitespace` exactly.
- **Read the Keychain's login list once per focus.** Risk: the keychain changes outside the app.

## Tests

| Test class | Guards |
|---|---|
| `PerformanceE2ETests` | Tab switch budget, a link before the old selection, background tabs out of sight, idle app, refresh rate, memory pressure, loading marks |
| `PerformanceE2ETests` `+IdleTabs`, `+IdleTabsQA`, `+DogEar` | Tab sleeping ([list](many-tab-idle.md)) |
| `PerfAndDeadCodeE2ETests` | AI off builds nothing, inserts write one row, order after a relaunch, capture caps |
| … `+Core` | Launch, site icons, store hot paths, shared shards, prompts answered once |
| … `+Shell` | Idle draws, tab and Space switch, parked rows, redraw guards, strips, title heights, Command Bar, launch rows |
| … `+Features` | Script cost per web view, extension loading, undo toasts, language recognition |
| … `+PageLoad`, `+PageLoadQA` | Work on each navigation |
| `MotionE2ETests+StateBlends` | The page left last: kept, and let go |
| `SidebarCollapseE2ETests`, `OutlineCornersE2ETests` | Cost of one collapse frame; strips at every size |
| `AuditsE2ETests` | The refresh-rate switch, and that it is saved |
| `BrowserShellE2ETests` | Compacted page scripts parse and install (#252) |
| `AgentDriverE2ETests+Perf`, `AgentPaneE2ETests+Perf` | Agent page scripts, screenshots, project rows |
| Unit: `ContentBlockingUnitTests`, `SiteRuleIndexUnitTests`, `TabSleepSettingUnitTests` | Site shards, the rule index, the sleep setting |
