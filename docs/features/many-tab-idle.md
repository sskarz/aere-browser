# Many-tab idle: background-tab budget and glanced-at tabs

Owner's report: with 30 to 100 tabs open Aere idles at a higher CPU % and more wakeups/s than Chrome. Measured cause
(`perf-and-dead-code-2026-12-06.md`, Round 2): every tab that was shown once keeps its own WebContent process while
hidden, about 0.03 % CPU and 1.6 wakeups/s each, plus a little GPU-process growth. Pages never shown cost nothing and the
app process does not grow with tabs. Until now a background tab slept only after 30 minutes idle (the hibernation sweep)
or under memory pressure. Owner's decision: both of (a) a budget of loaded background tabs and (b) glanced-at tabs
sleeping sooner, measured, N tuned.

Code: `Features/Workspace/BackgroundTabBudget.swift` (new), `Workspace.sleepBackgroundTab` / `hibernationSweep`,
`WebKitTab.checkCanSleep` / `hasDownloadInProgress` / `dirtyFormScript`, `BrowserTabHandle.checkCanSleep`
(default = `checkCanHibernate`), `AereLaunchOptions.backgroundTabs`.

## Rules

Both rules put a tab to sleep through the existing path: `Workspace.hibernate` -> `WebKitTab.hibernate` (interaction state
and scroll saved, web view and WebContent process released; selecting the tab wakes it and restores page, back / forward
list and scroll position). Incognito: same rules, the saved state stays in the tab object in memory (`hibernate` only
writes the store when not incognito, and an incognito Workspace has no store).

1. **Budget.** At most `budget` loaded tabs that no window shows. When over, the least recently used (`lastActiveAt`,
   set when a tab is shown and when it is left) sleep first, one after another, until the count is back to `budget`;
   a tab that refuses (below) is skipped and the next one is tried.
2. **Glance.** A tab that was shown at least once since it loaded (or was woken), for a total below `glanceVisibleSeconds`,
   sleeps once it has been hidden `glanceHiddenSeconds`. A tab loaded in the background and **never shown is not glanced
   at**: pages never shown cost about nothing (no CPU, no wakeups) and the user opened it to read later, so the glance rule
   leaves the preload alone. (`Record.everShown`.)

Eviction order under the budget: tabs that were shown at least once go first (least recently used first); never-shown loaded
tabs go only when no shown-once tab is left to evict. Never-shown tabs still count toward N.

Never put to sleep by either rule:

| Kept | How it is known |
|---|---|
| Shown tabs: selected in any window, every pane of a shown Split View, previewed by a Space slide | `Workspace.selectedItemIDs` / `previewedItemIDs` |
| Peek and Little Arc tabs | they have no sidebar item, so the budget never sees them |
| Neighbour-warm tabs (`SpaceWarming`, at most 2 per window) | `Workspace.warmItemIDs` |
| A tab that is still loading | `state.isLoading` (checked again when it finishes) |
| Open JS dialog / permission / notification / form-resubmit prompt, password or address save banner, audio, media playing, PiP | `Workspace.mayUnloadUnderPressure(state)` |
| Camera / microphone capture, media playback WebKit reports | `WebKitTab.checkCanHibernate` |
| A download the page started that is still running | `WebKitTab.pageDownloads` (the `DownloadItem` `DownloadCenter` made for it, status `.inProgress`); `DownloadCenter` is not touched |
| Text the user typed | `dirtyFormScript`, run in the aere content world (never the page world): any text-like input, textarea, select, checkbox, radio or file input of the main frame that differs from `defaultValue` / `defaultChecked` / `defaultSelected`. Only a boolean comes back; values are compared in the page and never read out or logged. Password fields count (a typed password is typed text). Range / colour / hidden / button inputs are skipped (their live and default values differ without typing). Rich-text editors (contenteditable), iframes and shadow DOM are not looked at. |

The 30-minute idle sweep got the same stricter set: it now also asks `mayUnloadUnderPressure` (a tab with a save banner
or audio was only protected by WebKit's media check before) and `checkCanSleep` (typed text, running download). Memory
pressure is an emergency and keeps its old rules.

## Scope

App-wide over every live Workspace, incognito ones included (`BackgroundTabBudget.shared`, Workspaces register in `init`
and leave in `shutdown`). The cost being limited is processes, and a process costs the same whichever profile or
window owns it; one LRU order across windows also means a second window cannot hide the first's old tabs from the limit.

Neighbour-warm tabs **count toward the budget but are never evicted** by it or by the glance rule: warming exists so a
Space switch shows a loaded page, and evicting a warm tab would only make the neighbour warming wake it again. With
`budget` 10 and two warm neighbours per window that leaves 8 other background tabs per window of headroom at most; a
workspace with fewer tabs than the budget is untouched.

## When it runs (no polling)

- Budget: `BackgroundTabBudget.activityChanged()` is called from `Workspace.noteActivity` (a tab selected or left, a Space
  switched, a Split View pane replaced) and `tabFinishedLoading()` from `Workspace.tabDidFinishNavigation` (a background
  tab that finished loading). Each (re)schedules one `DispatchWorkItem` `delay` seconds later (default 1.5 s); a newer
  event replaces it, so quick back-and-forth never evicts anything (`RapidSwitching` test). Nothing runs on a repeating
  timer.
- Glance: one one-shot `Timer` at the earliest deadline among glanced tabs, rescheduled after each event and each fire;
  none exists when no glanced tab is waiting. A tab that refuses (typed text, running download) is not asked again for
  `max(30 s, glanceHiddenSeconds)`.
- Off (`isActive == false`): `activityChanged` and `tabFinishedLoading` return at the first line.
- Hung pages: the budget's "check running" flag expires after 10 s; the glance fire re-arms the timer 10 s after it fired
  whatever the tabs answered (the tabs that did not answer get `retryAfter`). Every question carries an `epoch`; `reset()`
  and switching the rules off bump it, and `Workspace.sleepBackgroundTab(isWanted:)` re-checks it just before hibernating,
  so an answer arriving late never sleeps a tab.
- Bookkeeping: per tab, closed visible spans, `shownSince`, `hiddenSince`, `retryAfter`; created when a tab is loaded or
  shown (a tab being selected counts before its web view exists), dropped on any hibernate (`tabSlept`) so each life of a
  tab is counted from scratch.

## Flags and defaults

| Flag | Meaning | Real app | XCTest host |
|---|---|---|---|
| `--background-tab-budget=N` | loaded background tabs allowed, 0 = off | 10 | 0 |
| `--glance-hibernate-seconds=S` | hidden seconds before a glanced tab sleeps, 0 = off | 120 | 0 |
| `--glance-visible-seconds=S` | visible total below which a tab is "glanced" | 15 | 15 |
| `--background-tab-delay-seconds=S` | debounce before the budget check | 1.5 | 1.5 |

They are parsed with `AereLaunchOptions.parse` like the other test flags: the Dev flavor only (the shipped app ignores
them). The benchmark's optimized copy is Dev flavor (`build-bench-app.sh`), so it still passes them with `--aere-args`. Under the XCTest host both rules are off unless a flag is passed, so the existing tests that
open many tabs are unaffected; tests that turn them on reset `BackgroundTabBudget.shared` in `tearDownWithError`
(`resetIdleTabHooks()`) and `startTestSession` re-reads the flags for every session. The defaults above are the proposal
the numbers below will confirm or change.

(2026-12-18) A Settings choice now exists: see Dog-ear below.

## Dog-ear (2026-12-18): the setting and what keeps a tab awake

Aere's name for tab sleeping is **Dog-ear** (like folding a page corner: the tab lets go of its memory and battery and
opens right where you left off). Benchmark report 2026-12-18: with 30 idle real-site tabs Aere used 29 s CPU over 5 min
(Ardia 18 s) and woke 307 times/s (Chromium browsers 197–260). Owner (2026-12-18): address it, keep the memory lead,
don't break audio / video / PiP or tabs people expect alive.

**Settings ▸ Tabs & Spaces ▸ "Put unused tabs to sleep"** (`TabSleepSetting.swift`, `aere.settings.tabSleep`, key
`aere.tabs.sleepPace`), one choice for all three rules:

| Choice | Budget | Glance (hidden after < 15 s shown) | Idle sweep |
|---|---|---|---|
| Sooner | 5 | 60 s | 10 min |
| Normally (default) | 10 | 120 s | 30 min |
| Later | 20 | 10 min | 2 h |
| Never | off | off | off (memory pressure still applies) |

Applied at once (`AereAppController.applyTabSleepSetting`: `BackgroundTabBudget.configuration` and
`Workspace.setHibernationThreshold`, which re-paces the sweep timer). Launch flags win for the rule they name
(`AereLaunchOptions.backgroundTabFlags` / `hasHibernationFlag`). Under the XCTest host nothing changes until a test
passes a flag or picks a choice.

**What keeps a tab awake for the idle rules** is now one function, `Workspace.awakeReason` (memory pressure keeps its
own `mayUnloadUnderPressure`):

- prompt / HTTP sign-in, password or address banner, an agent's hold, PiP or the miniplayer (as before);
- **playback** (`Workspace.playsSound`): anything WebKit hears (`_isPlayingAudio`), playing media the page plays unmuted
  (the media controls follow it), any playing media in a tab the person muted from its row, and a player the person
  muted with Aere's media card or miniplayer (`TabWebState.personMutedMedia`). **Changed:** a main-frame player muted
  by the page while WebKit hears nothing (`isSilentForSure`, e.g. a muted autoplay preview) no longer keeps a hidden
  tab awake; `WebKitTab.checkCanSleep` lets WebKit's `.playing` through only in that case (playback only inside a
  frame never counts as silent). WebKit keeps answering `.playing` for a muted autoplay video it paused itself in a
  hidden tab (the tracker then sees nothing playing): that counts as silent only when every player in the page is muted,
  none is in PiP and the page has no frame or embed (`WebKitTab.onlyMutedPagePlayersScript`);
- **loading:** only for a minute after the tab was last used (`loadingGrace`). Before, a hidden page that never
  finished loading (ads, trackers) was never put to sleep and its sidebar row kept animating;
- **notifications (new):** a site the person allowed to send notifications stays awake, so its messages keep coming,
  and doesn't count toward the budget;
- the page's own answer (`checkCanSleep`): camera / microphone, audible playback, a running page download, typed text.

Every decision is logged without addresses (`TabSleepLog`, category `tab-sleep`):
`log show --last 15m --predicate 'subsystem BEGINSWITH "com.sanskarthapa.Aere-Browser" AND category == "tab-sleep"'`.

Tests: `PerformanceE2ETests+DogEar.swift` (silent video sleeps, sound and person-muted tabs stay; notification sites
stay; the setting drives every rule, survives a relaunch, flags win).

## Numbers

`tools/bench/bench.py` (Release ".bench" builds, Aere only, never another browser; 10 / 30 tabs then the workload tab then
60 / 100 tabs in the bench's 2:1 article / dashboard mix, every tab shown once as it opens; 20 s settle, 45 s idle window;
CPU and wakeups summed over the app and every process it is responsible for). Base = `bb5bb7a` (`1df0911` only adds an
unused-here display-title field), final = orch/perf `198fcef` with the real defaults (budget 10, glance 120 s / 15 s, no flags). Final table: one
session, the two builds interleaved, 2 runs each, medians (`/tmp/aere-bench-results/2026-12-07-perf-idle/final`, 23 min).
Wakeups = idle + interrupt wakeups/s. The front tab is a dashboard at 10 / 30 / 100 tabs (≈ 5.5 % CPU and ≈ 140 w/s of its
own: WebContent + GPU + the app's layer-tree commits) and an article at 60 tabs, which is why 60 is the low row.

| Tabs | | CPU % | Wakeups/s | Energy mW | Memory MB | WebContent processes | Hidden WebContent CPU % / w/s |
|---|---|---|---|---|---|---|---|
| 10 | base | 6.60 | 146 | 6.5 | 532 | 10 | 0.11 / 5.3 |
| | final | 6.73 | 147 | 5.9 | 540 | 10 | 0.12 / 5.4 |
| 30 | base | 8.07 | 168 | 6.8 | 912 | 30 | 1.09 / 17.8 |
| | final | 6.87 | 151 | 5.9 | 571 | 11 | 0.16 / 7.1 |
| 60 | base | 3.08 | 95 | 1.7 | 1,354 | 61 | 2.08 / 41.6 |
| | final | **0.29** | **20** | 0.1 | 411 | 11 | 0.08 / 3.9 |
| 100 | base | 11.43 | 238 | 9.3 | 2,193 | 101 | 3.69 / 57.6 |
| | final | **6.80** | **148** | 5.8 | 586 | 11 | 0.12 / 5.2 |

Cold start (577 / 629 vs 783 / 597 ms) and the JS + DOM workload (47 / 48 vs 46 / 47 ms) are unchanged within noise.
The earlier base-only session (`…/base`, 3 runs, run 1 warm-up) agrees: 60 tabs 2.71 % / 94 w/s, 100 tabs 10.14 % / 235 w/s.

Variants (build `425f658`, one run each, `…/variants-425f658`, `--aere-args`), to choose N and to measure each rule alone:

| Variant | 30 tabs CPU % / w/s / MB | 60 tabs | 100 tabs | WebContent at 100 | Hidden WC at 100 (CPU % / w/s) |
|---|---|---|---|---|---|
| budget 5, glance off | 5.77 / 151 / 484 | 0.18 / 17 / 320 | 6.12 / 141 / 491 | 6 | 0.03 / 1.6 |
| budget 10, glance off | 5.92 / 152 / 580 | 0.35 / 23 / 412 | 5.86 / 148 / 584 | 11 | 0.10 / 4.9 |
| budget 20, glance off | 6.09 / 155 / 751 | 0.39 / 33 / 604 | 5.99 / 156 / 773 | 21 | 0.20 / 9.8 |
| budget off, glance 15 s | 5.78 / 140 / 404 | 0.13 / 14 / 273 | 5.96 / 143 / 455 | 4 | 0.20 / 2.2 |

**Chosen: N = 10, glance 120 s hidden after < 15 s shown.** Each hidden shown-once page costs ≈ 0.01–0.04 % CPU and
≈ 0.5 w/s once the budget holds (the base's ≈ 0.035 % and 0.6 w/s each), so 10 vs 5 is ≈ 3 w/s and 0.07 % at 100 tabs,
below run-to-run noise of the front page; 20 doubles the hidden cost and adds ≈ 190 MB. 10 keeps the last ten pages you
left instant to return to (a slept tab reloads from the network / cache on select), which a budget of 5 would halve for
no measurable gain. The glance rule alone already removes almost all hidden cost when it gets to act (15 s variant), but
at its real 120 s it acts after the bench's 65 s window, so the final numbers are the budget's; the glance rule matters
for sessions where fewer than N tabs are open but many were only glanced at. Not scaled by RAM: the cost being cut is
CPU and wakeups per process, which doesn't depend on memory.

Machine busy (bench windows on the owner's screen, `/tmp/aere-bench/QUIET` held): base 08:59–09:16, variants 09:28–09:57
(measuring from 09:34), final 10:55–11:18: about 70 min in three sessions, each under 30 min.

## Tests (`PerformanceE2ETests+IdleTabs.swift`)

| Test | What it proves |
|---|---|
| `testBudgetKeepsTheMostRecentBackgroundTabsLoaded` | flags reach the budget; 8 tabs, N = 3: the 4 least recently used sleep, exactly 3 background tabs stay, title and interaction state kept, no check runs while idle |
| `testBudgetAndGlanceAreOffByDefaultUnderTheHostAndWithZero` | off under the host by default and with `=0`; real-app defaults are on |
| `testASleptTabWakesWithItsScrollAndHistory` | woken tab restores scroll (2200) and goBack returns to the earlier page |
| `testBackgroundTabsThatFinishLoadingAreBudgeted` | six never-shown background tabs, N = 2: the oldest four sleep once loaded |
| `testAGlancedAtTabSleepsSoonerThanOneThatWasWatched` | glanced tab sleeps after the short time; a tab watched 2 s does not; typed text keeps a glanced tab; no further fires while idle |
| `testBusyTabsAreNeverPutToSleep` | dialog, password banner, audio, typed form, running download stay loaded while plain tabs sleep; the 30-minute sweep keeps typed text and the download; each sleeps once its reason ends |
| `testSplitViewPanesAreNeverPutToSleep` | both panes of a shown Split View stay loaded |
| `testWarmNeighboursSurviveTheBudgetAndTheSwitchStaysInstant` | warm neighbours survive budget and glance; the tab two Spaces away goes; the switch to a warm neighbour has its page loaded, no reload (same load token) |
| `testTheBudgetCoversIncognitoWindowsAndKeepsTheirHistoryInMemory` | one LRU across a persistent and an incognito workspace; incognito tab wakes from memory, its workspace has no store |
| `testNeverShownTabsSurviveTheGlanceRuleAndGoLastUnderTheBudget` | a background-opened never-shown tab is not glance-slept; under the budget shown-once tabs go before it |
| `testAHungPageDoesNotStopTheGlanceTimerAndLateAnswersAreIgnored` | a real stopped content process (SIGSTOP): the glance timer is re-armed anyway; an answer after the rules went off sleeps nothing |
| `testRapidSwitchingDoesNotThrash` | 40 quick selections: no sleeps, no reloads (load tokens equal), at most one debounced check afterwards |

Run: `tools/e2e.sh --slot 1 -only-testing:"Aere BrowserE2ETests/PerformanceE2ETests"`.

## Lessons

(Numbered from #810; the lead copies them to docs/bugs-and-lessons.md.)

- **#810 Select first, wake second.** `BrowserWindowController.selectTab` calls `Workspace.noteActivity` before it wakes the
  tab, so at that moment the tab has no web view. Bookkeeping that tracked only loaded tabs lost the first shown span, and
  a tab watched for a minute looked like a glance. Track a tab while it is loaded **or shown**.
- **#811 Every hibernate path must reset the count.** Hibernation by the idle sweep or memory pressure is observed only at
  the next event; `Workspace.hibernate` calls `BackgroundTabBudget.tabSlept` so a woken tab starts a new count whatever
  put it to sleep.
- **#812 A refused tab must not keep a timer spinning.** A glanced tab that has typed text or a running download refuses
  `checkCanSleep`; without `retryAfter` the one-shot glance timer would fire again at once. Refusals push the next look
  out by `max(30 s, glanceHiddenSeconds)`.
- **#813 A callback that never comes must not stop the budget.** `checkCanHibernate` answers through WebKit callbacks; a
  hung page would leave the "check running" flag set. The flag expires after 10 s.
- **#814 The old sweep protected less than memory pressure did.** It never asked `mayUnloadUnderPressure`, so a tab with a
  password / address banner (or the audio flag) could be hibernated after 30 minutes. It does now.
- **#815 Compare against the page's own defaults, never read values.** The typed-text check uses `defaultValue` /
  `defaultChecked` / `defaultSelected` in the aere world and returns one boolean; range and colour inputs must be skipped
  because their value differs from `defaultValue` with nobody typing.
- **#816 Warm neighbours count, never leave.** Evicting one would be undone by `SpaceWarming` on the next switch and would
  make the following Space switch slow; they stay but still count toward N.
- **#817 Only a shown tab can be "glanced at".** A tab loaded in the background and never shown has visible time 0 but is the
  user's preload, and costs ~nothing hidden; it is exempt from the glance rule and last in line for the budget.
- **#818 Every async question needs an expiry and an epoch.** A page whose content process stops answering would otherwise
  leave the glance timer unarmed; and an answer after `reset()` / rules off must not act on the world as it was.

## QA findings

Adversarial tests: `Aere BrowserE2ETests/Features/PerformanceE2ETests+IdleTabsQA.swift` (15 tests; pages from `registerRoute`, real web views, the real flags, hung pages made with `SIGSTOP` on the tab's `_webProcessIdentifier`).

### Fixed

| Found | Cause | Fix | Test |
|---|---|---|---|
| One hung page blocks the whole budget | `sleepNext` asks the candidates one after another and the oldest tab is always first. A page whose content process never answers kept `isChecking` set; every other tab stayed loaded (the 10 s guard only let a *new* check start, which asked the same tab first again). | Each question has a watchdog (`stepTimeout`, 4 s): after it the budget moves on, the tab is not asked again for `max(30 s, glance s)` (`retryAfter`, now also honoured by the budget), and a late answer is ignored (`stepToken`). | `testAHungTabDoesNotBlockTheBudgetForTheOtherTabs` (fails without the watchdog: all three other tabs stay loaded) |
| A neighbour-warm tab could be slept by an answer asked before it became a neighbour | `warmItemIDs` was checked when candidates were chosen, not when the answer arrived. | `Workspace.sleepBackgroundTab` re-checks `warmItemIDs` with the other conditions. | `testATabThatBecomesAWarmNeighbourWhileTheCheckIsPendingStaysLoaded` (fails without the re-check) |
| A tab selected while the question is pending made the budget sleep one tab too many | `need` was computed before the question; the refused (now shown) tab still counted as one to remove. | `sleepNext` recomputes what is over budget before every step. | `testSelectingATabWhileTheCheckIsPendingNeverSleepsIt` |
| Switching the rules off and on during a check stalled the budget for 10 s | `configuration.didSet` bumped the epoch but left `isChecking` set; the stale answer returned early. | The flag and `checkAgain` are reset with the epoch. | covered by `testAHungTab…` (late answers) and the existing hung-page test |
| Typed text in a same-origin iframe, or in a focused rich-text editor, did not keep the page | The script looked at the main frame's form controls only. | `dirtyFormScript` also walks same-origin frames (4 deep) and counts the focused contenteditable that holds text. | `testWhichTypedTextKeepsAPageLoaded` |

### Checked and fine

POST result page (wake never sends the form again: 1 POST in the fixture's log after the sleep, wake, back and forward), pushState + hash route + scroll across a sleep with back and forward, a pinned tab away from home (home address untouched, wakes on the current page), history after a relaunch with the same storage, a tab shown in a second window, selected / Split View / closed while a question is pending, 30 tabs cycled quickly (24 sleeps, one budget check, exactly N stay, no reload of the tabs that stayed, nothing runs in 8 s idle), memory pressure with the budget (each tab slept once), incognito window closed with a glanced tab waiting (timer not re-armed, nothing recorded), real key events typed into a textarea.

### Documented gaps left

- `sessionStorage` is lost by every hibernation path (the interaction state does not carry it); measured here as `IDLE-TABS-METRIC sessionStorage-after-sleep=lost`. This is old behaviour of the 30-minute sweep and memory pressure; the budget makes it more likely to be seen. A fix would have to copy it out in the aere world before sleeping; not done.
- A field the page itself filled by script (`input.value = …` at load) differs from `defaultValue` and counts as typed, so such a page never sleeps by budget / glance (safe over lean). Frameworks that write the `value` attribute are not affected.
- A field inside a cross-origin iframe cannot be read from the aere world: that page sleeps and the text is lost (the test asserts it so the gap stays visible).
- A background page that is busy for more than 4 s (long script) counts as not answering and is left alone for 30 s.

## QA lessons

- **#819 A sequential question chain needs a per-question expiry, not only a chain expiry.** The 10 s flag guard let a new chain start but the hung tab was again first in line. Every step in a chain that waits on a web process needs its own timeout, a retry time for the one that failed, and a token that makes its late answer harmless.
- **#820 Re-check every exemption when the answer arrives, not when the question is asked.** Selected, previewed and warm are all states that change between a request and its answer (a Space switch makes a tab warm; a click selects it). One `mayStillSleep` runs them all at the end.
- **#821 Recompute "how many" before each step of a multi-step eviction.** The first refusal because the tab became shown already changes how many tabs are over budget.

## Benchmark harness fixes (browserbench.py, 2026-12-07 rerun findings)

The verified rerun (`/tmp/aere-bench-results/2026-12-07-browserbench`, see `perf-and-dead-code-2026-12-06.md` "Rerun
results") threw out good runs and let a saturated Multiply through. Files: `tools/bench/browserbench.py`,
`tools/bench/fixtures/*.jpg` (four crops of that run's screenshots, ~215 KB, used by `--self-test`); `bbtool.swift`
unchanged. No browser was launched for any of this.

| | Root cause (evidence) | Fix | Checked by (`--self-test`) |
|---|---|---|---|
| Speedometer "Details" | Zen's button OCRs as "Det1ils" (`timeoutOcr` of Zen r1 / r2 / r4); the exact `== "Details"` match never fired and the runs waited out 301 s with the score on screen. | `is_details`: 7 characters (a trailing "." / ":" dropped), starts with "det", at most one character off with i / l / 1 / \| / ! equal. A first version (similarity ≥ 0.7) also took "Detail", "Retails", "Detailed": QA narrowed it. | the Zen lines, look-alikes rejected, the Zen fixture reads 46.9 ± 3.8 |
| Speedometer score rejected after identical reads | Aere r1 / Safari r3: the enlarged second crop returned nothing in 4 attempts of the same 57.1 / 46.2, and an empty read counted as a disagreement. | `score_verdict` = agreed / mismatch / repeated / unconfirmed: only a different value rejects; the same full-window value read twice is accepted ("repeated") only if it has a decimal point (a "468" misread repeated stays unconfirmed); the accessibility text after the run still overrides; the ± also comes from the accessibility text ("±" and the number as separate items). | verdict cases, a fake `bbtool` that returns nothing, the Aere / Safari fixtures (57.1 ± 5.1, 46.2 ± 3.6) |
| MotionMark head | Chrome r1 Images read "983.19 @ 60fpśłąłą" and failed `MM_HEAD`. | `@ N fp\S{0,8}` (also in the split-line fallback); score and fps still come from the groups. | junk variants, merged next token, the Chrome Images fixture (983.19 @ 60, CI 966.10–994.48, raw 984.34) |
| Suits cap | Round-1 Suits in Aere and Safari still animating at the 121 s cap. | `MM_TEST_CAPS = {"Suits": 180}`; shown by `--dry-run`. | fake session caps |
| Multiply ceiling | Chrome 8,325.00 every round (upper CI +0 %, raw 261–311), Aere 7,925 (raw 197) passed: only floors were gated. | Multiply fails at score ≥ 8000 or \|raw − score\| / score > 50 %; `mm_tests_of` re-gates stored rows, so `--summarize` applies it to old runs. | boundaries (7999.99 passes, 8000 fails, raw 0 fails, raw missing = note), other tests untouched |
| Results of a run that timed out | `mmTests` was set only after all 8 tests, so a timeout lost the finished ones (Chrome r1, Aere r1, Safari r1). | `mmTests` / `sub` saved after each test, the stopped test gets a "did not finish" entry, a run with valid tests is PARTIAL (none valid = INVALID); `--reocr` rebuilds old errored runs from their per-test shots. | a fake that dies at test 1 (INVALID) and at test 4 (PARTIAL) |
| Machine state | nothing recorded whether the Mac was throttled or busy. | `system.before` / `after` per run and a sample between MotionMark tests (never while one measures: QA moved it out of the polling loop): idle % from the 2nd sample of `top -l 2`, parsed `pmset -g therm`; failures never break a run. | parsers, a raising sampler |
| Zen gfx | the compositor wasn't saved before the throwaway profile was deleted. | `zenGfx`: gfx / layers / webrender / canvas / webgl prefs from `prefs.js` after Zen quits (bounded: 8 MB read, 200 prefs). The active compositor and the effective `gfx.canvas.accelerated` exist only on about:support (computed at run time, never on disk); reading them needs a Zen run that opens about:support and OCRs it: not built (untestable offline). | temp prefs.js, non-UTF-8, 10 MB file, directory, None |

`--self-test` ends "self-test: ok" (including the OCR fixture checks with a freshly compiled `bbtool`). Re-summary of a
copy of the 12-07 folder with `--summarize COPY --reocr --expect-fps 60` (original folder unchanged, checksum compared):
Speedometer now has all 5 runs for every browser (Aere 57.2, Safari 46.3, Chrome 56.9, Zen 47.1; recovered Aere r1 57.1,
Safari r3 46.2, Zen r1 / r2 / r4 46.9 / 47.1 / 46.8, each as on screen); MotionMark runs valid / partial / invalid:
Aere 1 / 2 / 0 (was 2 / 0 / 1), Safari 2 / 1 / 0 (2 / 0 / 1), Chrome 0 / 3 / 0 (0 / 2 / 1), Zen 3 / 0 / 0. With the
Multiply gate no browser but Zen (2,333, Little-Zen-free main window) has a full 8-test mean in every run; the like-for-like
mean is over 5 tests (Canvas Arcs, Leaves, Paths, Canvas Lines, Images): Aere 21,679, Safari 21,302 (extensions on),
Chrome 19,483, Zen 3,207. Only a real run confirms: Vision on full-size shots, whether 180 s suffices for Suits, and the
Zen about:support values.

Harness lessons:

- **#822 OCR anchors must not be compared exactly.** "Details" read as "Det1ils" made every Zen Speedometer wait out its
  cap with the score on screen. Match the shape (length, prefix, one confusable character), not a similarity ratio: 0.7
  also accepted "Retails" and "Detailed".
- **#823 A second read that returns nothing is not a disagreement.** Only a different value may reject a score; an empty
  confirmation falls back to a repeated read of a well-formed (decimal) value, then to the accessibility text.
- **#824 Regexes over OCR text tolerate junk after the unit** ("60fpśłąłą") but take every number from the groups.
- **#825 Gate a benchmark's ceiling as well as its floor.** Multiply at MotionMark's tile cap printed a plausible 8,325.
- **#826 Save partial results as they arrive.** A timeout in test k lost tests 1..k−1 because they lived in a local list.

## Corner pen-start check (#643, owner's test clean-up decision)

`OutlineCornersE2ETests.testAnchoredPenStartAndClosingOverlapStayInsideTheCornerWindow` (body in
`OutlineCornersE2ETests+Smoke.swift`): the anchored `ScribblePen.roughRoundedRect` for 26 seeds at 5 sizes; the first and
last point of every subpath (pen loop start, closing overlap end, second pass) must lie within 120 pt (`cornerExtent`) of a
corner. Mutation check: the anchored start moved from 0 to 200 pt made it fail ("subpath 0 start (214, 0) is 213 pt from
the nearest corner, outside the 120 pt window …"); reverted, the class passes 10 / 10.

- **#827 A check that compares two sizes cannot see a fixed offset.** The same-corner ink test compares 130 pt squares
  across widths; a start moved to a fixed 200 pt is identical at every size but sits in the stretching middle of the
  nine-slice. Assert where the pen's ends are, not only that they don't move.
