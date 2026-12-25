# Fixed sleeps in the E2E target (test speed, step D, 2026-12-14)

The app-hosted target `Aere BrowserE2ETests` (~1,990 tests) held 965 fixed sleeps (`Task.sleep`, `usleep(`,
`Thread.sleep`) in 237 files: ~677 s of literal sleep time in every full run, before counting sleeps inside loops or
with computed durations. Most of them either let something "settle" before an assertion that could wait for its own
condition, or wait out an app timer to prove that nothing happens, for longer than the timer runs.

## The rule

- **No new fixed sleeps.** Wait for the condition the next assertion checks: `waitUntil(timeout:) { … }`
  (`TestDriver.waitForCondition`), `waitUntilAsync` for DOM reads, or an awaiter from `Harness/Awaiters.swift`.
- **A negative wait** ("make sure nothing happens") is, best, a signal that the app is done (the cookie-banner
  script's end message, a counter or record the app keeps), or a test hook that shortens the app's timer; else **the
  app's own constant + at most 0.5 s**, named in the code (`BackgroundTabBudget.shared.configuration.delay + 0.5`,
  `AskAutoSubmitter.timing.interval + 0.2`). Use the 0.5 s when the wait also covers a page's answer with no record of
  its own (a tab the budget asked and kept): on a loaded machine that answer takes longer than 0.2 s, and a regression
  that lands late would pass unseen. A test about stalls on a loaded machine keeps about 1 s of slack.
- **No vacuous waits.** Before replacing a sleep, ask whether the condition can already hold before the action took
  effect (a hibernated tab is "not loading" before its wake starts; a playing video "plays" before the close that
  might pause it). If so, wait for a change (an event started before the action, a counter that must move) or keep the
  sleep.
- **Kept on purpose, with a one-line comment:** pacing that is itself under test (idle-tab behaviour over a real
  interval, "no polling while idle"), measurement windows (perf probes, instant-switch timings), opt-in real-site
  runs (`Real*.swift`, `HistorySwipeRealSitesE2ETests`) and opt-in recordings (`ReadmeMediaE2ETests`), and waits for
  events nothing signals (a SIGSTOPped page's late answer, a silent re-POST that would only show in the server log).
- **The ratchet:** `tools/check-test-sleeps.sh` counts the sleeps in `Aere BrowserE2ETests` (and
  `Aere BrowserUnitTests` once it exists), prints the 15 files that sleep longest, and fails when the count is above
  `tools/test-sleep-budget.txt`. After removing sleeps, `tools/check-test-sleeps.sh --update` lowers the budget to the
  new count; it never raises it. Seconds are summed from literal durations only (`.milliseconds(N)`, `.seconds(N)`,
  `nanoseconds: N`, `usleep(N)`, `Thread.sleep(forTimeInterval: N)`); a computed duration counts as one sleep of 0 s.

## Hooks

### Cookie-banner schedule (`CookieBannerManager.setTestTimeScale`)

The cookie-banner script (`CookieBannerScript`) scans on a fixed schedule: slots at 0, 0.5, 1.2, 2.2, 3.5, 5.2, 7.5
and 10.5 s (sub-frames stop at 6.5 s), hides a platform's container after a 2.6 s grace (6 s for Sourcepoint's frame),
then stops. Tests that proved "nothing was pressed / hidden" slept 3–8 s to outlast it; tests of the hide fallback
waited 3.5–7.5 s for it.

- `CookieBannerManager.setTestTimeScale(_ scale: Double?)` (XCTest host only, like
  `HTTPSUpgradePolicy.setTestFallbackTimeout`; ignored anywhere else) makes `userScript()` use
  `CookieBannerScript.testSource(timeScale:)`: the same script with the slots, both limits, the grace and the frame
  wait multiplied by `scale`, and a test-only message `{kind: "testSchedule", frame, top, ended}` when a frame's run
  loop starts and when it stops (a banner handled, or the schedule ran out; "ended" waits for a scan in flight, so
  nothing of that frame's loop can follow it). User scripts are rebuilt on every navigation, so it applies to the next
  page load. With the hook unset `userScript()` returns `CookieBannerScript.source` itself: production is byte for
  byte unchanged. The constants it edits are listed next to it.
- **Not scaled** (they are not part of the schedule): a scan's `waitFor(…, 1800)` for a settings panel to open, its
  `sleep(120)` pauses (two per settings path), the MutationObserver's 150 ms debounce, and the 20 ms poll with which
  the test-only end message waits for a scan still in flight. So a scaled run is not uniformly faster: a settings
  path still takes up to ~2 s, and the waiters allow for it.
- **Drift:** `testSource` edits exact text of `source`; if a target no longer matches it returns nil and the pages
  would silently get the production script, without end messages (every wait would then time out with a misleading
  message). `setTestTimeScale` logs `AERE TEST HOOK ERROR: cookie-banner test schedule replacements no longer match
  the script` in that case, and `useCookieTestSchedule(_:)` (set the scale from a test with this),
  `cookieScheduleMark()` and `waitForCookieSchedule` fail the test with that text
  (`CookieBannerManager.testScheduleMismatch`).
- `CookieBannerManager.testScheduleEvents` records those messages (only while the hook is set) per tab.
- `waitForCookieSchedule(of:since:)` (Awaiters) waits until the tab's main frame started AND ended its run loop since
  `since` (an end of the previous page's loop, recorded after the mark, doesn't count) and asserts that it did (15 s
  timeout, longer than the unscaled schedule). Then it gives every other frame that started a run loop since `since`
  up to the sub-frame limit (scaled) + 3 s more to end it too; a frame that never ends (removed or navigated mid-run,
  or a sandboxed frame whose timers never run) is printed and does not fail the wait: the test's own assertions
  decide. After it, a "nothing happened" check is final. `cookieScheduleMark()` gives the `since` for a second load in
  the same tab.
- The cookie-banner classes use scale 0.2 where they wait the schedule out (not lower: the scaled hide grace, 0.52 s,
  and the first slots must stay well above an unscaled page load on a loaded machine), scale 1 (message only) where a
  page is timed against the real slots (the swap trap), and no hook where the real timing is the point (late banners,
  a Sourcepoint frame that must reject before the main frame's 6 s wait). The re-insert test uses 0.2 and, after the
  end message, waits out the rest of the scaled schedule + debounce + the page's re-insert + 0.5 s, so every slot a
  failed stop would still run falls inside the wait. Both classes reset it in `tearDownWithError`.
- A late-banner denial waits for the script's `permit` answer by `CookieBannerManager.permitSequence` (monotonic;
  each `permitAnswers` entry carries its `seq` and tab), not by the trimmed list's count.

### Already there

`HTTPSUpgradePolicy.setTestFallbackTimeout`, `AskAutoSubmitter.timing`, the background-tab budget's launch flags
(`--background-tab-delay-seconds`, `--glance-hibernate-seconds`, …) and `BackgroundTabBudget.shared.stepTimeout`.

## Awaiters (`Aere BrowserE2ETests/Harness/Awaiters.swift`)

An extension on `AereE2ETestCase` (the base class is untouched):

- `expectNavigation(in:)` → `NavigationAwaiter`: watches the tab's web view (`isLoading` KVO) from before the action;
  `finished(timeout:)` is true once a load started and finished after that and the tab's state caught up. A
  same-document navigation never starts a load and doesn't count.
- `nextFrame(in:timeout:)`: two `requestAnimationFrame`s in the page (the second runs after the next paint); false when
  no frame came within the timeout. (Non-intrusive runs switch off window-occlusion detection, so ordered-back pages
  still get frames.)
- `scrollPosition(in:selector:)` + `scrollEnded(in:selector:from:timeout:)`: the position moved away from the one taken
  before the action and then held still for 150 ms.
- `waitUntilTakesAnswers(_:in:)`: the card with that button takes presses (cards a page or an extension brings up ignore
  them for their first `answerDelay`), instead of sleeping the delay out.
- `MainActorHeartbeat`: how long the main actor was held up at most until `stop()`; use it instead of a ticker of your own.
- `useCookieTestSchedule(_:)`, `waitForCookieSchedule(of:since:)`, `cookieScheduleMark()`, `cookieScheduleProgress` /
  `cookieScheduleEnded`, `cookieScheduleSeconds(scale:)` (above).

## Before / after

Counted by `tools/check-test-sleeps.sh` (literal seconds); "after, est." adds the computed waits that replaced sleeps
(constant + 0.2–0.5 s) and the bounded signal waits.

| File | Sleeps before | Literal s before | Sleeps after | Literal s after | After, est. | What changed |
|---|---:|---:|---:|---:|---:|---|
| GapRound/Privacy/CookieBannersQAE2ETests | 10 | 42.4 | 3 | 6.0 | ~20 | scaled schedule (0.2) + end message; re-insert: the rest of the scaled schedule + 0.75–0.8 s after the end message; the 6 s storm window kept (cost measured over the real storm); a late-banner denial waits for the script's `permit` answer (by sequence number) |
| GapRound/Privacy/CookieBannersE2ETests | 7 | 25.5 | 0 | 0 | ~12 | scaled schedule (0.2) + end message |
| PerformanceE2ETests+IdleTabsQA | 18 | 37.0 | 17 | 27.7 | ~31 | glance / budget constants + 0.5 s; typed-keys test ends on the next tab sleeping; late answers, in-flight pacing and the 8 s idle window kept |
| PerformanceE2ETests+IdleTabs | 16 | 27.8 | 16 | 14.6 | ~21 | glance quiet time (hidden + tolerance + 0.5 s), check delay + 0.5 s, rapid switching ends on the debounced check (+ 0.5 s); idle windows kept |
| AskAutoSubmitE2ETests | 20 | 22.8 | 7 | 9.5 | ~15 | after an outcome: the sends arrived + one poll interval + 0.2 s (`settleSends`); waits with no end (cancelled, other host, custom site) kept |
| Media/MediaE2ETests+MiniplayerLensQA | 27 | 16.7 | 26 | 16.0 | 16.0 | HUD actions: wait for the last volume step and the element unmuted again after both mute presses (script calls run in order) |
| Media/MediaE2ETests+MiniplayerVideoOnlyQA | 18 | 15.7 | 18 | 15.7 | 15.7 | unchanged in time: the 2.5 s past the old 1.5 s grace stays (a loaded-machine stall test keeps ~1 s of slack), with a comment |
| **All files** | **965** | **677** | **936** | **578** | **~617** | |

Not in the sleeps but shortened by the same hook: the cookie-banner hide fallback and Sourcepoint's frame wait that
tests waited for with `waitUntil` (about 70 s per run across `testConsentWordsInTheRejectSlotAreNeverPressed`,
`testSwappedHiddenCoveredAndNavigatingRejectButtonsAreNeverPressed`, the traps and the frame without a reject path).

Kept as they were, with a comment: `Suite/RealSitesE2ETests`, `HistorySwipeRealSitesE2ETests`,
`Suite/RealAdblockE2ETests`, `Round2/Security/RealPrivacyReportE2ETests` (opt-in real sites),
`Smoke/ReadmeMediaE2ETests` (opt-in recording), `Suite/PerfAndDeadCodeE2ETests` (its seconds are the opt-in perf
probes' measuring windows), `SpaceSwitchE2ETests+Instant` (how long a page was hidden is the measured state) and
`AgentPane/AgentPaneE2ETests+ProtocolACP` (a 20 s watchdog that is cancelled as soon as the requests time out: a
passing run never waits on it).

Not verified on a Mac in this change (written on Linux): the numbers above are from the source, not a timed run.
