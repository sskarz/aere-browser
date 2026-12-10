# Overnight perf round (2026-12-08): core area

Area "core": launch, tab lifecycle, idle cost, store, content blocking, Workspace. No behaviour, default, schema or
stored format changed. Lessons #1000–#1019.

## Runtime stream (launch, tab lifecycle, idle, memory, favicons, downloads)

Probes: `Aere BrowserE2ETests/Suite/PerfAndDeadCodeE2ETests+Core.swift`, runtime section (`testCoreRuntime…`). Every
number is the median of at least 3 runs in the Debug test host on this Mac (slot 1), printed as `PERF-METRIC core-runtime…`
lines. Run them with
`AERE_E2E_DD=<dd> tools/e2e.sh --slot N -only-testing:"Aere BrowserE2ETests/PerfAndDeadCodeE2ETests/testCoreRuntimeLaunchCost"`
(likewise `…TabLifecycleCost`, `…IdleMainThread`, `…FaviconsFromDisk`, `…DownloadProgressCost`). The 30-visited-tab
idle case runs only with `TEST_RUNNER_AERE_PERF_LONG=1`.

### What changed

**Favicons from disk (`Engine/FaviconStore.swift`).** A restored session makes an unloaded handle for every sidebar
row, and each handle asks the icon store for its origin's icon. On a memory miss, `image(for:)` used to:

1. hash the origin to a file name first, with `String(format: "%02x")` 32 times, even when a lookup for that origin was
   already running;
2. start one main-actor `Task` per origin, which read the two PNGs in a detached task;
3. decode both PNGs on the main actor with `NSBitmapImageRep(data:)`;
4. walk every open tab once per origin (`store` → `openTabs`) and post a notification nobody observed.

It also kept no record of origins without a file on disk, so every later handle of such an origin read the disk again.

Now:

- The dedupe checks run before the hash, and the hex is built from a lookup table (`FaviconStore.fileStem(for:)`; same
  lower-case SHA-256 hex, so the same file names).
- The lookups asked for in one main-actor turn are read **and decoded** (ImageIO, `kCGImageSourceShouldCacheImmediately`)
  in one detached job, then applied in one pass over the open tabs (`show(_:)`). The image is the same: a 32 × 32 pt
  `NSImage` with the 32 px and 64 px bitmaps.
- An origin with no file on disk goes into `diskMisses`. It is asked again only after a fetch stores an icon for it
  (`store` removes it) or after the profile's icons are removed (`removeAll(for:)`: profile deletion, Clear Browsing
  Data with the cache). Only the fetch path writes icon files, so nothing else can make a miss stale.
- The unobserved `didUpdateNotification` was removed (grep proof below).

Fetching, candidate order, limits, refusals, the 7-day refresh, the 1-hour failure retry, incognito's memory-only icons
and `diskHits` are unchanged.

| Probe (100 restored tabs on 100 sites, icons on disk) | Before | After |
|---|---|---|
| Make the 100 unloaded handles (main thread) | 4.07 ms | 1.78–1.89 ms |
| Main-thread CPU from the first handle to the last icon shown | 39.6 ms | 13.3–14.4 ms |
| Time until every tab shows its icon | 53.0–53.7 ms | 36.0–44.7 ms |
| Main run loop wakeups in that time | 0–2 | 3–9 (one batch hop) |

The before column is one run of 3 rounds (median of those 3). The after range is the medians of four separate runs
(each 3 rounds; the last inside the area test run: 1.97 ms, 45.2 ms, 11.3 ms main CPU).

The same change makes every unloaded handle cheaper, because the hash no longer runs for an origin already being
looked up (the probes' fixture tabs share two origins):

| Probe | Before | After |
|---|---|---|
| 100 unloaded handles at launch (`launch-parts`) | 3.25 ms | 0.45–0.46 ms |
| Unloaded handle, 30 / 100 tabs (`lifecycle-parts`) | 36–75 / 36–64 µs | 10.5 / 5.0 µs |
| Launch `startSession`, 1 / 100 tabs | 40.1–41.3 / 96.6–96.9 ms | 42.2–47.4 / 97.3–110.2 ms |

The launch row moved up by the same few ms with 1 tab as with 100, while other streams were building and testing on
this Mac. The 100 − 1 delta is unchanged (~55 ms), so the launch row is noise, not a regression or a win.

### Checked and left alone (numbers say there is nothing to win in runtime code)

| Probe | 1 tab / 30 tabs | 100 tabs | Finding |
|---|---|---|---|
| Idle main run loop wakeups/s, measured in a nested `RunLoop.run` (10 s) | 0.20 | 0.40 | Quiet. Only the Workspace sweep timers (60 / 300 / 1,800 / 10,800 s) and WebKit / CA one-shots are armed. Duplicates in the timer dump are one entry per run-loop mode, not leaks. |
| Idle, measured while XCTest's `await waitUntil` runs | ~10 wakeups/s, 20 timer passes/s | same | That is XCTest's 25 ms polling, not the app (#1000). App CPU 0.33–0.42 %. |
| Launch: `startSession` (store open → windows) | 40.1–41.3 ms | 96.6–96.9 ms | Store open + snapshot 1.9–2.6 ms, `Workspace` init 0.03–0.12 ms, 100 unloaded handles 3.3 ms, `makeEngine` 0.01 ms, `WebContentServices` init 0.12 ms. The rest of the ~56 ms delta is outside runtime code (inferred by subtraction, not measured directly; likely the sidebar building 100 rows, BrowserShell) (#1005). |
| Launch: first page committed | 127.7–130.4 ms | 201.4–201.6 ms | Follows `startSession`. |
| Select an unloaded tab (wake + show) | 23.3–24 ms | 23.1–24.6 ms | Wake alone 20.7–22.1 ms. |
| `AereWebView` init, own configuration vs bare `WKWebViewConfiguration` | 1.85–1.94 vs 1.84–1.94 ms | 1.84–2.00 vs 1.87–1.96 ms | Our configuration (rule lists, user scripts, extension controller) costs nothing measurable. |
| First load of a new web view, own vs bare configuration | 17.8–18.2 vs 17.9–18.2 ms | 17.9–18.7 vs 17.9–18.5 ms | WebKit making the page (#1001). Restoring `interactionState` costs the same. |
| Second navigation of the same web view | 0.21–0.32 ms | 0.28–0.29 ms | |
| First load on a pool with a prewarmed process (`_warmInitialProcess`) | 24.8–35.6 ms | 27.5–36.0 ms | No faster in this probe (#1001). |
| `makeConfiguration`, KVO setup, occlusion switch, audio observer, hibernate | 0.37, 0.03, 0.00, 0.02, 0.8 ms | same | |
| `Workspace.notify` / `visibleTabItems` / `openTabs` / `selectedItemIDs` | 0.16 / 0.03 / 0.005 / 0.003 ms | 0.40 / 0.13 / 0.012 / 0.003 ms | Linear but sub-millisecond at 100 tabs. |
| Unloaded handle: time / memory | 34–75 µs / noise | 36–64 µs / 2–56 KB | |
| 48 MB download (finishes in 0.08 s): main-thread CPU | 36.0 ms | — | Coalescing the progress hops to one at a time measured 33.9 ms, which is noise; WebKit sent few updates (5 distinct values seen). Not changed (#1004). |

Content blocking at launch: `WebContentServices` init is 0.12 ms and `makeConfiguration` (which attaches the compiled
lists) 0.37 ms per web view. The compile and plan cache live in `ContentBlocker` (size stream).

### Dead code (runtime files)

- `FaviconStore.didUpdateNotification`: posted in `store(_:for:fetchedAt:)`, never observed. Before removal,
  `grep -rn "didUpdateNotification\|AereFaviconStoreDidUpdate" "Aere Browser" "Aere BrowserE2ETests" "Aere BrowserUITests"`
  found only the declaration and the post. It is still named in `docs/features/deferred-features.md` (Lead-owned).
- A sweep of every `func` / `var` / `let` / `case` name of 5+ characters in the runtime files (app, `Engine/WebKitTab*`,
  `TabWebState`, `TabEngine`, `FaviconStore`, `DownloadCenter`, `Workspace`, `BackgroundTabBudget`, `MemoryPressure`,
  `ClosedItems`, `WebContent/`) for names that appear only once in the app and the test targets found only delegate
  callbacks AppKit / WebKit call by name (`applicationDidFinishLaunching`, `webViewDidClose`, `downloadDidFinish`, …).
  Nothing else was removed.

### Proposals (owner's decision; nothing changed)

- **Wake cost is WebKit's page creation (~18 ms of ~21 ms).** Keeping a spare web view (or a warmed process) ready per
  profile could hide it on select. The prewarmed-pool probe showed no gain, and a spare view costs memory, so this needs
  a real-app measurement first.

### Lessons

- **#1000** XCTest's `await waitUntil` polls with `Task.sleep(25 ms)`, which wakes the main run loop about 10 times a
  second and runs about 20 timer passes. Idle probes must count wakeups inside a nested `RunLoop.main.run(until:)`. There,
  the app with 100 unloaded tabs wakes 0.4 times a second.
- **#1001** Waking a tab costs ~21 ms. About 18 ms of that is WebKit creating the page on the first navigation: the same
  with a bare `WKWebViewConfiguration`, the same when restoring `interactionState`, and 0.3 ms for a second navigation.
  Our configuration, KVO, occlusion switch and audio observer add under 0.5 ms. A pool with a prewarmed process was not
  faster in the probe.
- **#1002** Per-item main-actor hops multiply. `FaviconStore` did one hop, two PNG decodes and one walk over the open
  tabs per origin, so 100 restored sites cost 40 ms of main-thread CPU. One batch per turn, decoded off the main actor,
  costs 13–14 ms. Check dedupe sets before expensive keys (the SHA-256 file name was computed even for an origin
  already being looked up).
- **#1003** A negative cache needs its invalidation listed next to it. `diskMisses` is cleared where icon files are
  written (`store`) and where they are removed (`removeAll(for:)`). Nothing else writes those files.
- **#1004** Measure before coalescing. A 48 MB download at full speed produced only a handful of progress values, and
  limiting its main-actor hops to one at a time changed main-thread CPU within noise (36.0 → 33.9 ms), so it was
  reverted.
- **#1005** The 100-tab launch delta (~56 ms over a 1-tab launch) is not in the store, `Workspace` or handle creation
  (about 5 ms together). Look at the sidebar's row building next (out of this stream's files).
- **#1006** (QA) A batch or fetch that started before `removeAll(for:)` could finish after it: the disk batch refilled
  memory for a deleted profile, and a slow fetch wrote icon files into the freshly deleted folder (`writeDisk` creates the
  folder again). Fix: `FaviconStore` keeps a per-profile generation bumped by `removeAll`; queued disk reads and fetches
  carry the generation they started under and are dropped (the fetch also removes the folder again) when it changed. The
  profile itself is not tombstoned, because Clear Browsing Data also calls `removeAll` for a profile that lives on. Test:
  `testCoreRuntimeFaviconBatchAdversarial` (removal in the same turn as a batch, and during a 0.7 s fetch).
- **#1007** (QA) A truncated or corrupt icon file on disk blocked the icon for 7 days: `pageReportedIcons` accepted any
  fresh-mtime file as "from disk", `makeImage` failed, the origin went into `failures` and the network was never asked
  (a retry after 1 h read the same file). Now the detached job accepts a disk file only if both PNGs decode (and are at
  most 256 px a side, so a tampered tiny PNG claiming 100,000 px is not decoded), else it fetches and overwrites the file;
  an undecodable file seen by a lookup counts as a disk miss (not re-read per handle). Fetching, limits and refusals are
  unchanged. Test: same probe (truncated, empty, garbage and bomb files, then a real fetch from the fixture).
- QA also checked, no bug: the same key asked twice and two profiles in one batch (one disk hit per profile + origin),
  incognito never reads the disk, a tab that navigated to another origin before the batch landed shows nothing from the
  old origin, files deleted between handle and read are a miss, a miss followed by a real fetch shows the icon and later
  handles get it from memory.

## Size stream (store, content blocking, dead code)

Scope: Persistence/, Engine/{ContentBlocker,FilterLists,PageAudio,PageCapture,PageOutput,AddressResolver}, AereBuildIdentity,
Workspace/{SpaceColorPicker,WorkspaceCards}, Features/ContentBlocking/. No behaviour, id, default, schema or stored format changed.

**Dead code: none left to delete in these folders.** A scan of every `func / var / let / case / class / struct / enum / typealias`
declared in the scope, counted by name across `Aere Browser/`, `Aere BrowserE2ETests/` and `Aere BrowserUITests/` (comment lines
ignored), found no symbol referenced nowhere. Symbols used only by tests (kept, listed for the Lead): the `stored*()` readers and
`noteIndexRowCount` / `historyCount` / `pageVectorCount` in `AereStore`, `AereStore.schemaVersion`, `BlockedContentCounter.observerCount /
trackedTabCount / recentBlockedURLs`, `AereBuildIdentity.devBundleIdentifier`, and `FilterListConverter.networkRule` +
`isAcceptableSelector` + `Reason` (about 55 lines, "used by tests & validation", only `ContentBlockingE2ETests` calls them: they could move
into the test target if the Lead agrees). Dead code found outside the scope: none (the same scan over Engine/ and Workspace/ turned up only
AppKit / WebKit delegate methods).

**Duplication merged (app lines `git diff --stat`: 84 removed, 55 added, net -29):**
- `SpaceColorPicker.swift`: `SpaceColorIconButton` and `SpaceColorSwatchButton` carried the same init tail, hover tracking area, `isFlipped`,
  first-mouse and appearance code; now one `SpaceColorHoverButton` base (-30 net).
- `AereStore.swift`: three copies of the history row to `HistoryHit` mapping now use `HistoryHit(row:)`.
- `ScriptletCatalog.swift` / `ExtendedCssEngine.swift`: the path-regex test is `ScriptletCatalog.pathMatches` (also stops building the
  path + query string for rules with no path pattern, which is most of them).
- `PageOutput.swift`: `runMarkScript` was a copy of `PageCapture`'s `runCaptureScript`; one function.

**Store audit** (`testCoreSizeStoreHotPaths`, Debug, real on-disk store, median of 3 fresh stores): 3000 `recordVisit` 295 ms (0.1 ms each,
FTS triggers included), 200 FTS searches 35 ms, `saveItems(2000)` 32 ms, `deleteHistory(host:)` over 3000 rows 5 ms. No SQL runs on the main
actor (`write` / `read` hop to the store queue), statements come from `SQLiteConnection`'s prepared cache, multi-row writes sit in
transactions. Nothing slow enough to change, so no store code changed. Proposals only (schema frozen): an index `history(profile_id,
last_visit_at DESC)` would serve the History card's unfiltered list and `pagesWithoutVectors` (both sort by `last_visit_at` after a profile
scan); `nearestPages` does one lookup per returned hit (at most `limit`, about 8), a join would make it one query. Content blocking launch
path (ContentBlocker, FilterListManager plan cache): not changed, nothing to measure.

#1010 - A name-count scan over a code base that already went through several size passes finds nothing dead; the honest size wins are
duplicated blocks (two button classes, three row mappers, two script runners, two path matchers), and they are worth ~30 lines, not hundreds.

### Size stream QA

Five tests in `PerfAndDeadCodeE2ETests+Core.swift` (`testCoreSizeQA*`): path-regex parity with a copy of the old inline code (23 patterns x 19 URLs, then both engines' `matchingRules` incl. invalid pattern, exceptions, no host), `HistoryHit(row:)` over hand-corrupted stored URLs in search / list / filtered list, the meaning lookup with a bad history row, the colour picker buttons' ids / labels / tooltips / values / sizes / first mouse / hover redraw / tracking areas not stacking, and the shared mark runner (set, seen, other token, script error, 30 concurrent calls, navigation drops the mark). No bug found; no app code changed.

#1011 - A shared helper that now builds path + query only for rules with a valid pattern must still treat an invalid pattern as "applies"; the parity test pins that against the pre-refactor code.
#1012 - A test that needs a stored row the API can't produce (an unparseable URL) closes the store, edits the file with raw SQLite, and reopens it; vectors need `VectorMath.encode` (half floats), not raw Float bytes.

## Size pass 2 (big core files: Workspace, app launch, WebKitTab, content blocking)

The first size pass found no unreferenced names, so the second pass looked for logic written twice, single-use
indirection and unreachable branches in the biggest files. Nothing a user sees, no id, key, schema or stored format
changed, and no test file was touched. No performance change (hot paths kept their allocations, hops and observers).

| File | Net lines | What |
|---|---|---|
| Features/ContentBlocking/FilterListManager.swift | −87 | `convertStored` shared by load and reload; `isCurrent(generation)`, `stopWork()` (blocking off and shut down), `rebuildPlanThenCheck`; shorter source table; no `ContentBlockingRuntimeHook` conformance |
| Aere_BrowserApp.swift | −76 | `AereLaunchOptions.parse` builds the options in one expression; `orderIn`, `showStoreIssueOnce`, `presentLittleArc`; one `makeContentServices` for the real launch and the test session; `isXCTestHost \|\| isUITesting` → `isUITesting` (already includes the host) |
| Engine/WebKitTab.swift | −64 | Find count, Reader check, feed check and Reader extraction go through `callInAereWorld`; one `cancelPendingPrompt()` (close, crash, commit, new address; same order: answer Cancel, then clear); both "became a download" callbacks share one helper |
| Features/ContentBlocking/ContentBlockingCard.swift | −51 | One `layoutBody(apply:)` measures and places the body (was a separate height computation repeating the layout) |
| Features/WebContent/WebContentServices.swift | −36 | Calls `FilterListManager` directly (see #1016); unused protocol default implementations removed |
| Features/ContentBlocking/ContentBlockingSettings.swift | −34 | One generic decode helper and one `persist` helper for the meta values |
| Engine/WebKitTabEngine.swift | −28 | `persistentStoreID(of:)` shared by `dataStore` and `removeWebsiteData`; `recordTestDataStore` inlined (#107 comment kept) |
| Features/Workspace/Workspace.swift | −19 | `mayPlace` (move and drop share the folder / favourite / cycle rules), `keepShownPage`, `dropSplitGroup`, `windowShowing`, `nextPinnedOrder`, `forgetContent`, one `clearNotificationDecisions(where:)` for range clears and Forget This Site; Easel / Note close and archive branches merged |
| Smaller | −11 | `FilterListConverter.matchTarget(for:)` reused by RemoveParamEngine; one `storedList` lookup in ContentBlocker; `deferRetry` in BackgroundTabBudget; DownloadCenter, TabWebState, TabEngine, WorkspaceCards |

Dead code removed (0 uses left in "Aere Browser/", "Aere BrowserE2ETests/", "Aere BrowserUITests/"):
`ContentBlockingRuntimeHook`, `WebContentServices.blockingRuntime`, `profileFilterLists` and the per-profile trailer
branch of `compileFilterLists`, the `WebContentConfigurator` default implementations (the only conformer implements all
seven), `BrowserTabHandle.checkCanSleep`'s default (the only conformer has its own). `WebContentServices.filterTrailer`
stays (tests use it).

Tests: the area classes plus BrowserShell, Windows, PageRobustness, History, CrossFeature: 149 tests, 139 pass,
10 opt-in skips, 0 fail, 0 data stores left. NotificationsE2ETests 10 / 10 on a rerun (see the area run below).

### Lessons

#1016 - Content blocking kept a per-profile shard path (filter shards compiled per profile with a "sites switched off"
trailer) that could never run: `WebContentServices.blockingRuntime` was set once, at init, to the FilterListManager
through a cast that always succeeds, and `FilterListManager.applyBlocking` always returned true, so the fallback that
added the list and per-profile shards itself was unreachable. Fix: call FilterListManager directly and compile the shared
shards once. Check what a hook can actually be set to before keeping code for the case where it is missing.

#1017 - Shortening an assignment inside an init closure broke the build: in a Swift 5 closure the bare `profileID`
names the init parameter, not `self.profileID` ("cannot assign to value: 'profileID' is a 'let' constant"). Keep the
explicit `self.` where a parameter has the same name.

#1018 - `guard … else { return completion?(nil) }` doesn't compile in a Void function: an optional-chained call is
`Void?`. Keep the two-line form for optional completions.

### Size pass 2 QA

Every refactor of the second pass was compared against the code it replaced (`git show 398667e:<file>`); eight real-path
tests in the "Size pass 2 QA" block of `PerfAndDeadCodeE2ETests+Core.swift`: the launch-flag parse against the old parse
ported into the test (~30 argument lists), prompts answered exactly once on close / crash / commit / new address (a JS
dialog survives a commit), find count / Reader / feed on loaded, unloaded and closed tabs, move / drop refusals, Today
Easel and Note archive + restore, the #362 damaged-Easel backup failure, one shard set serving two profiles + incognito
with zero shard recompiles on site / Space switches, and shutdown mid-compile. One bug, older than this round, fixed:

#1008 - `ContentBlocker.list()` and `filterShard()` checked `isShutDown` only before suspending (the store lookup, the
detached rules-to-text step), so a `shutDown()` landing in that suspension still compiled into a folder about to be
deleted (the #348 symptom). Fix: check again after those awaits (throws `CancellationError`, counted in
`compilesSkippedAfterShutDown`). A shutdown flag checked only before an await doesn't cover the work after it.
(Its commit message says #1019; the number was reassigned when the lessons were collected.)

#1009 - A pending prompt is answered exactly once with "no" on close, crash, commit and new address; the commit cancel
list is permission, notification permission and form resubmission only (a JS dialog survives a commit), and a new
address cancels only a form-resubmission prompt. `cancelPendingPrompt()` keeps that order: answer, then clear.

#1013 - Proving a parser refactor unchanged needs an oracle: port the old function into the test and compare on a table
of hostile inputs (empty values, repeats, nan / inf, hostile storage ids). It is cheap and needs no session.

#1015 - With filter shards compiled once for all profiles, per-site, per-profile and per-Space switches cause zero shard
recompiles and incognito uses the same shards (`filterShardCompileCount` unchanged across the switches).

## Size pass 3 (store, colour picker, cosmetic filters, capture / PDF)

| Folder | Added | Removed | Net | What |
|---|---|---|---|---|
| Persistence | +219 | −304 | −85 | `SQLiteConnection.rows(_:_:_:)` (map rows, skip nil) replaces ~30 copies of "declare an array, query, append, return"; `scalarString` / `scalarInt` on top of it (same results); `optionalDate` / `optionalReal` / row `optionalDate` / `optionalDouble`; shared row mappers (`readSplitGroups`, `note(_:)`, `ArchivedTabRecord.init(row:)`, `upsertNote` for both `saveNote` overloads); `storedEasel(id)` reads one row (`WHERE id = ?`) instead of every Easel; one close-then-throw in `openOnQueue`, one `unsaved(_:)` for the four empty recovered opens; `rowCount(table:profileID:)`; `permissionColumns` is `[SitePermission]` (its column-name strings were never read) |
| Features/ContentBlocking | +104 | −203 | −99 | Alias table built from `vettedNames` + the 18 short names (15 entries mapped a name to itself; table identical, 33 = 33); one style-split branch in `parse`; `CosmeticRuleScope` + `ScriptletCatalog.applying` share the domain / path / exception loop of the scriptlet and extended-CSS matchers; the `#$#` and `:style()` splitters share one quote / escape / comment walker `scanUnquoted` (#861) |
| Features/Workspace | +59 | −74 | −15 | Colour picker: `SpaceColorControlView` base (flipped, first mouse, no window drag, appearance redraw) for pad, dot, wave and dial; `SpaceColorSliderView` (clamping, accessibility percentage, `onChange`, `userSet`) for wave and dial |
| Engine | +51 | −61 | −10 | Capture uses PageOutput's `createPDF` (errors mapped by `CaptureError(_:)`, messages unchanged); export and capture marks are one pair taking a mark name (`__aereExportMark` kept); shared PNG / TIFF encode, PNG decode and sRGB context helpers; one WebKit data continuation for PDF and web archive |

Unchanged on purpose, checked by md5: every migration, the vetted scriptlet set, both injected JS sources,
`isSafeStyleContent` / `scanForbiddenTokens`. Every file keeps the same set of `#NNN` lesson numbers. Dead code removed
(0 uses left in the app and both test targets): `splitGroupsQuery`, `AereStore.splitGroup(_ row:)`, `exportMark(_:in:)`,
`hasExportMark`, the `permissionColumns` name strings.

Store probe `testCoreSizeStoreHotPaths` (median of 3, base and after alternated): recordVisit ×3000 298 → 306 ms, 200 FTS
searches 34 → 36 ms, saveItems(2000) 32 → 33 ms, deleteHistory(host) 5 → 5 ms: within noise (no speed claim; the closest
pair was 288 / 34 / 32 / 5 vs 286 / 35 / 31 / 5).

Tests: the area classes plus History, SpaceColor, Capture, PrintSave, Notes, Easels, LiveFolders, Passwords,
AddressAutofill, Library, Windows, SplitView, AirTrafficControl, Extensions, LinksAI, AIExtras: 379 tests, 369 pass,
10 opt-in skips, 0 fail, 0 data stores left.

#1014 - The `#$#` and `:style()` splitters (#861, security-sensitive) were merged onto one walker; to prove them
unchanged the old and new splitters were compiled side by side outside the app and compared on 1,000,000 inputs
(400k random, 600k mutated real rules, ~340k of which split): 0 differences. Fuzzing old against new is stronger
evidence for a parser refactor than the E2E tests alone.

#1019 - Keep a per-row SQLite read's mapping in one place (`rows(_:_:_:)` plus a record `init?(row:)`), and make those
inits `nonisolated`: under MainActor default isolation a row init used inside a `read { }` closure is otherwise
main-actor-isolated (a warning now, an error in the Swift 6 mode). Multi-statement `rows` closures that `return nil`
need an explicit `row -> T? in`. Before inlining a "single-use" helper, grep the whole file (`upsert(profile/space)` was
also used by `seedDefaultsIfEmpty`).

## Area totals

App code (`git diff --shortstat ae7795c..orch/core -- "Aere Browser/"`): 24 files, +1096 / −1652, **net −556 lines**.

| Folder | Added | Removed | Net |
|---|---|---|---|
| Features/ContentBlocking | +311 | −590 | −279 |
| Persistence | +226 | −309 | −83 |
| Aere_BrowserApp.swift | +101 | −177 | −76 |
| Features/Workspace | +183 | −241 | −58 |
| Features/WebContent | +24 | −60 | −36 |
| Engine | +251 | −275 | −24 (FaviconStore +97 / −19 for the batched icon reads and QA fixes; the rest −102) |

Performance: one measured change (favicon disk lookups batched, decoded off the main actor, misses remembered: main-thread
CPU until 100 restored icons show 39.6 → 11–14 ms, 100 unloaded handles at launch 3.25 → 0.45 ms). Launch, idle, tab
lifecycle, content-blocking launch and store hot paths were measured and had nothing left to win in core code (tables
above); the store and content-blocking numbers are unchanged by the size passes.
