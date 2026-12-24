# M17: Performance and Optimisation

Aere against Safari, Chrome and Zen on the same local page set, before and after the M17 passes. The passes themselves are described below: "Code size" (smaller app, same behaviour) and "Runtime performance" (what was measured inside Aere and changed).

## Cross-browser results (2026-12-04)

Final session, 01:14–02:13. Five contenders took turns inside each run: "Aere before" is the Release build of `3403a8b`, the commit before M17, and "Aere" is `main` after both passes (`7c23143`). Each did 4 runs; run 1 is a warm-up, so the table shows the median of runs 2–4 with the min–max in brackets.

| Measure | Aere before | Aere | Safari | Chrome | Zen |
|---|---|---|---|---|---|
| Cold start to first paint | 516 ms (506–581) | 460 ms (453–465) | 1261 ms (1206–1283) | 502 ms (497–872) | 1168 ms (1164–1216) |
| Article load (median of 5 tabs) | 12 ms | 12 ms (12–13) | 76 ms (74–77) | 32 ms (32–36) | 36 ms (33–39) |
| Memory, 10 tabs | 583 MB (583–584) | 581 MB (581–581) | 1156 MB (1129–1228) | 842 MB (842–862) | 2985 MB (2979–3023) |
| Memory, 30 tabs | 966 MB (964–966) | 958 MB (958–959) | 2322 MB (2251–2376) | 1343 MB (1339–1345) | 5532 MB (5472–5661) |
| Processes, 30 tabs | 35 | 35 | 49 | 36 | 21 |
| Idle CPU, 10 tabs | 5.9 % (5.9–6.0) | 5.2 % (5.2–5.3) | 8.1 % (8.0–8.4) | 4.1 % (4.0–4.2) | 10.6 % (10.2–12.8) |
| Idle CPU, 30 tabs | 8.1 % (7.9–8.1) | 6.2 % (6.2–6.3) | 10.5 % (10.4–10.8) | 4.5 % (4.5–4.8) | 23.2 % (19.8–24.0) |
| Idle energy, 10 tabs | 5.7 mW (5.6–5.9) | 5.2 mW (5.2–5.4) | 18.7 mW (18.4–19.0) | 2.6 mW (-0.8–2.6) | 27.9 mW (27.1–33.7) |
| Idle energy, 30 tabs | 7.2 mW (7.1–7.3) | 6.1 mW (5.9–6.1) | 32.5 mW (32.3–34.4) | 4.5 mW (4.2–4.5) | 82.6 mW (69.5–130.2) |
| Idle wakeups/s, 30 tabs | 361 (360–361) | 185 (177–185) | 269 (254–299) | 161 (161–163) | 185 (164–194) |
| JS + DOM workload (lower is better) | 43 ms (43–44) | 43 ms (42–43) | 47 ms (46–47) | 49 ms (49–49) | 34 ms (33–35) |

Measured runs per browser: Aere before 3, Aere 3, Safari 3, Chrome 3, Zen 3 (warm-up runs left out: 1).

Raw runs, one JSON line per browser and run: `docs/features/m17-bench-results/`. Reproduce a table with `tools/bench/summarize.py docs/features/m17-bench-results/2026-12-04-final-runs.jsonl --warmup 1` (for the baseline file, `--warmup 2`).

| Workload test (median ms) | Aere before | Aere | Safari | Chrome | Zen |
|---|---|---|---|---|---|
| domBuild | 1.0 (1.0–2.0) | 1.0 | 2.0 | 1.4 | 2.0 |
| styleLayout | 4.0 | 4.0 | 6.0 | 1.6 (1.6–1.7) | 2.0 |
| json | 4.0 | 4.0 | 4.0 | 4.9 (4.8–4.9) | 5.0 |
| regex | 4.0 | 4.0 (3.0–4.0) | 4.0 (3.0–4.0) | 4.3 | 5.0 (4.0–5.0) |
| sort | 25.0 | 25.0 | 26.0 | 32.8 (32.6–33.0) | 14.0 (14.0–15.0) |
| canvas | 5.0 | 5.0 | 5.0 | 4.2 (4.1–4.3) | 6.0 |

**In short.**
- Against Safari (the same WebKit engine), Aere uses less than half the memory at 10 and 30 tabs. It starts in about a third of the time, loads the article in 12 ms against 76, uses about 40 % less idle CPU at 30 tabs, and about a fifth of Safari's idle energy.
- Against Chrome, Aere uses about 30 % less memory, loads the article faster (12 ms against 32) and starts a little faster (460 ms against 502). Chrome still idles lower: 4.5 % CPU, 161 wakeups/s and 4.5 mW, against Aere's 6.2 %, 185 and 6.1 mW. That is the next target. Most of Aere's idle cost is the visible page's rendering path in WebKit (GPU process, front tab, layer-tree commits; see "Where idle CPU went" below), not background tabs.
- Against Zen, Aere uses about a sixth of the memory, a quarter of the idle CPU and far less energy. Zen (Firefox's SpiderMonkey) is fastest on the sort-heavy JS workload.
- What M17 changed, Aere before → after:
  - idle wakeups at 30 tabs: 361 → 185/s (−49 %);
  - idle CPU at 30 tabs: 8.1 → 6.2 % (−23 %);
  - idle CPU at 10 tabs: 5.9 → 5.2 %;
  - idle energy at 30 tabs: 7.2 → 6.1 mW;
  - cold start from a link: 516 → 460 ms (−11 %);
  - memory at 30 tabs: 966 → 958 MB;
  - page load and workload: unchanged;
  - Release binary: 11.8 → 5.5 MB.

**Code size.**

| | Before (`3403a8b`) | After (`7c23143`) |
|---|---|---|
| Swift lines in `Aere Browser/` | 41,618 | 40,925 |
| Swift files in `Aere Browser/` | 110 | 111 |
| Release binary (`Contents/MacOS`) | 11,793,056 bytes | 5,515,008 bytes (−53 %) |
| App bundle on disk | 11.4 MB | 5.5 MB |
| `"aere"` page script (every page) | 53,990 bytes | 39,208 bytes |
| Notification shim (every frame) | 10,632 bytes | 8,200 bytes |
| E2E suite | 382 tests (357 pass + 25 opt-in skips) | 386 tests (361 pass + 25 opt-in skips) |

### Baseline session (before M17 only)

Measured 22:29–23:17 the evening before, with `3403a8b` against the other three browsers. Runs 1–2 overlapped a parallel test run (a broken "is the benchmark running?" check, lesson #254), so only the clean runs 3–4 are shown. They agree with the "Aere before" column above within a few percent.

| Measure | Aere | Safari | Chrome | Zen |
|---|---|---|---|---|
| Cold start to first paint | 521 ms (516–526) | 1250 ms (1226–1274) | 674 ms (519–830) | 1148 ms (1140–1155) |
| Article load (median of 5 tabs) | 12 ms (11–12) | 75 ms | 28 ms (21–35) | 38 ms (36–41) |
| Memory, 10 tabs | 583 MB (583–583) | 1154 MB (1151–1156) | 840 MB (836–844) | 2971 MB (2937–3005) |
| Memory, 30 tabs | 966 MB (966–966) | 2343 MB (2309–2377) | 1349 MB (1345–1352) | 5556 MB (5539–5572) |
| Processes, 30 tabs | 35 | 49 | 36 | 21 |
| Idle CPU, 10 tabs | 5.9 % | 8.1 % (8.0–8.2) | 4.0 % (3.9–4.0) | 10.0 % (9.8–10.1) |
| Idle CPU, 30 tabs | 8.0 % (8.0–8.1) | 10.8 % (10.7–10.9) | 4.8 % (4.3–5.4) | 21.4 % (18.6–24.2) |
| Idle energy, 10 tabs | 5.8 mW (5.7–5.8) | 18.2 mW (17.6–18.9) | 4.0 mW (3.9–4.0) | 38.5 mW (37.1–39.9) |
| Idle energy, 30 tabs | 7.3 mW (7.2–7.4) | 33.5 mW (33.2–33.8) | 31.2 mW (5.2–57.2) | 111.8 mW (75.7–147.9) |
| Idle wakeups/s, 30 tabs | 360 (360–360) | 303 (293–312) | 160 (160–161) | 183 (162–204) |
| JS + DOM workload (lower is better) | 43 ms | 45 ms | 49 ms (49–49) | 34 ms (32–35) |

Measured runs per browser: Aere 2, Safari 2, Chrome 2, Zen 2 (warm-up runs left out: 2).

| Workload test (median ms) | Aere | Safari | Chrome | Zen |
|---|---|---|---|---|
| domBuild | 1.0 | 1.5 (1.0–2.0) | 1.3 | 2.0 |
| styleLayout | 4.0 | 6.0 | 1.6 | 2.0 |
| json | 4.0 | 4.0 | 4.8 (4.8–4.9) | 5.0 |
| regex | 4.0 | 3.5 (3.0–4.0) | 4.3 | 4.5 (4.0–5.0) |
| sort | 25.0 | 25.5 (25.0–26.0) | 32.8 | 14.0 |
| canvas | 5.0 | 4.5 (4.0–5.0) | 4.2 | 6.0 (5.0–7.0) |

### How it was measured

**Machine:** Apple M4 Pro, 48 GB, macOS 27.3 (26C5047e), on mains power and kept awake. No builds or tests ran during the measured runs: a flag file, `/tmp/aere-bench/QUIET`, held the parallel agents off. The owner's own apps stayed open, untouched (see the caveats).

**Browsers:**

| Browser | Version | Profile |
|---|---|---|
| Aere | `main` at the commit named in each table, Release configuration (optimized), built by `tools/bench/build-bench-app.sh` as a separate `.bench` copy (bundle id `com.sanskarthapa.Aere-Browser.dev.bench`, its own storage, wiped before every run by `tools/bench/cleanup-bench-app.sh`) | fresh every run |
| Safari | 27.3 | the owner's own Safari (Safari has no throwaway profile, and WebDriver needs "Allow remote automation", which was left off). The localhost pages land in its history |
| Chrome | 158.0.8127.108 | throwaway `--user-data-dir` under the output folder, `--no-first-run --no-default-browser-check --disable-sync` |
| Zen | 1.25b (Firefox based) | throwaway `-profile … -new-instance`, with a `user.js` that turns off the welcome screen, default-browser check, telemetry, updates and session restore |

**Pages:** `tools/bench/bench_server.py` serves a generated page set on `127.0.0.1` (nothing leaves the machine):

- `/launch`: a first-paint marker.
- `/article?i=N`: a news-style article, about 1,500 DOM nodes, CSS, 12 inline SVG figures and a little script.
- `/app?i=N`: a web-app-style page: a 400-row table drawn by script, a clock ticking every second and a 250 ms "live" counter (the timers real sites keep running).
- `/workload`: a JS + DOM workload (DOM build, style + layout, JSON, regex, sort, canvas), 6 rounds; the first is dropped and the medians of the other 5 are reported.

Every page reports its timings through `navigator.sendBeacon` to `/beacon`. Pages are served with `Cache-Control: no-store`.

**One run per browser** (`tools/bench/bench.py`; browsers take turns inside each run):

1. **Cold start:** launch the browser with `/launch`; the time from the launch command to that page's first contentful paint (`performance.timeOrigin + fcp`, on the same clock as the launch).
2. **10 tabs:** open 5 articles and 4 app pages, 0.6 s apart, as new tabs in the same window (Safari and Aere through `open -g -a`, Chrome and Zen through their command line). Wait for all 9 beacons, then 20 s to settle.
   - **Memory:** the sum of `phys_footprint` over every process the browser is responsible for. `tools/bench/procstat.c` walks all processes and counts one if its parent chain or its *responsible* pid (`responsibility_get_pid_responsible_for_pid`) leads to the browser; WebKit's and Chrome's helper processes are XPC services or children, so all of them are counted.
   - **Idle:** 45 s with nothing happening; CPU time (`proc_pid_rusage` v6, ticks × timebase), idle + interrupt wakeups and `ri_energy_nj` summed over the same processes, divided by the window.
3. **30 tabs:** 15 more articles and 5 more app pages; settle 20 s, memory, 45 s idle again.
4. **Workload:** open `/workload` as a new front tab and wait for its result.
5. **Quit:** SIGTERM to the browser, SIGKILL after 15 s, then 10 s before the next browser.

**Article load** is the median `loadEventEnd` of the first 5 article tabs (navigation timing, from navigation start).

### Caveats (read before quoting a number)

- **Not a "clean" machine.** The owner's own apps stayed open and were not touched. They include the owner's Zen with its own profile: 34 processes, about 7.7 GB, ~9 % CPU, separate from the benchmark's throwaway Zen, whose processes are the only Zen ones counted. Spotify's renderer was at ~140 % CPU, with audio playing, when checked at 02:13. That load was the same for every contender, and they took turns in every run, so the comparisons hold. Absolute numbers would be lower on an idle Mac, cold start and the workload most of all.
- **Safari is the owner's Safari.** It has no throwaway profile. Turning WebDriver on needs "Allow remote automation", a setting left alone. So the localhost bench pages are in Safari's history, and Safari was ended with SIGTERM after each run, so it may offer to reopen those tabs. Safari also keeps prewarmed and cached WebContent processes (49 processes at 30 tabs, against 35 for Aere). That is Safari's real behaviour, and it is counted.
- **Chrome's energy** is read from the kernel's per-process energy counter like the others, but one 10-tab window came out at −0.8 mW. The counter is unreliable for processes that start and end inside the window, so trust CPU and wakeups over mW for Chrome.
- **The workload's timer is coarse.** WebKit rounds `performance.now()` to 1 ms, so Aere's and Safari's per-test medians are whole milliseconds, and a 1 ms difference is not a result. Chrome and Zen report finer times.
- **Not measured across browsers:**
  - Tab switching would need UI automation of each browser. Inside Aere it is 1.9 ms median (`PerformanceBudgetE2ETests`).
  - Scrolling frame rate and video playback.
  - 100 tabs.
  - Public benchmarks such as Speedometer, JetStream and MotionMark: nothing was downloaded and no internet page was loaded, so the local workload stands in.
  - Arc is not installed.
- **One window, pages opened from outside the browser** (`open -g -a`, or the browser's command line). A tab opened by the user from inside the browser takes the same path in every browser after the URL arrives.

## Code size (M17 bloat pass)

Goal: a smaller app with the same behaviour. Every existing E2E test passes unchanged; one test was added
(`BrowserShellSmokeE2ETests.testCompactedPageScriptsParseAndInstall`). Full suite in slot 1 (2026-12-03, 23:31–23:41): 383 tests,
358 pass, 25 opt-in skips, 0 failures, 0 WebKit data stores left (before: 382 = 357 + 25).

### Numbers

| | Before (main at `3403a8b`) | After |
|---|---|---|
| Swift lines in `Aere Browser/` | 41,618 | 40,854 (−764, −1.8 %) |
| Swift files in `Aere Browser/` | 110 | 111 (+ `BrowserShell/SuggestionsLayer.swift`) |
| `AerePageScript.source` ("aere" world, every main frame, document start) | 53,990 bytes, 1,120 lines | 39,208 bytes, 974 lines (−27 %) |
| Notification shim template (page world, every frame) | 10,632 bytes, 254 lines | 8,200 bytes, 225 lines (−23 %; the test reads 8,201 after the `bake: nil` substitution) |

Script sizes are the UTF-8 bytes of the strings handed to `WKUserScript` (the spliced
`AerePageScript.source` with the password, address and translation parts; the shim before its per-tab
`__BAKED__` / `__HANDLER__` substitution). The test above prints the live values (`M17-METRIC script=aere bytes=39208 lines=974`,
`M17-METRIC script=notifications bytes=8201 lines=225`).

### 1. Dead code removed

Each name was grepped across the app, both test targets and `tools/` (the icon generator compiles
`AereBrowserMarkGeometry.swift`, so `linePath`, `squareBox` and `ditherCell` stay; `swiftc -typecheck` of the
generator and the geometry file still passes). Framework overrides, delegate methods, `@objc` targets and
anything reached by string were kept.

- `Design/ScribblePen.swift`: the SwiftUI shapes nothing drew — `ScribbleLoop`, `ScribbleCheckShape`,
  `ScribbleCrossShape`, `ScribbleWobblyLine`, `ScribbleArrowShape`, `ScribbleCursiveShape`, then (once their last
  users went) `ScribbleRoughRect`, `ScribbleUnderlineShape`, `ScribbleZigzag`. The `ScribblePen` path functions
  behind them stay: AppKit views and onboarding draw with them.
- `Design/ScribbleControls.swift`: the SwiftUI `SpaceBezel`, `AccessibilityAnchor`, `ScribbleButtonStyle`,
  `ScribbleSectionHeader` (the AppKit `SpaceBezelView`, `ScribbleNSButton` and `ScribbleActionButton` stay).
- `Design/ScribbleMotion.swift`: `ScribbleTimeline`/`ScribbleClock`, `ScribbleBoil`, the redraw transition
  (`ScribbleRedrawTransition`, `ScribbleWipeShape`, `.scribbleRedraw`), the pop effect (`ScribblePopEffect`,
  `ScribbleBurstTicks`, `.scribblePop`), `ScribbleEase.easeIn`, `.pen`, `.pop`. Only the easing functions the drawn
  mark uses are left.
- `Design/ScribbleTextures.swift`: `.scribbleCard()` + `ScribbleCardModifier`, `ScribbleCheckerShadow`,
  `checkerPaint`. `Design/AereTheme.swift`: `aereHandFont`, `aereHeadingFont`, `handFont`, `headingFont`.
- `Design/ScribbleIcons.swift`: the `zap` glyph (no view drew it; "zap" is only a Command Bar keyword).
- `Design/AereBrowserMark.swift`: `BrowserUntangleIndicator`. `BrowserShell/StartPageView.swift`: `AppKitLabelField`.
- Members: `AereStore.openWaiting` (its comment named a caller that no longer exists), `storedDataStoreIDs`,
  `SQLiteConnection.isOpen`, `ExtensionRecord.hasAnsweredPermissions`, `TabPrompt.isResolved`,
  `WebKitTabEngine.cachedProfileIDs`, `SidebarView.setTabs`, `AddressesCard.EditorField.isWide`,
  `KeyCombo.spokenDescription` + `namedSpoken`, `OnboardingImportPanel.chosenProfileID`,
  `OnboardingCustomizePanel.keyViews`, `OnboardingScene.isStory` / `isInteractive`,
  `OnboardingTimeline.restTime` / `restartScene`, and an unused `Logger` (plus its `import os`) in
  `PasswordManager`.

### 2. One suggestion card for passwords and addresses

`PasswordSuggestionsLayer/Card/RowView` and `AddressSuggestionsLayer/Card/RowView` were near copies. They are now
`SuggestionsLayer<Kind>`, `SuggestionsCard<Kind>` and `SuggestionRowView<Kind>` in
`BrowserShell/SuggestionsLayer.swift`; a `SuggestionCardKind` (`PasswordSuggestionKind`, `AddressSuggestionKind`)
supplies identifiers, row height, card widths (220–320 / 250–340), `maxRows` (6), the header ("Saved for <host>" /
"Fill address"), the row content (title, optional detail line, accessibility value, glyph, glyph seed) and
`showsSameRows` + `rearmsWhenRowsChange`:

- passwords keep their rule: a reused card is re-shown when the logins change, and the 0.5 s click guard restarts
  only when it was hidden or moved (#132);
- addresses keep theirs: other addresses, another field kind or another focus/document (#174) re-show it *and*
  restart the guard.

The old names are typealiases (`PasswordSuggestionsLayer = SuggestionsLayer<PasswordSuggestionKind>`, …), and
`row.login` / `row.address` are kept as constrained extensions, so no test changed. Identifiers, labels and values,
≤ 6 rows, keyboard highlight, dismissal, placement next to the field, drawing and hit testing are as before. A
password row still has no detail label at all (`detail: nil`); an address row always has one.

Around it: the page pane's two `set…Suggestions` functions share `place(_:in:configure:)`, the window's two key
handlers are one generic `handleSuggestionKey(_:in:)`, and the "click elsewhere closes it" check is
`SuggestionsLayer.dismissUnlessHit(by:)`.

Not merged (they differ more than they match): `PasswordsCard` / `AddressesCard` (search + exceptions vs. an
editor), their row views, `PasswordSaveOffer` / `AddressSaveOffer` (different answers, redaction and messages).

### 3. Smaller injected page script

- **Shared prelude.** `AerePageScript` now defines, once, before the password part: `visible`, `inViewport`,
  `rectOf`, `isTextLike`, `fieldFocus(prefix, onScreen)` (the focused-field tracker: `focusout` → `<prefix>FieldBlur`,
  Esc → `<prefix>FieldKey`, scroll/resize → `<prefix>FieldMoved` or a blur, numbered by `focus.seq`) and
  `submissions(report)` (`send` / `watch` with the 150 ms check, the 10 s window and the 3 s `pagehide` rule). Each
  part keeps its own `seen` / `onScreen` (the address part's is stricter: opacity filters, clip paths, readable
  text, #172), its own `focusin` / `mousedown` handlers, its dedupe and messages. Message kinds and fields are
  unchanged. Each part calls the factories where its own listeners used to be registered, so for one event the
  password listener still runs before the address one.
- **Compaction.** `AerePageScript.compact(_:)` drops leading indentation, blank lines and whole-line `//`
  comments, once per launch (`static let source = compact(…)`, and the shim's `template`). Nothing else changes —
  end-of-line comments, strings and regexes are left alone. A line inside a multi-line template literal would be
  string content, so a script whose kept lines contain a backtick is returned unchanged; none of Aere's scripts has one
  (backticks appear only in whole-line comments, which go; #252), and the
  new test checks that, that no compacted line starts with whitespace or `//`, that every part installed
  (`__aereInstalled`, `__aerePasswords`, `__aereAddresses`, `__aereTranslate`, `__aereMedia`) and that the shim
  ran in the page world (`typeof Notification` "function", `window.webkit` undefined). The shim's logic is untouched.

### 4. Other duplicates

- `SpaceBackdrop.drawSpaceDisc` draws a Space's disc (blend or theme face + ink loop) for the sidebar's Space dot
  and the swipe card (line widths 1.3 / 1.5 as before).

Left alone on purpose:

- The 58 identical `viewDidChangeEffectiveAppearance { needsDisplay = true }` overrides (and 6 identical
  `updateTrackingAreas`). AppKit probably redraws on appearance changes anyway, but removing them changes behaviour
  in ways the suite can't fully prove (programmatic `appearance` on the sidebar / header for Space colour modes), and
  sharing an override needs a common superclass the views don't have.
- Per-file card drawing (shadow + face + outline with different radii, wobble and seeds): folding them into
  `ScribbleCardPainter` would change pixels unless every parameter is threaded through.
- `SafeZip.u16/u32` vs `ExtensionPackage.uint32`: a few lines over different buffer types.

## Runtime performance (M17 perf pass)

Branch `m17-perf`. What was measured, what changed and why, with before/after numbers. Lessons #260–#269 in
`docs/bugs-and-lessons.md`.

### How it was measured

- **Builds.** "Before" is the baseline bench app (main at `3403a8b`, `tools/bench/build-bench-app.sh`:
  Release configuration, bundle id `com.sanskarthapa.Aere-Browser.dev.bench`). "After" is the same script on this
  branch. Both are optimized builds with their own storage, wiped by `tools/bench/cleanup-bench-app.sh` between runs.
- **Idle probe.** A small driver around `tools/bench/bench.py`'s `Bench` class (not committed) launches the app
  with `/launch`, opens the bench's 29 pages (20 articles, 9 "dashboard" `/app` pages with a 1 s clock and a 250 ms
  counter) the way `bench.py` does, waits 20 s, then diffs `procstat` twice over 30 s windows, per process.
- **Cold start A/B.** Same driver: wipe the bench data, launch (first launch, creates the store), quit, launch again
  (second launch: one restored window + the link), quit; baseline and branch alternated, 6 pairs. The number is the
  bench's: from `open` to the `/launch` page's first contentful paint.
- **Where launch time goes.** A throwaway build with timestamps written at each launch step (never committed),
  because `xcrun xctrace record --launch` hung on the GUI app (lesson #265).
- Tab switch: `PerformanceBudgetE2ETests` (Debug build, test host).

### Where idle CPU went (30 tabs, before)

| Process | CPU | Notes |
|---|---|---|
| WebKit GPU | 2.5 % | painting the visible page (the front `/app` page's 250 ms counter) |
| Front tab's WebContent | 2.0 % | the visible page itself |
| Aere app process | 1.56 % | see below |
| 8 background `/app` WebContent | 0.16 % each | 1 s + 250 ms timers, throttled to 1 s by WebKit |
| 20 background articles + launch page | 0.00 % | |
| Total | 7.2–7.4 %, 351 wakeups/s | |

- **Background tabs are hidden from WebKit.** Only the selected tab's web view is in a window (`TabPaneView`
  detaches the previous tab's view; there is no off-screen container). Confirmed per process: background articles use
  0.00 %, background dashboards 0.16 % (WebKit's hidden-page timer throttling aligns their timers to 1 s). Now
  asserted by `testBackgroundTabsAreOutOfTheWindowAndTheAppIdles`. `WebKitTab.ignoreWindowOcclusion` is only
  applied under `isNonIntrusiveTesting`, never in the bench or Release app.
- **The app process's 1.56 % is WebKit, not Aere.** `sample <pid> 10` at 30 idle tabs found no Aere frame at all
  (no sidebar, `ObservationLoop`, KVO, timer or display-link work). The main thread was busy in ~0.6 % of samples,
  all `RemoteLayerTreeDrawingAreaProxy::commitLayerTree` (the visible page's 4 Hz updates) and Core Animation
  commits. The rest is ~130 `CVDisplayLink` threads per 10 s: WebKit starts its display link for each rendering
  update and stops it ~170 ms later, and every start creates a thread (lesson #262). Safari's UI process runs the
  same WebKit code.

### Changes

1. **Background tabs' timers back off the longer they stay hidden** (`WebKitTabEngine.enableHiddenPageTimerBackoff`,
   applied in `makeConfiguration`). WKPreferences' private `_hiddenPageDOMTimerThrottlingAutoIncreases` is off in
   WKWebView (default `false`, read at runtime) and on in Safari. With it, a hidden page's DOM timer alignment grows
   past 1 s while it stays hidden (WebKit caps it by the number of such pages); a page shown again runs normally at
   once, and pages playing audio are never throttled. Guarded with `responds(to:)` like the PiP preference.

   | 30 tabs, idle | Before | After |
   |---|---|---|
   | Background `/app` WebContent | 0.16 % each | 0.01–0.06 % each |
   | Aere app process | 1.56 % | 0.74–0.92 % (fewer timer-driven IPC wake-ups from background pages) |
   | Total CPU, pair 1 (23:20) | 7.2–7.4 % | 5.4–6.8 % |
   | Wakeups/s, pair 1 | 351–352 | 201–225 |
   | Total CPU, pair 2 (23:40, busier machine) | 9.1–9.6 % | 6.2–6.8 % |
   | Wakeups/s, pair 2 | 451 | 175–179 |
   | Footprint, all processes | 973–1074 MB | 965–1004 MB (no change beyond noise) |

   What is left is the visible page (GPU + its WebContent, ~4.5 %) and WebKit's UI-side commits for it.

2. **Sidebar rows' loading marks are still unless the tab loads** (`TabRowView.apply`, lesson #260). Every row was
   built with its hidden loading mark in `.working` mode, so `AereBrowserMarkView` kept a display link per row
   (the view only checks the window and occlusion, not `isHidden`). In the Release app AppKit apparently didn't fire
   them for hidden views (the sample shows no `tick`), so this is a correctness fix more than a measured CPU win;
   under the test host (where marks animate even when occluded) all 20 rows of the budget test held one.

3. **Launching from a link paints it sooner.** Timestamps showed: process launch to `applicationWillFinishLaunching`
   ~225 ms (system + dyld), → `applicationDidFinishLaunching` ~45 ms, store + workspace + services ~15 ms, first
   window ~25 ms, then the link's `load` → the page's navigation start ~160–175 ms (a new WebContent process) → first
   paint ~10 ms. Two fixes:
   - **The previous selection no longer loads first** (lesson #264). A window opened for links
     (`openBrowserWindow(urls:)`) used to wake the Space's previously selected tab in `BrowserWindowController.init`
     before selecting the link's tab, and restored windows woke their selection in `applyRestored` — so the old page
     took the first web process and loaded alongside (in the bench's later runs: the JS workload page). Now
     `BrowserWindowController(…, wakesSelection: false)` / `applyRestored(_:wakesSelection: false)` /
     `restoreWindows(_:wakesSelections: false)` show the selection unloaded; `launch()` calls `wakeSelection()` on
     the restored windows 0.5 s after the links started (`deferredRestoreWakeDelay`). Without links nothing changes.
   - **A web process is prewarmed while the app launches** (`WebKitTabEngine.prewarmWebProcess()`, called first
     thing in `applicationWillFinishLaunching`, real launches only — never the XCTest host or `--ui-testing`).
     WKProcessPool's private `_warmInitialProcess` on a new pool, guarded with `responds(to:)`; the first web view
     `makeConfiguration` builds afterwards takes that pool (`prewarmedPool`, used once), later tabs keep their own pools
     as before. A fresh `WKWebViewConfiguration` carries its own WKProcessPool object, and a process prewarmed through
     one pool object was not handed to a web view on another (`_hasPrewarmedWebProcess` read 0 there, 1 on the same
     pool; lesson #263). The call costs ~30 ms on the main thread, but that WebKit set-up was otherwise paid by the
     first web view (its creation went from ~17 ms to ~4 ms). A launch with one link ends with one WebContent process
     (the prewarmed one is used, not left over).
   - **Tried first: one pool for every tab.** Cold start was best with it (below), but the full suite then failed
     three tests: the password suggestions card was placed at y = 0 in a relaunched session, and two crash tests saw
     the crash card stay after a reload, in the full run only. Pool-wide sharing changes how WebKit reuses processes
     across web views (after a crash, across test sessions), so only the launch's first web view shares the
     prewarmed pool now, and the suite runs exactly as before (the XCTest host never prewarms).

   | Cold start to first paint (median of 6, alternated) | Before | After |
   |---|---|---|
   | First launch (no store yet), one pool for every tab (not kept) | 461 ms | 419 ms |
   | Second launch (one restored window + the link), one pool for every tab (not kept) | 508 ms | 424 ms |
   | First launch, as committed (prewarmed pool for the first web view only) | 438 ms | 428 ms |
   | Second launch, as committed | 482 ms | 448 ms |

   (The two "before" rows differ by machine load at the time; each pair was measured together, alternating.)

4. **Release build settings** (app target, Release only): `DEAD_CODE_STRIPPING = YES`, `DEPLOYMENT_POSTPROCESSING =
   YES`, `STRIP_INSTALLED_PRODUCT = YES` (strip style "all", the app default). The dSYM is still generated before the
   strip (`DEBUG_INFORMATION_FORMAT = dwarf-with-dsym`, 18 MB next to the app in the build products). Debug is not
   stripped (the E2E target links against the app with `BUNDLE_LOADER`, and `@testable` needs its symbols).
   `tools/make-aere-browser-dmg.sh` needs no change (it signs and verifies after the build; signing happens after
   stripping).

   | Release binary (arm64) | Before | After |
   |---|---|---|
   | `Contents/MacOS/…` | 11,793,056 bytes | 5,547,104 bytes |
   | Symbols (`nm \| wc -l`) | 44,898 | 1,522 |
   | Cold start (median of 6, same launch) | 506 ms | 498 ms (no measurable change) |

   After merging main's bloat pass the stripped bench binary is 5,515,008 bytes.

### The cross-browser bench, Aere only (2026-12-04 00:18–00:34)

`tools/bench/bench.py --browsers aere --runs 3` (run 1 warm-up), this branch after merging main (with the bloat pass)
and then the baseline bench app, back to back on a quiet machine; `tools/bench/summarize.py`:

| Measure | Baseline (main `3403a8b`) | This branch |
|---|---|---|
| Cold start to first paint | 484 ms (456–511) | 486 ms (482–491) |
| Article load (median of 5 tabs) | 12 ms | 12 ms |
| Memory, 10 / 30 tabs | 583 / 965 MB | 579 / 957 MB |
| Idle CPU, 10 tabs | 6.6 % (5.9–7.3) | 6.4 % (6.4–6.5) |
| Idle CPU, 30 tabs | 8.8 % (7.9–9.7) | 7.7 % (7.7–7.7) |
| Idle energy, 10 / 30 tabs | 6.0 / 7.6 mW | 6.1 / 6.8 mW |
| Idle wakeups/s, 30 tabs | 360 | 182 (178–186) |
| JS + DOM workload | 42 ms | 46 ms (sort 27.5 vs 24.5 ms; the workload tab is in front and untouched by these changes — noise of 2 runs) |

- The bench's cold start didn't move: in its runs 2–3 the app relaunches into a Space with ~31 unloaded tabs (the
  session's window isn't saved on SIGTERM, so `openBrowserWindow(urls:)` builds the window). Launch timestamps in that
  state: process start → `applicationWillFinishLaunching` 230–250 ms (system, dyld, SwiftUI), → `didFinishLaunching`
  ~75 ms (SwiftUI's menus and Settings scene ~45 ms + the prewarm ~30 ms), store + window with 31 rows ~30 ms, the
  link's `load` → navigation start ~100 ms (was 160–175 ms without the prewarmed process), first paint ~10 ms. What
  is left is mostly before Aere's first line runs.

### Tab switch and per-tab cost (no change needed)

- `testTabSwitchLatency` (20 loaded tabs, 40 switches, `selectTab` → layout → `displayIfNeeded`, Debug build):
  median 1.9–2.0 ms, max 6–9 ms. The sidebar reuses rows by tab identity and only re-lays out; nothing worth removing.
  Budget: median < 250 ms.
- `testBackgroundTabsAreOutOfTheWindowAndTheAppIdles`: app-process CPU over 3 s idle with 20 tabs, Debug test host
  (includes XCTest and the fixture server): 1.2–1.4 %. Budget < 25 %.
- App process footprint: ~179–187 MB at 30 tabs in both builds (and ~178–181 MB in the M7 test with 30 tabs,
  ~178 MB after 29 hibernate), so it barely grows per tab; per-tab memory is in the WebContent processes.

### Tried, not kept

- `xcrun xctrace record --template 'Time Profiler' --launch` on the bench app: hung past its time limit (lesson #265);
  replaced by launch timestamps.
- Prewarming through a pool no web view used: no gain (the process went unused; medians 445–506 ms).
- One WKProcessPool for every tab: best cold start, but three suite failures (see change 3).
- Lowering the visible page's cost (GPU + front WebContent + UI-side commits, ~5 % with a 4 Hz counter on screen) is
  WebKit's rendering path; WKPreferences has no public frame-rate knob for it, so it was left alone.

### Tests

`Aere BrowserE2ETests/Suite/PerformanceBudgetE2ETests.swift` (3 tests, `M17-METRIC` lines): tab switch latency;
background tabs out of the window + no ticking marks + app idle; windows opened or restored for links don't load the
old selection first.

## Runtime performance, pass 2

Branch `m17-perf2` (from `main` at `455d991`). Same tools as pass 1 (`tools/bench/`, an isolated Release
"bench" build per variant, `procstat` per process), plus a throwaway probe driver (not committed) that launches one
build with one page or a tab set and prints per-process CPU, wakeups (idle + interrupt), energy and footprint over
two windows. Machine: the same M4 Pro, built-in 120 Hz Liquid Retina XDR display (ProMotion), on mains power; the
owner's apps open as in pass 1. Lessons #270–#279 in `docs/bugs-and-lessons.md`.

### 1. Pages render at the display's refresh rate (up to 120 Hz)

**Before.** WKWebView renders pages near 60 fps on a 120 Hz display: WebKit's internal feature
`PreferPageRenderingUpdatesNear60FPSEnabled` ("Prefer Page Rendering Updates near 60fps", default on in WKWebView
and in Safari) divides the display's rate down to about 60 Hz for page rendering updates (requestAnimationFrame,
CSS and Web Animations, painting). Measured with the bench's new `/raf` page (requestAnimationFrame callbacks over
4 s after a 1 s warm-up, then a programmatic smooth scroll, scroll events per second): Aere `main` 60.0 Hz, a
minimal WKWebView host 60 Hz.

**Change.** `WebKitTabEngine.setMatchesDisplayRefreshRate(_:in:)` turns that feature off for every new web view
(`makeConfiguration`, next to the other guarded private preferences): the `_WKFeature` is looked up once by key in
WKPreferences' private `_features` list and set with `_setEnabled:forFeature:` (both guarded with `responds(to:)`;
a WebKit without the key or the selector is left alone). WebKit then runs page rendering updates at the rate of the
display the window is on — 120 Hz on ProMotion, 60 Hz on a 60 Hz display (WebKit follows the window's display;
only the built-in display was available, so a window moved to a 60 Hz external display is **untested**).
`WebAnimationsCustomFrameRateEnabled` (per-animation `frameRate` for Web Animations, off) was looked at and left off:
it isn't needed for full-rate rendering.

**Setting.** Settings ▸ General ▸ "Match the display's refresh rate (up to 120 Hz)" (`aere.settings.refreshRateToggle`,
`AereSettings.matchDisplayRefreshRate`, key `aere.rendering.matchDisplayRefreshRate`, absent = on). A change reaches
open tabs' preferences at once (`refreshRatePreferenceDidChange`, from the app controller's settings observer, only
when this value changed), but WebKit reads it when a page's display link is set up: new web views use it at once, an
open background tab the next time it is shown; **the page on screen keeps its rate until it is hidden and shown
again — a reload alone doesn't change it** (test host, 120 Hz display: new tab on 120.0 Hz, new tab off 60.0 Hz, an
open tab switched off then shown 60.0 Hz, switched back on then shown 120.1 Hz).

| `/raf` page, bench app, 120 Hz display | Before (`main`) | Switch on (default) | Switch off |
|---|---|---|---|
| requestAnimationFrame | 60.0 Hz | 120 Hz | 60 Hz |
| Programmatic smooth scroll, scroll events/s | ~60 | 122–123 | 61.5 |

Trackpad scrolling is done by WebKit's UI-side scrolling tree and isn't visible to a page, so it wasn't measured;
the page-side scroll events (and anything a page draws while scrolling: sticky headers, rAF-driven effects) follow
the rate above.

**Cost** (same bench build, switch on vs off by launch argument, alternated, 2 repetitions × 2 windows of 20 s each,
one visible page in a 1240 × 800 window; per-process sums):

| Visible page | Switch on (120 Hz) | Switch off (60 Hz) |
|---|---|---|
| `/app` (a 250 ms counter and a 1 s clock): CPU | 5.0–5.1 % | 5.0–5.2 % (one window 5.75 %) |
| `/app`: energy | 5.2–5.4 mW | 5.2–5.9 mW |
| `/app`: wakeups/s | 140–141 | 139–143 |
| `/anim` (60 CSS-animated boxes + a canvas redrawn every frame): CPU | 44.1 % / 55.8–56.3 % | 24.6–24.7 % / 34.9–35.1 % |
| `/anim`: energy | 47.0–47.1 / 50.5–50.8 mW | 29.5–30.3 / 28.3–28.7 mW |
| `/anim`: wakeups/s | 457–474 | 298–307 |
| 30 tabs, an article in front (29 background tabs): CPU | 0.72–0.90 % | 0.68–0.88 % |
| 30 tabs: wakeups/s | 50–61 | 48–60 |
| 30 tabs: energy | 0.30–0.38 mW | 0.28–0.37 mW |

(`/anim` pairs: repetition 1 / repetition 2; the machine was busier during the second.)

- A page that only updates now and then (`/app`) costs the same: its updates aren't frame-bound.
- A page that animates continuously renders twice the frames and costs about 1.6–1.8× the CPU and energy (UI
  process, GPU process and its web process all scale). That is what 120 Hz means; Safari's own default keeps
  pages near 60 fps for that reason. The switch is there for anyone who prefers the battery.
- Background tabs don't change (hidden pages get no rendering updates either way).
- Tests: `SettingsAuditE2ETests.testRefreshRateSwitchReachesWebViewsAndPersists` (on by default, the switch reaches the
  open page's and the next tab's preferences, survives a relaunch) and
  `PerformanceBudgetE2ETests.testRefreshRateSettingReachesWebViewsAndRAFRate` (asserts the preference, prints
  `M17-METRIC raf: newOn=… newOff=… openOnThenOff=… openOffThenOn=… screenMaxFPS=…`; the rates aren't asserted because
  the test host's windows are ordered back and the display may be 60 Hz).

### 2. Unloading background tabs under memory pressure

**Before.** Background tabs were unloaded only by the hibernation timer (30 min idle by default). With many tabs
open and the Mac short of memory, every loaded tab kept its web process until then: 30 tabs cost 813 MB, 598 MB
of it in 31 web processes (bench app, an article in front).

**Change.** `MemoryPressureUnloader` (`Features/Workspace/MemoryPressure.swift`, owned by `AereAppController`, on
by default, no setting) listens to macOS's memory-pressure notifications (`DispatchSource.makeMemoryPressureSource`
with `.normal`, `.warning`, `.critical` on the main queue) and does nothing else: no polling, no timers while the
pressure is normal.

- **Warning:** unloads 25 % of the eligible tabs (rounded up, at least one) at once; **critical:** 50 %. While the
  pressure lasts another batch follows every 30 s (warning) or 10 s (critical); each follow-up reads the level again
  (`kern.memorystatus_vm_pressure_level`), and a return to normal stops it.
- **Order:** least recently used first (`SidebarItem.lastActiveAt`), across every open workspace — the profile
  windows and every incognito window.
- **How:** the hibernation path (`Workspace.unloadForMemoryPressure` → the same `hibernate` as the timer's sweep):
  the web view is freed, its interaction state (back/forward list, scroll position) kept — in SQLite for persistent
  tabs, in memory for incognito ones, as hibernation already does — and the tab loads the same page when it is
  shown again.
- **Never unloaded** (`Workspace.memoryPressureCandidates` + `mayUnloadUnderPressure`, then the tab's own
  `checkCanHibernate`, then everything checked again after that asynchronous answer):
  - a tab shown in a window: the selected tab of any window, every pane of a shown Split View; Peek and Little Arc
    tabs have no sidebar item and are never candidates;
  - a tab with an open JS dialog or permission prompt (notification requests included);
  - a tab with a password or address save banner waiting for an answer;
  - a tab playing audio, playing media or in picture in picture (`TabWebState`), and one WebKit reports as playing
    or capturing camera / microphone (`checkCanHibernate`);
  - tabs that aren't loaded (nothing to free), folders and Easels.
- **Tests never cause real pressure.** Under the XCTest host and `--ui-testing` the source is a
  `SimulatedMemoryPressureSource` that only a test drives (`simulate(.warning)` …); real pressure on the test Mac
  never unloads a test's tabs. `relaunchSession` resets the unloader.

**Effect** (bench app, 30 tabs, 29 background tabs unloaded through the same path — measured with
`--hibernation-threshold-seconds=40`, since real pressure can't be caused on purpose here): 427 MB in all, one web
process (103 MB, the visible tab), app process 176 MB, instead of 813 MB with 31 web processes. Each unloaded tab
gives back its whole web process (~15–20 MB for these pages, far more for real sites).

Tests (`MemoryPressureSmokeE2ETests`, 4): batch sizes; warning then critical then normal on 8 tabs with a set
recency order (the right tabs go, least recently used first; an unloaded tab's web process ends; nothing more after
normal; the tab loads its page again when selected); split panes, a JS alert, a password and an address save offer
and a playing tab stay loaded while a plain background tab goes, and they go once they're no longer busy; incognito
windows' background tabs are unloaded too.

### 3. The window's own memory: no window-sized bitmaps for edge decorations

**Before.** The app process (not the web processes) held ~161 MB with one tab and ~183 MB at 30 tabs; at 100 tabs
226 MB, of which `vmmap` put 119 MB under **CoreAnimation**. A throwaway test walked the window's layer tree and
listed every layer with contents: window-sized backing stores (1240 × 800 pt at 2× ≈ 15 MB each, plus AppKit's
content layer) for views that only paint near their edges — the Space bezel (an 8 pt ring), the page card's checker
shadow and face, the card's ink outline, the hidden Split View container (still holding its bitmap) — and a
sidebar-sized one for the usually hidden drop indicator. A layer-backed view that overrides `draw(_:)` gets a bitmap
the size of its bounds, however little of it is painted (lesson #272).

**Change.**
- `Design/EdgeStripsView.swift`: four thin subviews along a host's edges (`depth` points in, `outset` points out)
  that draw the host's artwork in its coordinates, each clipped to itself, so the pixels are the ones the full-size
  view drew. Used by `SpaceBezelView` (ring, inner stroke, swipe preview), `WebViewHostContainerView` (checker shadow
  + card face along the edges) and `CardOutlineView` (the rough ink outline, `outset: 8` for its wobble and closing
  stroke).
- The card face inside the strips is `CardClipView`'s layer `backgroundColor` (`wantsUpdateLayer`; it already clipped
  the page to the rounded corners), and so is the Split View container's colour between panes. Their `draw(_:)`
  stays for `cacheDisplay` snapshots (which ignore layer masks, so the clip view fills a rounded rect).
- `SidebarDropIndicatorView` returns `wantsUpdateLayer = true` (no contents) while it shows no mark.

| App process (bench app, article in front, 1240 × 800 window) | Before | After |
|---|---|---|
| 1 tab, footprint (4 runs each) | 161 MB | 107–108 MB |
| 1 tab, all processes | 246–247 MB | 192–193 MB |
| 30 tabs, footprint | 183 MB | 131 MB |
| 30 tabs, `vmmap` CoreAnimation | 119.7 MB | 69.4 MB |
| 100 tabs, footprint (probe, one run each) | 226 MB | 172 MB |
| Idle CPU of the app process, 1 tab | 0.01–0.13 % | 0.01–0.12 % |

(The 30-tab web process totals of those two runs, 785 and 888 MB, moved with the machine — other test runs
were running — not with this change; the app process doesn't depend on them.)

**Checking it looks the same.** Screen capture needs a permission the test runner doesn't have, so the throwaway test
rendered the window's real layer tree (`CALayer.render(in:)`) before and after: the card, its outline, shadow and
the bezel are pixel-identical; the only differences are in the sidebar (loading marks, fixture port numbers) and
page text with port numbers, which differ between any two runs. The first version of the strips clipped the
outline's overhang at the card's top-left corner; the layer render showed it, `outset` fixed it. The 59 tests of the
layout, Space colour, swipe, split, Peek and drag-and-drop classes pass, and their snapshots differ from the old ones
only in those run-to-run places.

**Left:** the root view's paper and the sidebar's own paper (with a content layer AppKit sizes to the window) are
still drawn bitmaps (~30 MB); the paper is a texture (and a Space colour blend), so it would need a tiled layer to go,
which wasn't tried. Resizing the window redraws four strips instead of one big view.

### 4. Memory at scale (30 / 60 / 100 tabs) — measured on a busy machine

`bench.py --max-tabs 60|100` (new) keeps opening tabs after the workload step in the same 2 : 1 article / dashboard
mix and records memory and a 45 s idle window at 60 and 100 tabs; `summarize.py` prints those rows; `--aere-args`
passes launch arguments to both Aere builds; `procstat` now reports idle + interrupt wakeups and energy per process.

| `bench.py --runs 1 --max-tabs 100`, all processes | `main` (morning, quieter) | this branch (afternoon, two other test runs) |
|---|---|---|
| Memory, 10 / 30 tabs | 580 / 960 MB | 558 / 1,075 MB |
| Memory, 60 / 100 tabs | 1,402 / 2,236 MB | 1,829 / 3,122 MB |
| Processes, 100 tabs | 106 | 106 |
| Idle CPU, 30 / 100 tabs | 6.2 / 9.0 % | 6.2 / 12.4 % |
| Idle wakeups/s, 100 tabs | 272 | 974 |

These two runs are **not comparable**: `main` itself, probed again in the afternoon with 100 tabs, used 3,190–3,201 MB
and 905–940 wakeups/s (instead of 2,236 MB / 272 in the morning); the web processes' memory and wakeups moved with
the machine's load. What does hold across runs is the app process: 226 MB (`main`) → 172 MB (this branch) at 100
tabs (section 3). The same afternoon probe showed this branch with the refresh-rate switch on 2,750–2,764 MB / 651–694
wakeups/s and off 2,312–2,324 MB / 313–359 wakeups/s at 100 tabs; at 30 tabs on a quieter machine on and off were the
same (section 1), so this is probably noise, but it is **unverified** and the first thing the quiet run must settle.

**For the quiet benchmark window** (nobody building or testing; both apps built first, then the run):

```sh
# from the main worktree, then from this branch's worktree
AERE_BENCH_DD=/tmp/aere-bench-dd-main tools/bench/build-bench-app.sh /tmp/aere-bench/main-app
AERE_BENCH_DD=/tmp/aere-bench-dd-perf2 tools/bench/build-bench-app.sh /tmp/aere-bench/perf2-app
# from this branch's worktree (its bench.py has --max-tabs)
python3 -I -B tools/bench/bench.py --aere-base-app "/tmp/aere-bench/main-app/Aere Browser Dev.app" \
  --aere-app "/tmp/aere-bench/perf2-app/Aere Browser Dev.app" --browsers aerebase,aere --runs 4 --max-tabs 100 \
  --out /tmp/aere-bench/perf2-scale
python3 -I -B tools/bench/summarize.py /tmp/aere-bench/perf2-scale --warmup 1
# the same with the refresh-rate switch off, to settle the 100-tab question above
python3 -I -B tools/bench/bench.py --aere-app "/tmp/aere-bench/perf2-app/Aere Browser Dev.app" --browsers aere \
  --runs 4 --max-tabs 100 --aere-args '-aere.rendering.matchDisplayRefreshRate <false/>' --out /tmp/aere-bench/perf2-scale-60hz
tools/bench/cleanup-bench-app.sh
```

### 5. Injected scripts on an iframe-heavy page (no change)

Only one of Aere's scripts runs in every frame: the M12e `Notification` shim (page world, document start; it must, so
same-origin iframes share the top window's object). `AerePageScript` (passwords, addresses, translation, media,
context menu) and the Boost scripts are main-frame only; content blocking is a compiled rule list, not a script. The
bench's new `/frames?n=20&rounds=6` page adds 20 iframes (half cross-origin through `localhost`), waits for every
`load`, removes them, six times, and reports the median round:

| `/frames`, 20 iframes per round, median of 6 rounds | Minimal WKWebView host | Aere |
|---|---|---|
| Run 1 / 2 / 3 | 33 / 33 / 34 ms | 34 / 36 / 35 ms |

At most ~2 ms per 20 frames (≤ 0.1 ms a frame), on a loaded machine (load average 14) where the rounds themselves
spread 25–40 ms. Nothing to split.

### 6. Cold start: linked frameworks and initialisers (no change)

The binary links Foundation, AppKit, WebKit and also CryptoKit, ImageIO, LocalAuthentication, MediaPlayer,
NaturalLanguage, PDFKit, QuartzCore, Security, SwiftUI, Translation, UserNotifications, libsqlite3 and
libcompression. A C program that only measures time from process start to `main` (40 launches each, warm cache):

| Linked (forced with `-needed_framework`) | Time to `main`, median (p10–p90) |
|---|---|
| nothing | 1.8 ms (1.6–2.2) |
| Foundation + AppKit + WebKit | 3.2 ms (3.0–3.9) |
| Aere's full list | 4.0 ms (3.6–4.7) |

The frameworks beyond AppKit + WebKit cost ~0.7 ms of a ~460 ms cold start, so lazy loading them isn't worth it. The
Release binary has one static initialiser (`__init_offsets`, 4 bytes). The rest of launch (SwiftUI's `App`/`Settings`
scene set-up, ~45 ms, and the first web process) was covered in pass 1.

### Tests and results (pass 2)

- Full suite (slot 2, 2026-12-04 11:01–11:12): 392 tests, 367 pass + 25 opt-in skips, 0 failures; 0 WebKit data
  stores left.
- New: `MemoryPressureSmokeE2ETests` (4), `SettingsAuditE2ETests.testRefreshRateSwitchReachesWebViewsAndPersists`,
  `PerformanceBudgetE2ETests.testRefreshRateSettingReachesWebViewsAndRAFRate` (`M17-METRIC raf: …`).
- Tried, not kept / not needed: a throwaway minimal WKWebView host showed Aere's window adds no measurable cost to a
  visible page (the remaining gap to Chrome is WebKit's rendering path); `WebAnimationsCustomFrameRateEnabled` isn't
  needed for full-rate rendering; the iframe and cold-start checks above found nothing worth changing.

## 2026-12-09: after the overnight optimization round

`bench.py`, 4 runs per browser, 1 warm-up dropped (raw: `m17-bench-results/2026-12-09-overnight-runs.jsonl`). "Aere before" = the build at the start of the round (ae7795c), "Aere" = after it (a946816). Same quiet Mac, mains power.

| Measure | Aere before | Aere | Safari | Chrome | Zen |
|---|---|---|---|---|---|
| Cold start to first paint | 521 ms (517–554) | 512 ms (496–567) | 1710 ms (1656–1845) | 522 ms (512–544) | 1139 ms (1109–1139) |
| Article load (median of 5 tabs) | 11 ms (11–12) | 12 ms (11–12) | 90 ms (90–91) | 29 ms (28–30) | 34 ms (31–35) |
| Memory, 10 tabs | 642 MB (636–644) | 632 MB (631–635) | 1213 MB (1176–1220) | 882 MB (874–898) | 2972 MB (2936–2987) |
| Memory, 30 tabs | 739 MB (737–746) | 727 MB (723–727) | 2471 MB (2364–2512) | 1393 MB (1393–1404) | 5497 MB (5475–5542) |
| Processes, 30 tabs | 16 | 16 | 50 | 37 | 21 |
| Idle CPU, 10 tabs | 6.0 % (6.0–6.1) | 6.1 % (6.0–6.1) | 9.8 % (9.6–9.9) | 5.2 % (5.0–5.2) | 16.6 % (14.3–16.9) |
| Idle CPU, 30 tabs | 6.1 % (6.1–6.1) | 6.2 % (6.1–6.2) | 14.3 % (13.6–14.5) | 5.6 % (5.5–5.7) | 30.1 % (28.0–30.2) |
| Idle energy, 10 tabs | 5.9 mW (5.9–6.0) | 5.8 mW (5.7–5.8) | -5.1 mW (-5.6–-4.7) | 3.6 mW (-0.2–4.2) | 62.4 mW (19.8–70.1) |
| Idle energy, 30 tabs | 5.8 mW (5.8–5.9) | 5.9 mW (5.7–6.0) | 21.7 mW (21.6–22.5) | 5.1 mW (4.9–5.5) | 69.8 mW (68.3–79.9) |
| Idle wakeups/s, 30 tabs | 236 (230–238) | 238 (236–240) | 636 (536–703) | 239 (233–242) | 301 (294–302) |
| Memory, 60 tabs | 542 MB (538–548) | 534 MB (528–535) | 4194 MB (4155–4280) | 2067 MB (2060–2074) | 9525 MB (9477–9616) |
| Memory, 100 tabs | 715 MB (711–744) | 708 MB (702–722) | 6623 MB (6585–6670) | 3265 MB (3260–3267) | 14863 MB (14746–14878) |
| Processes, 100 tabs | 16 | 16 | 121 | 108 | 21 |
| Idle CPU, 60 tabs | 0.3 % (0.3–0.3) | 0.4 % (0.3–0.4) | 11.2 % (11.2–12.3) | 2.0 % (2.0–2.1) | 44.5 % (44.4–44.7) |
| Idle CPU, 100 tabs | 6.1 % (6.1–6.1) | 6.1 % (6.0–6.1) | 26.1 % (25.4–26.1) | 6.7 % (6.6–6.9) | 55.5 % (54.9–57.1) |
| Idle energy, 100 tabs | 5.9 mW (5.7–5.9) | 5.9 mW (5.8–6.0) | 31.0 mW (30.4–32.2) | 5.9 mW (5.8–6.1) | 806.5 mW (794.8–831.5) |
| Idle wakeups/s, 100 tabs | 230 (226–236) | 233 (231–238) | 1350 (1334–1351) | 260 (259–270) | 455 (454–467) |

browserbench, display at 60 Hz, Safari in a private window with every extension off there (raw: `m17-bench-results/2026-12-09-overnight-browserbench-runs.jsonl`):

| Benchmark (higher is better) | Aere | Safari | Chrome | Zen |
|---|---|---|---|---|
| Speedometer 3.1 | 48.9 (48.8–49.1) [n=5] ±1.9 | 56.4 (56.2–56.6) [n=5] ±4.9 | 56.5 (56.4–56.9) [n=5] ±3.9 | 46.6 (46.3–46.8) [n=5] ±3.5 |
| MotionMark 1.3.2 (60 fps) | 9620.69 (9599.44–9641.94) [n=2]; n/a (5 valid) | 11281.32 (11265.85–11495.28) [n=3] | n/a (6/6/6 valid) | 2309.48 (2308.38–2331.53) [n=3] |

The round changed none of this: an interleaved A/B of both Aere builds gave Speedometer 48.6–48.7 (before) vs 48.5–48.6 (after) and MotionMark 9,342 vs 9,617. Aere scored Speedometer 57.2 / MotionMark 11,498 on 2026-12-07, so about 15 % was lost in the 2026-12-08 rounds. (Newer numbers: `speed-and-power-2026-12-23/README.md`.)

## 2026-12-09: the Speedometer drop (ad-block hiding rules) and its fix

**What happened.** Speedometer 3.1 was 57.2 on 2026-12-07 and 48.5–48.9 after the 2026-12-08 rounds. Bisect (Release-config
bench builds of each first-parent merge, browserbench at 60 Hz, Aere only, 2 rounds each):

| Build | Speedometer 3.1 |
|---|---|
| dca4922 (2026-12-07) | 56.3, 55.7 / 56.6, 56.6 |
| 3a54361 | 56.4, 56.7 / 56.6, 56.5 |
| a9fe7cb (Phase 0) | 56.6, 56.6 / 54.9, 56.7 |
| b07ecdf (ad-block merge) | 48.5, 48.5 |
| cce184a, ac819ea, 0430137 | 48.4–48.9 |

**Which part of the ad blocker** (0430137 build with temporary switches, lists already compiled with `--aere-keep-storage`):

| Applied | Speedometer |
|---|---|
| Default lists, everything | 48.1–48.2 |
| No injected scripts (scriptlets, ExtendedCss) | 48.4 |
| No network rules | 50.0 |
| Generic hiding without attribute selectors | 50.2 |
| No generic hiding (site-specific hiding kept) | 52.6 |
| No hiding rules at all | 55.1–55.3 |
| AdGuard's optimized lists instead (Base + Tracking Protection) | 47.8 |
| No lists | 57.4 |

The hiding cost doesn't follow the rule count (AdGuard's lists have a fifth of the generic selectors and cost the same),
so trimming lists doesn't help; leaving generic hiding out does. Research: WebKit compiles a list's unconditional
`css-display-none` rules into one user style sheet matched against every element of every document
(`ContentExtension::compileGlobalDisplayNoneStyleSheet`; `Style::RuleSet` buckets); WebKit bug 264235 reports the same
tax for Safari content blockers; uBlock Origin Lite leaves generic cosmetic filtering out of its default "Optimal" mode.

**Fix (owner's decision 2026-12-09):** "Hide ad boxes on every site" (`aere.contentBlockerGenericHidingToggle`, meta
`content_blocking_generic_hiding`) is off by default; network blocking, site-specific hiding, scriptlets, ExtendedCss
and `$removeparam` are unchanged. The remaining gap to a list-free 57.4 is site-specific hiding (~2.7) and network
rules (~1.8).

**Verified** (bench builds of 0430137 and 8fadaae, default lists already compiled, 60 Hz, same session):

| | Before (0430137) | After (8fadaae) | Safari (2026-12-09 run) |
|---|---|---|---|
| Speedometer 3.1 | 47.9, 47.7, 47.5 | 52.2, 52.4, 52.3 | 56.4 |
| MotionMark 1.3.2 | partial (Design timed out); 9,342–9,621 in earlier runs | 11,765 | 11,281 |
| MotionMark Leaves | 2,039 | 7,041 | 6,857 |

The Leaves gap (open since the overnight round) was the same cause: every leaf's restyle matched the generic sheet. Lessons
#1070–#1074. Tooling: browserbench `--aere-keep-storage` and `--aere-arg` (repeatable launch arguments for Aere).
