# Test suite consolidation (2026-12-06)

Owner's request: "consolidating our test suite, its growing at rapid rate and it needs to be consolidated to reduce testing bloat." Owner's choices:
- every behaviour is kept;
- duplicate and overlapping tests are merged, and small classes folded together;
- every behaviour and every past bug fix (lesson #NNN) keeps at least one check;
- the aim is about 40 % fewer tests and a much shorter full run.

Only test code changed: `Aere BrowserE2ETests/` and `tools/e2e.sh`. No app code changed.

## Before / after

| | Before (main `b76938f`; same tests at `2c8ae78`) | After (`orch/tests`) |
|---|---|---|
| Tests | 1,391 (1,323 run + 68 opt-in skips) | 520 (+ 21 in the app area's `PerfAndDeadCodeE2ETests`) |
| Test classes | 151 | 54 (44 run by default + 10 opt-in) |
| Swift files | 171 (80 Smoke, 70 Suite, 21 Harness) | 151 (111 Features, 10 Suite, 2 Smoke, 28 Harness) |
| Lines | 70,487 | 74,222 (+5 %) |
| Full run, test time (xcresult) | 1,972 s | 941 s (−52 %) |
| Full run, wall clock (same slot, quiet machine, back to back) | 1,989 s (33 min 9 s) | 965 s (16 min 5 s, −51 %) |
| Result | 1,323 passed, 68 opt-in skips, 0 failed, 0 data stores left | 452 passed, 68 opt-in skips, 0 failed, 0 data stores left, 0 test defaults files left |

The timing rows come from two full runs, back to back, in slot 4 during a quiet window (2026-12-06 16:38–17:27). Before = main `2c8ae78`'s tests, after = `orch/tests` `808b8a2`, both on the same app code, both already built, both with `-skip-testing:"Aere BrowserE2ETests/PerfAndDeadCodeE2ETests"` (the app area's class, unchanged here). With that class, two full runs of `orch/tests` in slot 3 gave 541 tests (470 passed, 71 skips, 0 failed) in 1,371 s test time, 423 s of it in `PerfAndDeadCodeE2ETests`.

**Tests: −63 %, classes: −64 %.** Lines grew 5 %, for three reasons:
- every old body was kept whole so it can be traced, and is wrapped in a `scenario(…)` call;
- every merged test lists its old tests ("Merged from:") and the lessons it guards;
- a few harness helpers were added.

Line count was not one of the owner's goals. A rewrite that shortens bodies is possible later, but it would lose the line-by-line trace to the old tests (see "Decisions" below).

## Method

1. **Inventory (base `b76938f`):** every test with its file, class, line count, measured duration and lesson numbers (from its comments, and from `docs/bugs-and-lessons.md` naming the test or its class). That gives 1,391 tests and 204 lessons tied to tests.
2. **Harness first.** The time was not in the number of tests (a session's start plus teardown costs ~0.06 s). It was in three places:
   - each session waiting up to 3 s for WebKit to drop its data stores;
   - a few slow tests;
   - fixed sleeps.

   Three harness changes went in before any merge (#780–#782):
   - stores are swept every 30 tests and at class end, not per session;
   - the Networking process restarts every 30 tests inside a class;
   - `scenario("<OldClass>.<oldTest> (#lessons)") { … }` prefixes every failure recorded inside it with that name.
3. **Nine streams, one feature family each:**
   - daily
   - layout
   - ai
   - notes
   - swipe
   - motion
   - easels
   - web
   - shell

   Each stream had a build worker and then a separate QA worker:
   - **Build worker:** one class per feature in `Features/<Feature>E2ETests.swift`, plus `+Topic.swift` extension files past ~1,500 lines. Each old test body becomes a part run inside `scenario(…)`. A new test runs 2–5 parts that share their setup. Tests of another stream's feature went to `Features/Pending/` and were folded at the end.
   - **QA worker:**
     - walked the map old test by old test, checking that every assertion is still on the same real path;
     - made the remaining parts diagnosable;
     - broke the app on purpose (≥ 6 mutations per stream, never committed) to prove the merged tests still fail, with the scenario named;
     - ran the classes twice.
4. **Coverage check (`check_coverage.py`, run per stream and on the final tree):**
   - every base test has exactly one map row;
   - every destination test exists;
   - every lesson a base test guarded is still named by that test's destination.
5. **Speed only where it removes waiting, not checking.** Negative waits keep the app's own constant plus ≤ 0.2 s, and name the constant. A speed edit that shortens a guard keeps one scenario on the real value.

## Per stream

| Stream | Feature classes now | Tests before → after | Class time before → after | QA mutations caught |
|---|---|---|---|---|
| daily | Passwords, AddressAutofill, Translation, Notifications, History, PrintSave | 131 → 64 | 349 s → ~213 s | 9 of 10 (the miss removed one of two layered guards, #787) |
| layout | SidebarLayout, SidebarCollapse, OutlineCorners | 102 → 39 | 330 s → ~107 s | M4, M6, M8 survive (see Decisions) |
| ai | AIFoundation, PageAI, LinksAI, TidyTabs (+ 8 opt-in Real*) | 273 → 89 run (24 opt-in skips unchanged) | 241 s → ~105 s | 8 of 8 |
| notes | Notes, LiveFolders, Library | 133 → 58 | 253 s → ~74 s | 7 of 7 (+ 2 equivalent mutants) |
| swipe | SpaceSwipe, SpaceSwitch | 152 → 39 | 89 s (re-measured after #781) → ~71 s | 11 of 11 |
| motion | Motion, SettingsTabs, DesignSystem, SpaceColor (+ opt-in demo video) | 115 → 26 | 157 s → ~83 s | 11 of 12 |
| easels | Capture, EaselCanvas, Easels, Importers (+ opt-in real import) | 138 → 39 | 84 s → ~60 s | 10 of 10 |
| web | Extensions, ContentBlocking, AirTrafficControl, Media, Shortcuts, Onboarding, AppIdentity, PageRobustness, Performance (+ RealSites, RealSiteRendering, OnboardingDemoVideo) | 165 → 85 (42 opt-in skips) | 178 s → ~133 s | 11 of 11 |
| shell | BrowserShell, Profiles, SpacesSidebar, SplitView, PeekLittleArc, Windows; Suite: CrossFeature, Scenarios, Audits | 160 → 67 | 163 s → ~100 s | 12 of 12 |

Class times were measured per stream in its own slot while other workers ran (loaded machine). The full-run numbers above are the comparable ones.

The four Pending classes were folded at the end:

| Pending class | Folded into |
|---|---|
| `ATCFromShell` | `AirTrafficControlE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOnAndIgnoreOddLinks` (#363) |
| `SpaceColorFromShell` | `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints` (#314 #315) and `.testSwitchesPaintEveryLayerWithTheCurrentSpaceLook` (#309) |
| `EaselsFromShell` + `EaselsFromWeb` | `EaselsE2ETests.testHostileDamagedAndLegacyEaselDocuments` (#336 #349 #362) |

The biggest single savings:

**Library performance: 154 s → 8.4 s.** The test seeded 1,000 items into one Space. That is quadratic in the app: `renumber` re-saves every sibling on each insert, and the store took 31 s to drain at teardown. It now seeds 50 items per Space and writes capture files directly. The app problem is filed as request `20261206150000-tests.md` To: app.

**OutlineCorners pixel checks: 187 s → ~20 s.** Per-pixel Swift loops are slow in the `-Onone` test build, so the checks now use vImage, `memcmp` and `memchr` kernels (`LayoutInk`). A new test proves those kernels equal the per-pixel reference.

**AI deadline and stream tests: 30 s + 20 s → ~1 s each.**
- The fake engine splits a delay over the answer's words.
- The deadline test waited for a queued job that is only checked when it is dequeued.

**Space colour switch matrix: 55 s → 16 s.** It now samples at 1×, with `displayIfNeeded` + flush, and waits for the end of the crossfade instead of a fixed sleep.

**Instant Space switch metric: 21.7 s → ~7 s.** The "loaded, hidden" row now waits 6 s instead of 20 s, and its metric line is renamed `loaded-hidden-6s`. QA confirmed that no timer acts between 6 and 20 s with warming off.

**Site-access prompts: 17.5 s → 13 s.**
- The first card still uses the real 0.5 s guard.
- The later ones use 0.1 s.

**Every session: up to 3 s saved.** Sessions no longer wait for WebKit to remove their data stores (#781).

Nothing was dropped as an exact duplicate: 1,283 old tests were merged and 108 were kept (renamed or moved). Where two parts made the same check, both stayed.

## QA findings worth knowing

- **Merge hazards (fixed):**
  - Helpers with the same name but different bodies resolved silently to the wrong overload. In one case, adversarial cases went to a 404 route.
  - Absolute request counts were taken on the shared fixture log.
  - A `NoteEditorView.saveDelay` of 30 s and held `AereMotion` clocks leaked into the next part.
  - A per-class `relaunchChained` helper skipped the defaults-suite cleanup and leaked 22 `<bundle>.uitest.<uuid>.plist` files with real keys.
- **Surviving mutations (layout):**
  - **M4:** the `beginBackdrop` fallback colour (#505) is only checked through its result.
  - **M6:** moving the pen's start point outside the corner window (#643) goes unseen.
  - **M8:** #430 (layout reading back animated frames) is caught only by the opt-in `RealSiteRenderingE2ETests`.

  All three were the same on the base.
- **Possible app issues, not test bugs:**
  - `AIQueue` checks a queued job's deadline only when it dequeues it.
  - A Settings window reopened right after a mid-animation close is 666 pt, not 676 pt, at +0.4 s; it settles by 1.2 s.
  - `CaptureStore.save` prunes (lists and decodes every sidecar) on every save. Filed with the renumber issue.
- **Not covered (also not at base):**
  - the real 0.6 s link-preview hover delay;
  - lessons #724 and #726 (no test).

## Rules for new tests

1. **Put a test in its feature's class**, `Features/<Feature>E2ETests.swift`. Past ~1,500 lines, add `<Feature>E2ETests+<Topic>.swift` with `extension <Feature>E2ETests`. Don't start a new class per milestone, QA round or bug. Opt-in tests (network, real model, real data, videos) stay in their own `Real*` or demo classes, which skip without their environment variable.
2. **Prefer a new scenario in an existing test** when the setup is the same: `try await scenario("<what it guards> (#NNN)") { … }`.
   - A test holds at most 5 scenarios.
   - Every scenario's name says the behaviour and its lesson numbers.
   - The test's doc comment lists "Guards lessons: #…", with one-digit lessons written as `#005`.
   - A scenario that can `XCTSkip` doesn't belong in a merged test.
3. **Each scenario starts from a known state.**
   - `relaunchSession(…)`, or `resetScenarioState()` for a fresh fixture server and session.
   - Reset every static hook at its start (`defer`) and in `tearDownWithError`.
   - Count fixture requests from a baseline or `clearRequests()` taken in that scenario.
4. **No overrides for speed.** Don't add relaunch or teardown overrides, and never shut a session down by hand: the harness is already fast (#781) and also cleans the defaults suite. A class that must see stores gone right after a session sets `waitsForDataStoreRemoval = true`.
5. **Waits:**
   - A positive wait is `waitUntil { … }`.
   - A negative wait ("nothing happens") is the app's own constant + ≤ 0.2 s, with the constant named in a comment.
   - A test that shortens a guard for speed keeps one scenario on the real value.
   - An expected-empty query needs a positive control in the same query.
6. **Speed in the test build:** pixel or array work over large images uses Accelerate or libc (`-Onone` makes Swift loops slow). Seed sidebar items across Spaces, not thousands into one.
7. **Prove it bites.** When guarding a lesson, break the app on purpose once and check the test fails with the scenario's name. When the app has layered guards, break every layer.
8. **Helpers:**
   - Shared ones go in `Harness/<Area>Support.swift`.
   - One copy per class; an extension file reuses the class's helper rather than adding a private twin.
   - Before merging two helpers with the same name, compare their bodies.

## Lessons #780–#799

- **#780** — **The Networking process now restarts every 30 tests inside a class, not just in class `setUp`.** One WebKit Networking process runs out of sandbox extensions after a few hundred data stores (#242). With 30–90 tests in one merged class, the restart in class `setUp` alone would come too late, and downloads would start failing part-way through the class. (`AereE2ETestCase.networkRestartInterval`)
- **#781** — **Sessions no longer wait for their data stores to be removed.** A session waited up to 3 s for WebKit to drop its stores. Now `teardownSession` / `relaunchSession` clean everything else at once (defaults suite, temp folder, in-memory passwords). Stores are swept every 30 tests and at class end, through the ledger. This was the largest single time saving. Per-class overrides that skipped the wait by hand also skipped the defaults cleanup.
- **#782** — **`scenario("<OldClass>.<oldTest> (#lessons)") { … }` names a merged test's failures.** It overrides `record(_:)`, so every failure recorded inside it is prefixed with its name (nested names are joined with " › "). A merged test's failure still names the behaviour and lesson it guards.
- **#783** — **Two merged classes with a same-named helper:** if the parameter lists differ, Swift silently picks the other overload. That sent adversarial routes to a 404. Compare the bodies, and rename per source when they differ.
- **#784** — **Scenarios of one test share the fixture server.** That includes its routes, request log and cookies. Counts must start from a baseline taken in the scenario, or the scenario must start with `resetScenarioState()`.
- **#785** — **A static hook set by one scenario leaks into the next.** Examples: a held `AereMotion` clock, `NoteEditorView.saveDelay = 30`. Reset hooks at the start of each scenario (with a `defer`) and in `tearDownWithError`.
- **#786** — **Inside a merged test:**
  - an early `return` ends only its scenario;
  - an `XCTSkip` skips every later scenario, so skippable parts stay separate tests;
  - with `continueAfterFailure = false`, a failed scenario aborts the rest.
- **#787** — **A mutation that removes one of two layered guards survives.** Examples: native check + page script; parser prefilter + delegate; press-time check + fallback. When proving a lesson is guarded, mutate every layer.
- **#788** — **A `.cancelled` / `claimed == false` assertion can't tell "rejected for good" from "not decided yet".** Feed the rest of the gesture and assert it still isn't claimed.
- **#789** — **Re-measure the base before claiming a speed-up.** Per-test durations recorded before a harness fix (#781) overstated one stream's time to win by 3×. Rerun the old classes on the current harness first.
- **#790** — **`@_optimize(speed)` does nothing in the Debug (`-Onone`) test build.** Pixel helpers over 3–4 M pixels must use vImage, `memcmp` or `memchr`, not Swift loops (187 s → 20 s). An integral image built per picture was slower than small windows around the ink pixels.
- **#791** — **Seeding thousands of sidebar items into one Space is quadratic in the app.** `placeToday` → `renumber` re-saves every sibling, and each insert notifies. The queued writes are paid again at teardown (31 s draining at 2,000 rows). Seed across Spaces unless the test measures exactly that. (Request To: app filed.)
- **#792** — **A speed edit that shortens a guard must keep one scenario on the real value.** Examples: a press delay, a cooldown. "Wait the shortened guard + 0.1 s, then press" doesn't prove the shipped value.
- **#793** — **A stored `let` in an `extension` of an `XCTestCase` doesn't compile.** Use a computed `var`, or a `static let`. Old per-class stored state (scratch folders, counters) must move to the class body and be reset per scenario.
- **#794** — **The coverage scanner reads lesson numbers as `#NNN` with three digits**, so write one-digit lessons as `#005`.
- **#795** — **A "never appears" check over an async answer needs a positive control in the same query.** An example is a row that must arrive first. A settle delay alone passes even when the query never ran.
- **#796** — **`FakeAIEngine` spreads a delay over the answer's words.** `setDelay(30 s)` with a three-word answer is 10 s per step. A test that waits for two steps waits 20 s. Use longer answers and shorter delays.
- **#797** — **A memory delta after a fixed sleep is a transient, not a leak.** Wait for the footprint to settle. Confirm a suspected leak with a long run: 12 whole-page captures in a row stayed flat.
- **#798** — **cfprefsd writes back an empty `<bundle id>.uitest.<uuid>.plist` after the test removes it.** `tools/e2e.sh` now deletes this slot's empty ones (≤ 256 bytes, an empty dictionary) after a run and prints how many are left. The harness also sweeps them every 30 tests.
- **#799** — **Merging many old tests into one hides the test count but not the time.** Session start plus teardown is ~0.06 s, so merging alone saved almost nothing. The time came from waits (#781), slow seeding (#791), `-Onone` pixel loops (#790), and fake-engine delays (#796). Profile the slow tests first.

## Decisions for the owner

1. **Layout M6 (#643):** moving the pen's start point outside the corner window goes unseen. That was the same on the base. Should a check be added?
2. **Instant Space switch metric** now waits 6 s instead of 20 s, renamed `loaded-hidden-6s`. The table in `docs/features/instant-space-switch.md` (lead-owned) still says 20 s.
3. **PrintSave's 4.2 s timer-wait part** runs in Light only (it ran in Light and Dark). The timer has no appearance input (`PageOutputCommands.swift:190`).
4. **Space colour pixel checks** now sample at 1× instead of the backing scale.
5. **Lines grew 5 %** while tests fell 63 %. Should a second pass rewrite bodies to shrink lines, at the cost of the trace to the old tests?
6. **Filed To: app:** O(n²) sidebar insert (`renumber`) and per-save capture pruning. Possible design question: `AIQueue`'s deadline is checked only at dequeue.

## Appendices

### A. Coverage map (old test → what happened)

One line per test of the base (main `b76938f`, 1,391 tests in 151 classes), grouped by old class. "kept" = same checks, maybe renamed or moved; "merged" = its body runs as a `scenario(…)` part of the named test; "dropped" = an exact duplicate of the named test (reason given).

**AIFoundationSmokeE2ETests** (ai stream)

- `testAIIsOffByDefaultAndRefusesEveryFeature` → merged `AIFoundationE2ETests.testOffByDefaultFakeEngineSettingsTabAndBuiltExecutable`
- `testRealEngineIsNeverUsedUnderTests` → merged `AIFoundationE2ETests.testOffByDefaultFakeEngineSettingsTabAndBuiltExecutable`
- `testSettingsAITabIsThere` → merged `AIFoundationE2ETests.testOffByDefaultFakeEngineSettingsTabAndBuiltExecutable`
- `testSwitchesPersistAcrossRelaunchWithSameStorage` → merged `AIFoundationE2ETests.testSwitchesPersistAndEveryUnavailableReasonShows`
- `testEachUnavailableReasonShowsInStatusAndNotice` → merged `AIFoundationE2ETests.testSwitchesPersistAndEveryUnavailableReasonShows`
- `testNoticeActionsAndWords` → merged `AIFoundationE2ETests.testNoticeModelFlipOnboardingToggleAndFakeRequests`
- `testModelNotReadyFlipsToAvailable` → merged `AIFoundationE2ETests.testNoticeModelFlipOnboardingToggleAndFakeRequests`
- `testOnboardingAIToggleStoresTheChoice` → merged `AIFoundationE2ETests.testNoticeModelFlipOnboardingToggleAndFakeRequests`
- `testFreeTextAndGuidedRequestThroughTheFake` → merged `AIFoundationE2ETests.testNoticeModelFlipOnboardingToggleAndFakeRequests`
- `testBuiltExecutableNamesNoServerSideModel` → merged `AIFoundationE2ETests.testOffByDefaultFakeEngineSettingsTabAndBuiltExecutable`

**ATCInAppLinksSmokeE2ETests** (web stream)

- `testInAppLinksFollowRulesOnlyWhenSwitchedOn` → merged `AirTrafficControlE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOnAndIgnoreOddLinks`

**AddressAutofillSmokeE2ETests** (daily stream)

- `testSuggestionsFillOnlyAfterARealChoice` → merged `AddressAutofillE2ETests.testNothingReachesThePageBeforeARealChoice`
- `testHeuristicFormsAndNonAddressForms` → merged `AddressAutofillE2ETests.testHeuristicFormsAndSectionsFillSeparately`
- `testSectionsFillSeparatelyAndCardFieldsAreNeverTouched` → merged `AddressAutofillE2ETests.testHeuristicFormsAndSectionsFillSeparately`
- `testHiddenOffscreenTinyAndReadOnlyFieldsAreNeverFilled` → merged `AddressAutofillE2ETests.testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled`
- `testSavePromptAfterSubmitThenUpdateAndOptOut` → merged `AddressAutofillE2ETests.testSavePromptAfterSubmitUpdateOptOutAndSpamRules`
- `testIncognitoRefusesAndTheSettingsSwitchPersists` → merged `AddressAutofillE2ETests.testIncognitoRefusesProfilesAreSeparateAndRedactionHolds`
- `testAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn` → merged `AddressAutofillE2ETests.testAddressesCardAndBannerLayoutInLightAndDark`
- `testSuggestionsBannerAndCardInLightAndDark` → merged `AddressAutofillE2ETests.testAddressesCardAndBannerLayoutInLightAndDark`
- `testAVersion12StoreMigratesAndAddressesSurviveARelaunch` → merged `AddressAutofillE2ETests.testAV12StoreMigratesAndValueRulesHold`
- `testValueRulesMatchingAndSchema` → merged `AddressAutofillE2ETests.testAV12StoreMigratesAndValueRulesHold`

**AdversarialAIFoundationE2ETests** (ai stream)

- `testPolicyMatrixOnPureValues` → merged `AIFoundationE2ETests.testPowerPolicyIncognitoAndFeatureSwitches`
- `testLaunchFlagsSetThePowerStateAndServiceAppliesIt` → merged `AIFoundationE2ETests.testPowerPolicyIncognitoAndFeatureSwitches`
- `testAutomaticRequestIsCheckedAgainWhenItStarts` → merged `AIFoundationE2ETests.testPowerPolicyIncognitoAndFeatureSwitches`
- `testIncognitoNeverUsesAIAndRecordsNothing` → merged `AIFoundationE2ETests.testPowerPolicyIncognitoAndFeatureSwitches`
- `testOffFeatureAndUnsupportedLanguage` → merged `AIFoundationE2ETests.testPowerPolicyIncognitoAndFeatureSwitches`
- `testQueueRunsByPriorityThenArrival` → merged `AIFoundationE2ETests.testQueueOrderPreemptionAndCancellingARunningRequest`
- `testHigherPriorityPreemptsAndRequeuesTheRunningRequest` → merged `AIFoundationE2ETests.testQueueOrderPreemptionAndCancellingARunningRequest`
- `testSamePriorityDoesNotPreempt` → merged `AIFoundationE2ETests.testQueueOrderPreemptionAndCancellingARunningRequest`
- `testCancellingARunningRequestStopsItAndTheNextOneStarts` → merged `AIFoundationE2ETests.testQueueOrderPreemptionAndCancellingARunningRequest`
- `testEndingAStreamEarlyCancelsTheRequest` → merged `AIFoundationE2ETests.testCancellingEndingAStreamAndDeadlines`
- `testCancellingAQueuedRequestNeverStartsIt` → merged `AIFoundationE2ETests.testCancellingEndingAStreamAndDeadlines`
- `testAlreadyCancelledCallerNeverReachesTheModel` → merged `AIFoundationE2ETests.testCancellingEndingAStreamAndDeadlines`
- `testDeadlineEndsASlowRequestWithTimedOut` → merged `AIFoundationE2ETests.testCancellingEndingAStreamAndDeadlines`
- `testRequestThatFinishesBeforeItsDeadlineLeavesNoTimerBehind` → merged `AIFoundationE2ETests.testCancellingEndingAStreamAndDeadlines`
- `testMalformedGuidedOutputIsMalformedOutput` → merged `AIFoundationE2ETests.testMalformedOutputFailureCasesAndAppleErrorMapping`
- `testEveryFailureCaseReachesTheCaller` → merged `AIFoundationE2ETests.testMalformedOutputFailureCasesAndAppleErrorMapping`
- `testAppleErrorFamiliesMapToAIFailure` → merged `AIFoundationE2ETests.testMalformedOutputFailureCasesAndAppleErrorMapping`
- `testUntrustedBlocksAreDelimitedEscapedAndTheTaskComesLast` → merged `AIFoundationE2ETests.testHostilePromptDataAndTokenBudgets`
- `testPromptRenderingEdgeCases` → merged `AIFoundationE2ETests.testHostilePromptDataAndTokenBudgets`
- `testBudgetAtFourAndEightKContext` → merged `AIFoundationE2ETests.testHostilePromptDataAndTokenBudgets`
- `testChunkingInvariantsAtBothContextSizes` → merged `AIFoundationE2ETests.testChunkingAndPacking`
- `testChunkingOneEnormousSentenceAndCJK` → merged `AIFoundationE2ETests.testChunkingAndPacking`
- `testPackingTabLinesIntoBatches` → merged `AIFoundationE2ETests.testChunkingAndPacking`
- `testIdleServiceHoldsNoWork` → merged `AIFoundationE2ETests.testIdleServiceSettingsFlipAndMetrics`
- `testSettingsFlipWhileARequestIsQueuedFailsItAtStart` → merged `AIFoundationE2ETests.testIdleServiceSettingsFlipAndMetrics`
- `testMetricsCountEverythingWithoutPageText` → merged `AIFoundationE2ETests.testIdleServiceSettingsFlipAndMetrics`

**AdversarialAddressesE2ETests** (daily stream)

- `testNothingReachesThePageBeforeAChoice` → merged `AddressAutofillE2ETests.testNothingReachesThePageBeforeARealChoice`
- `testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled` → merged `AddressAutofillE2ETests.testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled`
- `testChangesBetweenTheCardAndTheChoiceKeepTheRules` → merged `AddressAutofillE2ETests.testChangesBetweenCardAndChoiceAndCardDataNeverOffered`
- `testCardDataIsNeverOfferedFilledOrStored` → merged `AddressAutofillE2ETests.testChangesBetweenCardAndChoiceAndCardDataNeverOffered`
- `testClicksTimedToTheCardAndPagesWithoutFocusFillNothing` → kept `AddressAutofillE2ETests.testClicksTimedToTheCardAndPagesWithoutFocusFillNothing`
- `testFramesNeverGetSuggestionsOrFills` → merged `AddressAutofillE2ETests.testFramesPanesPeekAndLittleArcFillOnlyTheirOwnPage`
- `testSplitPanesPeekAndLittleArcFillOnlyTheirOwnPage` → merged `AddressAutofillE2ETests.testFramesPanesPeekAndLittleArcFillOnlyTheirOwnPage`
- `testChoicesRacingNavigationsNeverFillAnotherDocument` → kept `AddressAutofillE2ETests.testChoicesRacingNavigationsNeverFillAnotherDocument`
- `testSavePromptRulesSpamSwapsAndOddValues` → merged `AddressAutofillE2ETests.testSavePromptAfterSubmitUpdateOptOutAndSpamRules`
- `testProfilesForgetSiteAndRedaction` → merged `AddressAutofillE2ETests.testIncognitoRefusesProfilesAreSeparateAndRedactionHolds`
- `testAddressesCardWithHostileInputInLightAndDark` → merged `AddressAutofillE2ETests.testAddressesCardAndBannerLayoutInLightAndDark`

**AdversarialCaptureQAE2ETests** (easels stream)

- `testEveryWayOutOfThePickerLeavesNoOverlayAndGivesTheKeyboardBack` → merged `CaptureE2ETests.testEveryWayOutOfThePickerLeavesNoOverlayAndASelectionOrPeekChangeCancels`
- `testChangingTheSelectionWhilePickingCancelsAndLeavesNothing` → merged `CaptureE2ETests.testEveryWayOutOfThePickerLeavesNoOverlayAndASelectionOrPeekChangeCancels`
- `testAPeekOpenedOrClosedWhilePickingNeverLeavesAPickerOverTheWrongPage` → merged `CaptureE2ETests.testEveryWayOutOfThePickerLeavesNoOverlayAndASelectionOrPeekChangeCancels`
- `testCollapsingTheSidebarWhilePickingKeepsTheVeilOnThePage` → merged `CaptureE2ETests.testThePickerStaysCoherentWhenTheSidebarCollapsesTheWindowResizesOrTwoWindowsPick`
- `testResizingTheWindowAndTheCommandBarWhilePickingStayCoherent` → merged `CaptureE2ETests.testThePickerStaysCoherentWhenTheSidebarCollapsesTheWindowResizesOrTwoWindowsPick`
- `testTwoWindowsEachHaveTheirOwnPicker` → merged `CaptureE2ETests.testThePickerStaysCoherentWhenTheSidebarCollapsesTheWindowResizesOrTwoWindowsPick`
- `testDegenerateReversedAndOutOfBoundsDrags` → merged `CaptureE2ETests.testPickerLookInLightAndDarkDegenerateDragsReduceMotionAndSplitDividers`
- `testPickerAndCaptureWithReduceMotionAndOverASplitDivider` → merged `CaptureE2ETests.testPickerLookInLightAndDarkDegenerateDragsReduceMotionAndSplitDividers`
- `testPagesThatAreOdd` → merged `CaptureE2ETests.testOddPagesCrashesAndNavigationsMidCaptureAreRefusedNotHungAndLeaveNothingBehind`
- `testAPageThatCrashesMidCaptureIsRefusedNotHung` → merged `CaptureE2ETests.testOddPagesCrashesAndNavigationsMidCaptureAreRefusedNotHungAndLeaveNothingBehind`
- `testZoomedWholePageAndCrossOriginFramesAndPDF` → merged `CaptureE2ETests.testWholePageCaptureOfTallZoomedAndOddLayoutsIsCutAtTheCap`
- `testFixedHeaderWideAndEndlesslyGrowingPages` → merged `CaptureE2ETests.testWholePageCaptureOfTallZoomedAndOddLayoutsIsCutAtTheCap`
- `testAddToAnEaselThatWasDeletedArchivedOrDeletedWhileEncoding` → merged `CaptureE2ETests.testAddToEaselNewAndExistingDeletedArchivedOrInAnotherWindow`
- `testAnEaselOpenInAnotherWindowGetsTheClipAtAnExtremeZoomPlacedWhereItShows` → merged `CaptureE2ETests.testAddToEaselNewAndExistingDeletedArchivedOrInAnotherWindow`
- `testFiftyCapturesInARowIntoOneEasel` → merged `CaptureE2ETests.testAddToEaselNewAndExistingDeletedArchivedOrInAnotherWindow`
- `testSaveFailuresAreNoticesAndCopyTouchesOnlyThePrivatePasteboard` → merged `CaptureE2ETests.testCopyAndSaveGoWhereTheyShouldAndSaveFailuresAreNotices`
- `testTheStoreHoldsItsCapsUnderRapidConcurrentSavesWithFilesAndSidecarsInStep` → merged `CaptureE2ETests.testTheCaptureStoreKeepsFilesAndSidecarsHoldsItsCapsAndNeverKeepsCredentials`
- `testTitlesAreCleanedLongAddressesAreBoundedAndCredentialsNeverReachTheSidecar` → merged `CaptureE2ETests.testTheCaptureStoreKeepsFilesAndSidecarsHoldsItsCapsAndNeverKeepsCredentials`
- `testIncognitoWritesNothingAnywhereUnderTheStorageRootAndNormalFoldersArePrivate` → merged `CaptureE2ETests.testIncognitoKeepsNothingAndADeletedProfileLeavesNoFilesBehind`
- `testDeletingAProfileWhileACaptureIsInFlightLeavesNoFilesBehind` → merged `CaptureE2ETests.testIncognitoKeepsNothingAndADeletedProfileLeavesNoFilesBehind`
- `testEveryCaptureRouteIsQuietOnANoteAndAPeekOverItGivesThePageBack` → merged `CaptureE2ETests.testWhichPageIsCapturedAPeekTheFocusedSplitPaneAndNothingOnAnEaselOrNote`
- `testAWholePageCaptureLeavesNothingBehindOnceTheCardCloses` → merged `CaptureE2ETests.testOddPagesCrashesAndNavigationsMidCaptureAreRefusedNotHungAndLeaveNothingBehind`

**AdversarialDownloadsE2ETests** (web stream)

- `testHostileSuggestedNamesStayInsideTheDownloadsFolder` → merged `PageRobustnessE2ETests.testHostileDownloadNamesStayInsideTheFolderAndSameNamesGetDistinctFiles`
- `testSanitizerRules` → merged `PageRobustnessE2ETests.testHostileDownloadNamesStayInsideTheFolderAndSameNamesGetDistinctFiles`
- `testSimultaneousDownloadsWithTheSameNameGetDistinctFiles` → merged `PageRobustnessE2ETests.testHostileDownloadNamesStayInsideTheFolderAndSameNamesGetDistinctFiles`

**AdversarialEaselCanvasQAE2ETests** (easels stream)

- `testHostileDocumentsNeverBreakTheCanvas` → merged `EaselCanvasE2ETests.testHostileOldAndEmptyDocumentsNeverBreakTheCanvas`
- `testAnOldDocumentWithContentAtNegativeCoordinatesCanBeReached` → merged `EaselCanvasE2ETests.testHostileOldAndEmptyDocumentsNeverBreakTheCanvas`
- `testAHostileDocumentOpensThroughTheRealStoreAndARelaunch` → merged `EaselCanvasE2ETests.testHostileOldAndEmptyDocumentsNeverBreakTheCanvas`
- `testDraggingLeftAndUpTwelveTimesNeverDriftsOrJumpsAnything` → merged `EaselCanvasE2ETests.testDragsStayStableUnderRepeatsTabSwitchesReleasesOutsideAndEscape`
- `testDeletingEverythingLeavesAnEmptyCanvasWithoutBreakingAnything` → merged `EaselCanvasE2ETests.testHostileOldAndEmptyDocumentsNeverBreakTheCanvas`
- `testATabSwitchInTheMiddleOfADragLeavesNothingTickingOrStale` → merged `EaselCanvasE2ETests.testDragsStayStableUnderRepeatsTabSwitchesReleasesOutsideAndEscape`
- `testReleasingOutsideTheWindowAndEscapeInTheMiddleOfADragStayConsistent` → merged `EaselCanvasE2ETests.testDragsStayStableUnderRepeatsTabSwitchesReleasesOutsideAndEscape`
- `testRapidZoomKeysDuringTheAnimationLandOnTheRightStepAndLeaveNothingRunning` → merged `EaselCanvasE2ETests.testZoomKeysAnimateLandOnTheRightStepAndFollowCustomBindings`
- `testZoomKeysFollowACustomBindingAndStayWithThePeekedPageOverAnEaselAndNeverTouchTabsFromAnEasel` → merged `EaselCanvasE2ETests.testZoomKeysAnimateLandOnTheRightStepAndFollowCustomBindings`
- `testPinchWhileATextCardIsBeingEditedAndEditingAtTheZoomExtremes` → merged `EaselCanvasE2ETests.testPinchZoomIsCenteredAndEditingWorksAtTheZoomExtremes`
- `testAPlainClickOnATextCardBelowThirtyPercentCanStillStartEditing` → merged `EaselCanvasE2ETests.testPinchZoomIsCenteredAndEditingWorksAtTheZoomExtremes`
- `testInkDrawnAtFourHundredPercentIsStoredInCanvasCoordinates` → merged `EaselCanvasE2ETests.testInkAndPicturesStaySharpAndInCanvasCoordinatesAtEveryZoom`
- `testUndoingManyLeftUpMovesThenRelaunchAndUndoTheSavedStackKeepsPositionsConsistent` → merged `EaselCanvasE2ETests.testExtentScrollAndZoomPersistOldDocumentsOpenAndUndoStaysConsistent`
- `testCollapsingTheSidebarAndResizingTheWindowWhileScrolledAndZoomedRestoresTheViewExactly` → merged `EaselCanvasE2ETests.testTheViewLooksRightInLightAndDarkAndSurvivesCollapsesResizesAndTwoWindows`
- `testTwoWindowsShowingTheSameEaselKeepTheirOwnViewAndTheLastSavedWins` → merged `EaselCanvasE2ETests.testTheViewLooksRightInLightAndDarkAndSurvivesCollapsesResizesAndTwoWindows`
- `testAnEaselCannotJoinASplitView` → merged `EaselCanvasE2ETests.testAnEaselCannotJoinASplitAndPageOnlyActionsAndCommandWDoTheRightThing`
- `testThousandsOfItemsStayBoundedAtTenPercent` → merged `EaselCanvasE2ETests.testHugeEaselsStayBoundedAndUndoTouchesOnlyOneCard`
- `testMixedStackWithAnArchivedEaselDeletedFromTheDrawerSkipsToTheNextEntry` → merged `EaselCanvasE2ETests.testTheClosedItemsStackSkipsDeletedEntriesKeepsFiftyAndNeverTakesIncognito`
- `testTheStackKeepsTheLastFiftyAndTenQuickReopensRestoreTheNewestTenInOrderWithoutDuplicates` → merged `EaselCanvasE2ETests.testTheClosedItemsStackSkipsDeletedEntriesKeepsFiftyAndNeverTakesIncognito`
- `testIncognitoNeverPushesAnEaselAndHasItsOwnStack` → merged `EaselCanvasE2ETests.testTheClosedItemsStackSkipsDeletedEntriesKeepsFiftyAndNeverTakesIncognito`
- `testTwoWindowsHaveTheirOwnStacksAndAnEaselRestoredBehindOneWindowIsSkippedThere` → merged `EaselCanvasE2ETests.testStacksAreOwnedByWindowsProfilesAndSpaces`
- `testReopeningAnEaselArchivedUnderAnotherProfileDoesNotMoveItIntoThisProfile` → merged `EaselCanvasE2ETests.testStacksAreOwnedByWindowsProfilesAndSpaces`
- `testAPinnedEaselClosedInADeletedSpaceIsSkippedAndSpaceDeleteLeavesNoStaleCanvas` → merged `EaselCanvasE2ETests.testStacksAreOwnedByWindowsProfilesAndSpaces`
- `testEveryRouteOfAPageOnlyActionDoesNothingOnAnEaselWithoutBeepsOrNotices` → merged `EaselCanvasE2ETests.testAnEaselCannotJoinASplitAndPageOnlyActionsAndCommandWDoTheRightThing`
- `testCommandWOnAnEaselInsideASplitContextAndWithAPeekOpenClosesTheRightThing` → merged `EaselCanvasE2ETests.testAnEaselCannotJoinASplitAndPageOnlyActionsAndCommandWDoTheRightThing`

**AdversarialFasterMotionE2ETests** (motion stream)

- `testCurveValueMatchesADenseInverseAndTheCoreAnimationPoints` → merged `MotionE2ETests.testTokenLengthsSitesAndCurveMath`
- `testInitialSlopeIsFiniteOrExplicitlyInfinite` → merged `MotionE2ETests.testTokenLengthsSitesAndCurveMath`
- `testSettleDurationStaysFiniteAndBetweenTheFloorAndTheLongestForAnyInput` → merged `MotionE2ETests.testSettleRunningBlendsReduceMotionAndColourFade`
- `testCommandSThenCommandTAtOnceActOnTheNewStateAndLeaveNothingRunning` → merged `MotionE2ETests.testOverlappingShortTransitionsLeaveNothingRunning`
- `testCommandSThreeTimesFastEndsCollapsedWithBalancedCountersAndNoClock` → merged `MotionE2ETests.testOverlappingShortTransitionsLeaveNothingRunning`
- `testControlTabThreeTimesDuringCrossfadesLandsOnThePageThreeAheadAndLeavesNoGhost` → merged `MotionE2ETests.testOverlappingShortTransitionsLeaveNothingRunning`
- `testEscRightAfterOpeningACardPeekOrTheCommandBarClosesItOnceAndLeavesNothing` → merged `MotionE2ETests.testOverlappingShortTransitionsLeaveNothingRunning`
- `testAClickOnASidebarRowWhileRowsSlideSelectsThatRow` → merged `MotionE2ETests.testSlidesSettleInOrderAndFingersHoldTheSwipe`
- `testAKeyLandingASettlingSlideLeavesNoOverlayOrCounterBehindAndSwitchesOnce` → merged `MotionE2ETests.testKeysAndClicksLandASpaceSlideFirst`
- `testAClickOnARowThatOnlyExistsInTheNextSpaceHitsItAfterTheClickLandedTheSlide` → merged `MotionE2ETests.testKeysAndClicksLandASpaceSlideFirst`
- `testASwitchStartedWhileAnotherSettlesLandsTheFirstThenSlidesToTheSecond` → merged `MotionE2ETests.testSlidesSettleInOrderAndFingersHoldTheSwipe`
- `testAKeyWhileTheFingersStillHoldTheSwipeNeverLandsIt` → merged `MotionE2ETests.testSlidesSettleInOrderAndFingersHoldTheSwipe`
- `testATabSwitchDuringASpaceSlideLeavesOnePageAndNoGhostWhenItLands` → merged `MotionE2ETests.testSlidesSettleInOrderAndFingersHoldTheSwipe`
- `testTheColourFadeStartsSoftlyFinishesAtZeroAndAnInterruptionHandsOver` → merged `MotionE2ETests.testSettleRunningBlendsReduceMotionAndColourFade`
- `testReduceMotionLeavesNoClockOrRunEvenWithEveryOverrideSet` → merged `MotionE2ETests.testSettleRunningBlendsReduceMotionAndColourFade`
- `testACardLeavingWhileTheCommandBarArrivesFinishesBothInOrder` → merged `MotionE2ETests.testOverlappingShortTransitionsLeaveNothingRunning`
- `testPeekOpenedDuringACollapseSurvivesItAndTheWindowSettlesCleanly` → merged `MotionE2ETests.testSlidesSettleInOrderAndFingersHoldTheSwipe`

**AdversarialHistoryE2ETests** (daily stream)

- `testHostileTitlesAndSearchTextNeverBreakTheCard` → merged `HistoryE2ETests.testVisitsAreGroupedSearchedAndHostileTitlesNeverBreakTheCard`
- `testReturnRightAfterTypingOpensTheMatchNotTheNewestPage` → merged `HistoryE2ETests.testOpeningAndDeletingRowsStayConsistentUnderRapidInput`
- `testDeletedRowsNeverComeBackAndRapidDeletesAllLand` → merged `HistoryE2ETests.testOpeningAndDeletingRowsStayConsistentUnderRapidInput`
- `testFastTypingAndCommandYSpamKeepOneConsistentCard` → merged `HistoryE2ETests.testCommandYMenuItemsCommandBarAndFastTyping`
- `testControlsWhileClearingNeverStartASecondClearOrStrandTheFlag` → merged `HistoryE2ETests.testControlsWhileClearingAndKeyboardEscFocusAndTheForgetButtonResets`
- `testRangeBoundariesAreExactAndOtherProfilesAreUntouched` → merged `HistoryE2ETests.testClearingRangesAndProfilesRemoveExactlyWhatTheyShould`
- `testForgetAndClearNeverTouchAnotherProfilesHistoryOrCookies` → merged `HistoryE2ETests.testClearingRangesAndProfilesRemoveExactlyWhatTheyShould`
- `testForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites` → merged `HistoryE2ETests.testForgetThisSiteSiteHeuristicAndIPv6Loopback`
- `testSiteOfHostOnTrickyInputs` → merged `HistoryE2ETests.testForgetThisSiteSiteHeuristicAndIPv6Loopback`
- `testClearingInOneWindowWhileAnotherShowsHistoryAndIncognitoStaysOut` → merged `HistoryE2ETests.testIncognitoRecordsNothingAndClearingInOneWindowLeavesOthersAlone`
- `testAfterAClearNewHistoryIsSearchableAndDeletionsHoldAcrossRelaunches` → merged `HistoryE2ETests.testDeletionsAndClearsSurviveRelaunchesAndNewHistoryIsSearchable`
- `testKeyboardEscFocusAndTheForgetButtonResets` → merged `HistoryE2ETests.testControlsWhileClearingAndKeyboardEscFocusAndTheForgetButtonResets`
- `testCardsFitASmallWindowAndTheLastRowIsReachableInLightAndDark` → merged `HistoryE2ETests.testCardsInLightAndDarkAndInASmallWindow`

**AdversarialImportersQAE2ETests** (easels stream)

- `testHostileMozLz4StreamsOnlyThrow` → merged `ImportersE2ETests.testMozLz4RoundTripsHostileStreamsOnlyThrowAndTheCapIsBounded`
- `testStreamAtTheCapDecodesInBoundedTimeAndOneOverIsRefused` → merged `ImportersE2ETests.testMozLz4RoundTripsHostileStreamsOnlyThrowAndTheCapIsBounded`
- `testSessionJSONWithWrongTypesNeverCrashes` → merged `ImportersE2ETests.testHostileAndHugeSessionJSONIsCappedSanitizedAndNeverCrashes`
- `testManyWorkspacesAndHostileNamesAreCappedAndSanitized` → merged `ImportersE2ETests.testHostileAndHugeSessionJSONIsCappedSanitizedAndNeverCrashes`
- `testDuplicateWorkspaceIDsDoNotDuplicatePinnedTabs` → merged `ImportersE2ETests.testSessionShapesDuplicatesNonWebAddressesAndMissingWorkspaces`
- `testOnlyWebAddressesSurviveAndFoldersStayBounded` → merged `ImportersE2ETests.testSessionShapesDuplicatesNonWebAddressesAndMissingWorkspaces`
- `testPinnedTabsReferencingMissingWorkspacesAreDropped` → merged `ImportersE2ETests.testSessionShapesDuplicatesNonWebAddressesAndMissingWorkspaces`
- `testTwentyThousandTabsInTenThousandWorkspacesStayBounded` → merged `ImportersE2ETests.testHostileAndHugeSessionJSONIsCappedSanitizedAndNeverCrashes`
- `testProfilesIniEdgeCases` → merged `ImportersE2ETests.testProfilesIniSymlinksDevicesAndLockedDatabasesAreHandled`
- `testSeveralZenProfilesAndAProfileSymlinkedOutsideTheDataFolder` → merged `ImportersE2ETests.testProfilesIniSymlinksDevicesAndLockedDatabasesAreHandled`
- `testSessionFileThatIsAFolderALinkToADeviceOrHuge` → merged `ImportersE2ETests.testProfilesIniSymlinksDevicesAndLockedDatabasesAreHandled`
- `testLockedAndWALPlacesDatabaseIsReadFromACopyWithoutHanging` → merged `ImportersE2ETests.testProfilesIniSymlinksDevicesAndLockedDatabasesAreHandled`
- `testUnreadableFilesInsideAListableFolderNameTheRightBrowser` → merged `ImportersE2ETests.testUnreadableFoldersAndFilesNameTheRightBrowserAndTheFullDiskAccessCardAppears`
- `testFullDiskAccessCardForAnUnreadableChromeFileAndRecordedPrivacyPress` → merged `ImportersE2ETests.testUnreadableFoldersAndFilesNameTheRightBrowserAndTheFullDiskAccessCardAppears`
- `testTilesAreUniqueFitTheirCardAndWorkUnderReduceMotion` → merged `ImportersE2ETests.testEveryBrowserTileHasAnIconAndFallbackAndTheBundleIdentifiersAreComplete`
- `testReplayedImportListFromTheRunningBrowserShowsEveryIcon` → merged `ImportersE2ETests.testEveryBrowserTileHasAnIconAndFallbackAndTheBundleIdentifiersAreComplete`
- `testImportingZenTwiceAndRelaunchKeepsEverythingOnce` → merged `ImportersE2ETests.testImportRunsAreIdempotentSurviveClosingOnboardingAndIgnoreASecondPress`
- `testClosingOnboardingMidImportAppliesNothingAndDoesNotCrash` → merged `ImportersE2ETests.testImportRunsAreIdempotentSurviveClosingOnboardingAndIgnoreASecondPress`
- `testSecondPressWhileAnImportRunsIsIgnored` → merged `ImportersE2ETests.testImportRunsAreIdempotentSurviveClosingOnboardingAndIgnoreASecondPress`

**AdversarialInputE2ETests** (web stream)

- `testHistorySearchTreatsFTSSyntaxAsPlainText` → merged `PageRobustnessE2ETests.testHistorySearchScriptURLsAndHugeAddresses`
- `testTypedScriptURLsAreSearchedNotRun` → merged `PageRobustnessE2ETests.testHistorySearchScriptURLsAndHugeAddresses`
- `testWhitespaceAndHugeAddressesLoadAndThePillStaysShort` → merged `PageRobustnessE2ETests.testHistorySearchScriptURLsAndHugeAddresses`
- `testThePillNeverShowsCredentialsAndShowsIDNsAsPunycode` → merged `PageRobustnessE2ETests.testPillCredentialsFileAndDataNavigationAndExternalIntake`
- `testPagesCannotNavigateTheTopFrameToFileOrDataURLs` → merged `PageRobustnessE2ETests.testPillCredentialsFileAndDataNavigationAndExternalIntake`
- `testExternalIntakeOnlyOpensWebURLs` → merged `PageRobustnessE2ETests.testPillCredentialsFileAndDataNavigationAndExternalIntake`

**AdversarialInstantSwitchQAE2ETests** (swipe stream)

- `testPreviewNeverTakesAWebViewAnotherWindowIsShowing` → merged `SpaceSwitchE2ETests.testPreviewAnotherWindowOtherProfilesAndIncognito`
- `testWarmSetFollowsClosingMovingPinningArchivingAndSpaceDeletion` → merged `SpaceSwitchE2ETests.testWarmNeighboursSweepMemoryPressureAndSetChanges`
- `testANeighbourOfAnotherProfileWarmsInItsOwnDataStoreAndSurvivesItsDeletion` → merged `SpaceSwitchE2ETests.testPreviewAnotherWindowOtherProfilesAndIncognito`
- `testControlOtherProfileDeletionWithWarmingOff` → merged `SpaceSwitchE2ETests.testPreviewAnotherWindowOtherProfilesAndIncognito`
- `testIncognitoWindowsNeverWarmAndTheMainWindowNeverWarmsTheirTabs` → merged `SpaceSwitchE2ETests.testPreviewAnotherWindowOtherProfilesAndIncognito`
- `testMemoryPressureDuringASlideNeverUnloadsThePageThatIsSlidingIn` → merged `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides`
- `testSlidesOntoSplitEaselNoteAndEmptySpaceShowNoPagePreviewAndWakeNothing` → merged `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides`
- `testPeekAndLittleArcOpenDuringASlide` → merged `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides`
- `testATargetWithADialogACrashADownloadOrABlankPage` → merged `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides`
- `testAutoPictureInPictureFiresOnceForASlideThatLeavesAPlayingVideo` → merged `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides`
- `testEveryInterruptionOfALivePreviewLeavesNothingInThePane` → merged `SpaceSwitchE2ETests.testLivePreviewInterruptionsNoClicksAndHiddenPageCost`
- `testThePreviewTakesNoClicksAndIsHiddenFromAccessibility` → merged `SpaceSwitchE2ETests.testLivePreviewInterruptionsNoClicksAndHiddenPageCost`
- `testIdleSweepAndAutoArchiveBehaveAsBeforeOutsideTheWarmSet` → merged `SpaceSwitchE2ETests.testWarmNeighboursSweepMemoryPressureAndSetChanges`
- `testWarmHiddenPagesKeepTheTimerBackOffAndTheirIdleCostIsPrinted` → merged `SpaceSwitchE2ETests.testLivePreviewInterruptionsNoClicksAndHiddenPageCost`
- `testMetricAttachingTheLivePageToTheCard` → merged `SpaceSwitchE2ETests.testInstantSwitchMetrics`

**AdversarialLibraryQAE2ETests** (notes stream)

- `testAnEaselArchivedElsewhereIsNotReportedDeletedWhileStillInTheArchive` → merged `LibraryE2ETests.testArchivedAndRestoredItemsKeepTheirRowsHonest`
- `testAnArchivedRowWhoseItemWasRestoredElsewhereStillOpensIt` → merged `LibraryE2ETests.testArchivedAndRestoredItemsKeepTheirRowsHonest`
- `testDeletingARowWhoseItemWasRestoredElsewhereDeletesTheLiveItem` → merged `LibraryE2ETests.testArchivedAndRestoredItemsKeepTheirRowsHonest`
- `testItemsCreatedRenamedAndDeletedWhileOpenAreFollowed` → merged `LibraryE2ETests.testTheCardFollowsCreatesRenamesAndDeletesAndTheMarkStaysOnItsItem`
- `testArmedDeleteStillTargetsTheSameItemWhenTheListReordersUnderIt` → merged `LibraryE2ETests.testTheCardFollowsCreatesRenamesAndDeletesAndTheMarkStaysOnItsItem`
- `testARowForADeletedEaselDoesNotActOnAnything` → merged `LibraryE2ETests.testTheCardFollowsCreatesRenamesAndDeletesAndTheMarkStaysOnItsItem`
- `testDeletingTheProfileUnderTheCardClosesItAndNothingIsListedAfterwards` → merged `LibraryE2ETests.testDeletesAndProfileDeletionUnderTheCard`
- `testSearchSurvivesHostileTextAndFoldsCaseAndDiacritics` → merged `LibraryE2ETests.testSearchSurvivesHostileTextAndReturnWithNoMatches`
- `testReturnWithNoMatchesDoesNothingAndTheFilterSurvivesASectionChange` → merged `LibraryE2ETests.testSearchSurvivesHostileTextAndReturnWithNoMatches`
- `testRapidTypingOverAThousandItemsKeepsTheFinalAnswer` → merged `LibraryE2ETests.testAThousandItemsOpenFastBuildOnlyVisibleRowsAndRapidTypingKeepsTheFinalAnswer`
- `testIncognitoNeverListsTheNormalCollectionAndTheNormalCardNeverListsPrivateDownloads` → merged `LibraryE2ETests.testIncognitoAndOtherProfilesNeverLeakIntoTheList`
- `testAnotherProfilesItemsAreNotListedAndTheirSpacesAreNot` → merged `LibraryE2ETests.testIncognitoAndOtherProfilesNeverLeakIntoTheList`
- `testHostilePicturesAndEaselDocumentsNeverBreakTheCard` → kept `LibraryE2ETests.testHostilePicturesAndEaselDocumentsNeverBreakTheCard`
- `testEscapeFromTheFocusedSearchFieldClosesTheCardAndCommandBarAndPeekAreHandled` → merged `LibraryE2ETests.testEscapeCapturePickerAndAnimationsLeaveNothingStuck`
- `testTheLibraryOverTheCapturePickerLeavesNeitherStuck` → merged `LibraryE2ETests.testEscapeCapturePickerAndAnimationsLeaveNothingStuck`
- `testAskingWhileTheCardAnimatesInAndOutLeavesNothingBehind` → merged `LibraryE2ETests.testEscapeCapturePickerAndAnimationsLeaveNothingStuck`
- `testANarrowAndShortWindowKeepsTheCardInsideAndEveryIdIsUnique` → kept `LibraryE2ETests.testANarrowAndShortWindowKeepsTheCardInsideAndEveryIdIsUnique`
- `testDownloadsFollowCancelAndFinishWhileTheCardIsOpen` → kept `LibraryE2ETests.testDownloadsFollowCancelAndFinishWhileTheCardIsOpen`
- `testDeletesMadeInTheLibrarySurviveARelaunchAndTheClosedCardIsReleased` → merged `LibraryE2ETests.testDeletesAndProfileDeletionUnderTheCard`

**AdversarialLimitsE2ETests** (web stream)

- `testMegabyteBoostsApplyAndPersist` → merged `ContentBlockingE2ETests.testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist`
- `testTenThousandRulesRouteQuicklyAndTheCardStaysResponsive` → merged `AirTrafficControlE2ETests.testTenThousandRulesAndBacktrackingRegexes`
- `testBacktrackingRegexesAreRefusedAndLongURLsAreBounded` → merged `AirTrafficControlE2ETests.testTenThousandRulesAndBacktrackingRegexes`
- `testHostileZipEntriesAreRefused` → merged `ExtensionsE2ETests.testHostileZipsAndArchivesAreRefusedAndInstallNothing`
- `testZipBombsAndLyingSizesAreRefused` → merged `ExtensionsE2ETests.testHostileZipsAndArchivesAreRefusedAndInstallNothing`
- `testHostileArchivesShowAnErrorAndInstallNothing` → merged `ExtensionsE2ETests.testHostileZipsAndArchivesAreRefusedAndInstallNothing`

**AdversarialLinksAIE2ETests** (ai stream)

- `testLoopbackIsRefusedUnlessTheTestSwitchIsOn` → merged `LinksAIE2ETests.testLoopbackSwitchPrivateAddressesAndActionLinks`
- `testTheLoopbackSwitchCannotBeTurnedOnOutsideTheTestHost` → merged `LinksAIE2ETests.testLoopbackSwitchPrivateAddressesAndActionLinks`
- `testPrivateLinkLocalAndIntranetAddressesAreNeverFetched` → merged `LinksAIE2ETests.testLoopbackSwitchPrivateAddressesAndActionLinks`
- `testActionLookingAddressesAreNeverFetched` → merged `LinksAIE2ETests.testLoopbackSwitchPrivateAddressesAndActionLinks`
- `testRedirectIntoAPrivateHostIsRefused` → merged `LinksAIE2ETests.testRedirectsByteCapAndFetchTimeout`
- `testMoreThanFiveRedirectsStop` → merged `LinksAIE2ETests.testRedirectsByteCapAndFetchTimeout`
- `testResponseIsCutAtTheByteCap` → merged `LinksAIE2ETests.testRedirectsByteCapAndFetchTimeout`
- `testSlowServerTimesOutAfterTheFetchTimeout` → merged `LinksAIE2ETests.testRedirectsByteCapAndFetchTimeout`
- `testNonHTMLAnswersAreNotPreviewed` → merged `LinksAIE2ETests.testNonHTMLIncognitoAIOffAndMalformedAnswers`
- `testIncognitoFetchesNothingAndShowsNoCard` → merged `LinksAIE2ETests.testNonHTMLIncognitoAIOffAndMalformedAnswers`
- `testAIOffMakesHoverSilentAndTheMenuItemShowAReason` → merged `LinksAIE2ETests.testNonHTMLIncognitoAIOffAndMalformedAnswers`
- `testMalformedModelAnswersAreHandledAndTextIsCapped` → merged `LinksAIE2ETests.testNonHTMLIncognitoAIOffAndMalformedAnswers`
- `testAskQuestionsWithOddTextAreEncodedNotInterpreted` → merged `LinksAIE2ETests.testOddAskTextHugeTitlesAndPrivateHoverSelector`
- `testHistoryIndexIgnoresEmptyAndHugeTitles` → merged `LinksAIE2ETests.testOddAskTextHugeTitlesAndPrivateHoverSelector`
- `testRealHoverCallbackIsAGuardedPrivateSelector` → merged `LinksAIE2ETests.testOddAskTextHugeTitlesAndPrivateHoverSelector`

**AdversarialLinksAIQAE2ETests** (ai stream)

- `testEverySpellingOfAPrivateAddressIsRefused` → merged `LinksAIE2ETests.testAddressSpellingsIDNAndActionSpellings`
- `testIDNLookAlikesOfLocalNamesAreRefusedOrNeedAPublicLookup` → merged `LinksAIE2ETests.testAddressSpellingsIDNAndActionSpellings`
- `testActionLookingAddressesInOtherSpellings` → merged `LinksAIE2ETests.testAddressSpellingsIDNAndActionSpellings`
- `testNamesThatResolveToPrivateAddressesAreRefusedWithAStubbedResolver` → merged `LinksAIE2ETests.testResolverStubRedirectHopsAndLoopbackPerHop`
- `testRedirectHopsToPrivateHostsAndOtherSchemesAreRefused` → merged `LinksAIE2ETests.testResolverStubRedirectHopsAndLoopbackPerHop`
- `testLoopbackSwitchIsReadAtEveryHopNotOnlyAtTheStart` → merged `LinksAIE2ETests.testResolverStubRedirectHopsAndLoopbackPerHop`
- `testFetchSendsNoCookieAuthorizationRefererOrOriginAndStoresNothing` → merged `LinksAIE2ETests.testNoCredentialsDecodedBombAndChunkedCap`
- `testDecodedSizeBombIsCutAtTheCap` → merged `LinksAIE2ETests.testNoCredentialsDecodedBombAndChunkedCap`
- `testChunkedAnswerWithoutLengthIsCutAtTheCap` → merged `LinksAIE2ETests.testNoCredentialsDecodedBombAndChunkedCap`
- `testSlowTrickleEndsAtTheOverallTimeout` → merged `LinksAIE2ETests.testTrickleNonHTMLTypesAndMetaRefresh`
- `testNonHTMLTypesAreRefusedNotParsed` → merged `LinksAIE2ETests.testTrickleNonHTMLTypesAndMetaRefresh`
- `testMetaRefreshAndScriptRedirectsAreNeverFollowedOrRun` → merged `LinksAIE2ETests.testTrickleNonHTMLTypesAndMetaRefresh`
- `testHostileHTMLShapesParseQuicklyAndNeverCrash` → merged `LinksAIE2ETests.testHostileHTMLCharsetsHugeLineAndMegabyteTitle`
- `testBadCharsetsAndBinaryBodiesDoNotCrash` → merged `LinksAIE2ETests.testHostileHTMLCharsetsHugeLineAndMegabyteTitle`
- `testAHugeSingleLineParsesOffTheMainThread` → merged `LinksAIE2ETests.testHostileHTMLCharsetsHugeLineAndMegabyteTitle`
- `testAPageWithAMegabyteTitleStillPreviewsAndTheModelGetsABoundedTitle` → merged `LinksAIE2ETests.testHostileHTMLCharsetsHugeLineAndMegabyteTitle`
- `testRapidShiftHoverAcrossManyLinksRunsOnlyTheLastPreview` → merged `LinksAIE2ETests.testRapidShiftHoverAndPointerMovingBetweenLinks`
- `testPointerMovingStraightToAnotherLinkClosesTheOldCard` → merged `LinksAIE2ETests.testRapidShiftHoverAndPointerMovingBetweenLinks`
- `testPointerMovingStraightToAnotherLinkWithShiftHeldReplacesTheCard` → merged `LinksAIE2ETests.testRapidShiftHoverAndPointerMovingBetweenLinks`
- `testOnlyWebLinksToOtherPagesArePreviewed` → merged `LinksAIE2ETests.testWebLinksRealModifierKeysPeekAndCardTimers`
- `testRealModifierKeyEventOnTheWebViewArmsAndDisarmsThePreview` → merged `LinksAIE2ETests.testWebLinksRealModifierKeysPeekAndCardTimers`
- `testHoverInsideAPeekDoesNothing` → merged `LinksAIE2ETests.testWebLinksRealModifierKeysPeekAndCardTimers`
- `testCardClosesOnEscAndWhenItsTabGoesAndLeavesNoTimersBehind` → merged `LinksAIE2ETests.testWebLinksRealModifierKeysPeekAndCardTimers`
- `testAskQuestionsAreEncodedAndCapped` → merged `LinksAIE2ETests.testAskEncodingTemplatesAndRowOrder`
- `testCustomTemplatesAreValidatedAgainstTrickyShapes` → merged `LinksAIE2ETests.testAskEncodingTemplatesAndRowOrder`
- `testAskRowIsNeverFirstEvenWhenTheTextIsAProviderNameOrASiteSearchKeyword` → merged `LinksAIE2ETests.testAskEncodingTemplatesAndRowOrder`
- `testReturnWithoutChoosingTheAskRowSendsNoQuestionToTheProvider` → merged `LinksAIE2ETests.testAskReturnRowVisibilityAndSettingsPersist`
- `testAskRowIsOffForEmptyTextAndAddressesAndWorksWithAIOffAndTheCopyCardSaysWhenCut` → merged `LinksAIE2ETests.testAskReturnRowVisibilityAndSettingsPersist`
- `testAskSettingsPersistAcrossARelaunch` → merged `LinksAIE2ETests.testAskReturnRowVisibilityAndSettingsPersist`
- `testARangeClearRemovesOnlyThePagesInTheRangeAndTheirVectors` → merged `LinksAIE2ETests.testRangeClearAndVectorWithoutHistoryRow`
- `testAVectorIsNeverWrittenForAPageWithoutAHistoryRow` → merged `LinksAIE2ETests.testRangeClearAndVectorWithoutHistoryRow`
- `testSwitchingAwayAndBackBeforeTheDwellEndsDoesNotCountAsStayingOnThePage` → merged `LinksAIE2ETests.testDwellSwitchingClosingTabsAndNoDwellWait`
- `testClosingATabEndsItsDwellWaitAndAPageLoadedInTheBackgroundStartsNone` → merged `LinksAIE2ETests.testDwellSwitchingClosingTabsAndNoDwellWait`
- `testNoDwellWaitWithoutThePageTextSwitchOrWithAIOff` → merged `LinksAIE2ETests.testDwellSwitchingClosingTabsAndNoDwellWait`
- `testLowPowerModeAndAHotMacBlockPageTextButNotTitles` → kept `LinksAIE2ETests.testLowPowerAndHotMacBlockPageText`
- `testBackfillIsCappedAtTwoHundredPagesPerProfilePerLaunch` → kept `LinksAIE2ETests.testBackfillCappedPerProfilePerLaunch`
- `testMigrationFromV18KeepsHistoryAndAddsTheIndexIdempotently` → merged `LinksAIE2ETests.testMigrationFromV18AndMeaningSearchOverFiveThousandVectors`
- `testMeaningSearchOverFiveThousandVectorsIsFastAndOffTheMainThread` → merged `LinksAIE2ETests.testMigrationFromV18AndMeaningSearchOverFiveThousandVectors`

**AdversarialLiveFoldersE2ETests** (notes stream)

- `testTitlesAreOneLinePlainTextWithoutControlOrBidiCharacters` → merged `LiveFoldersE2ETests.testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting`
- `testOnlyWebLinksSurviveAndRelativeOnesResolveAgainstTheFeed` → merged `LiveFoldersE2ETests.testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting`
- `testAtomPicksTheAlternateLinkThenTheFirstAndHandlesXHTMLTitles` → merged `LiveFoldersE2ETests.testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting`
- `testEntityDeclarationsAreRefusedInEveryEncoding` → merged `LiveFoldersE2ETests.testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting`
- `testDeepNestingTooMuchTextAndNonFeedsAreRefused` → merged `LiveFoldersE2ETests.testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting`
- `testAThousandItemsKeepTheNewest25AndParseStopsAt500` → merged `LiveFoldersE2ETests.testAThousandItemFeedsKeepTheNewest25`
- `testOversizedFeedsAreRefusedAndTheAppStaysResponsive` → merged `LiveFoldersE2ETests.testOversizedAndSlowFeedsEndWithAStatus`
- `testASlowFeedTimesOutWithAStatus` → merged `LiveFoldersE2ETests.testOversizedAndSlowFeedsEndWithAStatus`
- `testRedirectsGoOnlyToHTTPSOrLoopbackAndAreCapped` → merged `LiveFoldersE2ETests.testRedirectsAndCookiesOfFetches`
- `testFeedsNeverSendOrKeepCookiesOrCredentials` → merged `LiveFoldersE2ETests.testRedirectsAndCookiesOfFetches`
- `testEntityBombDoctypeAndExternalSubsetsAreRefusedWithoutFetchingAnything` → merged `LiveFoldersE2ETests.testEntityBombsAndDamagedFeedsEndWithAStatus`
- `testDeepNestingNonFeedsAndDamagedFeedsEndWithAStatusAndTheFolderSurvives` → merged `LiveFoldersE2ETests.testEntityBombsAndDamagedFeedsEndWithAStatus`
- `testAThousandItemFeedBecomesTwentyFiveRowsAndHostileTitlesAreCleanInTheSidebar` → merged `LiveFoldersE2ETests.testAThousandItemFeedsKeepTheNewest25`
- `testRapidRefreshesDoNotOverlapAndTheModelSettles` → kept `LiveFoldersE2ETests.testRapidRefreshesDoNotOverlapAndTheModelSettles`

**AdversarialLiveFoldersQAE2ETests** (notes stream)

- `testAGzipBombIsCutAtTheDecodedSizeNotTheCompressedSize` → merged `LiveFoldersE2ETests.testGzipBombAndEndlessStreamsAreCut`
- `testAnEndlessChunkedStreamIsCutWhileStreamingAndADripFeedTimesOut` → merged `LiveFoldersE2ETests.testGzipBombAndEndlessStreamsAreCut`
- `testHostileRedirectsChallengesAndLyingResponsesEndWithAStatusAndNoRows` → merged `LiveFoldersE2ETests.testHostileRedirectsCookieJarAndEncodings`
- `testFeedsNeverTouchTheSharedCookieJarOrTheProfilesCookieStore` → merged `LiveFoldersE2ETests.testHostileRedirectsCookieJarAndEncodings`
- `testEncodingsAndByteOrderMarksParseThroughTheRealFetch` → merged `LiveFoldersE2ETests.testHostileRedirectsCookieJarAndEncodings`
- `testExternalEntitiesParameterEntitiesAndOtherDoctypeTricksNeverReadAnything` → merged `LiveFoldersE2ETests.testDoctypeTricksHostileFeedsAndHugeAtomParse`
- `testTitlesLinksDatesAndDuplicatesFromHostileFeeds` → merged `LiveFoldersE2ETests.testDoctypeTricksHostileFeedsAndHugeAtomParse`
- `testAtomWithManyLinksRelativeBasesAndAHugeNumberOfEntries` → merged `LiveFoldersE2ETests.testDoctypeTricksHostileFeedsAndHugeAtomParse`
- `testAClosedRowThatWasTakenOutNeverMultipliesRowsOnLaterRefreshes` → merged `LiveFoldersE2ETests.testRowsTakenOutOrDroppedBackNeverMultiply`
- `testTheOnScreenRowOfAnItemThatLeftTheFeedStaysAndTheCapNeverRemovesIt` → merged `LiveFoldersE2ETests.testRowsTakenOutOrDroppedBackNeverMultiply`
- `testDroppingARowBackIntoItsFolderMakesItLiveAgainWithoutADuplicate` → merged `LiveFoldersE2ETests.testRowsTakenOutOrDroppedBackNeverMultiply`
- `testDeletingTheFolderMidFetchStopsTheRequestAndNothingComesBack` → merged `LiveFoldersE2ETests.testDeletingOrRelaunchingMidFetchLeavesNothingBehind`
- `testDeletingTheProfileMidFetchLeavesNoModelStateAndNoRows` → merged `LiveFoldersE2ETests.testDeletingOrRelaunchingMidFetchLeavesNothingBehind`
- `testRelaunchingMidFetchKeepsOneFolderAndTheCatchUpFillsIt` → merged `LiveFoldersE2ETests.testDeletingOrRelaunchingMidFetchLeavesNothingBehind`
- `testTwoWindowsShowTheSameFolderAndReadingInOneClearsTheDotsInBoth` → merged `LiveFoldersE2ETests.testTwoWindowsIncognitoRoutesIdsAndTheRebuiltSidebarMigration`
- `testEveryIncognitoRouteIsRefusedAndNothingIsFetched` → merged `LiveFoldersE2ETests.testTwoWindowsIncognitoRoutesIdsAndTheRebuiltSidebarMigration`
- `testRowsHaveUniqueIdsReadableValuesAndFitInLightAndDark` → merged `LiveFoldersE2ETests.testTwoWindowsIncognitoRoutesIdsAndTheRebuiltSidebarMigration`
- `testTheMigrationRunsOnARebuiltSidebarTableKeepsItsForeignKeysAndIsIdempotent` → merged `LiveFoldersE2ETests.testTwoWindowsIncognitoRoutesIdsAndTheRebuiltSidebarMigration`

**AdversarialM15aE2ETests** (shell stream)

- `testLayoutSwitchingUnderLoadsDialogsCrashesAndPeekNeverReloads` → merged `SplitViewE2ETests.testLayoutSwitchingUnderLoadAndTinyWindowExtremes`
- `testDividersAndFractionsAtTheExtremesInATinyWindow` → merged `SplitViewE2ETests.testLayoutSwitchingUnderLoadAndTinyWindowExtremes`
- `testHostileSplitRowsInTheDatabaseFallBack` → merged `SplitViewE2ETests.testHostileStoredSplitRowsAndMigrations`
- `testVersion13SplitsMigrateAndAVersion14StoreOpensTwice` → merged `SplitViewE2ETests.testHostileStoredSplitRowsAndMigrations`
- `testPageCardDropsRefusalsEdgesCancelsAndLayouts` → merged `SplitViewE2ETests.testPageCardAndReplaceDropEdgeCases`
- `testReplaceDropsRefusalsRapidBackAndForthAndRelaunch` → merged `SplitViewE2ETests.testPageCardAndReplaceDropEdgeCases`
- `testDragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab` → merged `WindowsE2ETests.testDragsBetweenWindowsEdgeCasesAndTheCrossProfileBanner`
- `testACrossProfileDragShowsTheReloadBanner` → merged `WindowsE2ETests.testDragsBetweenWindowsEdgeCasesAndTheCrossProfileBanner`
- `testHexFieldAndEyedropperAgainstHostileValues` → merged `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints`
- `testFadesInterruptedByASwitchOrAClosedWindowLeaveNoTimer` → merged `SpaceColorE2ETests.testSwitchesPaintEveryLayerWithTheCurrentSpaceLook`
- `testLittleArcPromotionsOfOddPagesIntoAnotherProfile` → merged `PeekLittleArcE2ETests.testLittleArcAcrossProfilesOddPagesAndIncognito`

**AdversarialM15bE2ETests** (web stream)

- `testCRXParserRefusesEveryMalformedHeaderAndSignedArchivesCantEscape` → merged `ExtensionsE2ETests.testSignedCRXAndWebStoreInstallsAndMalformedHeaders`
- `testStoreAddressesAndDownloadTransportRules` → merged `ExtensionsE2ETests.testSignedCRXAndWebStoreInstallsAndMalformedHeaders`
- `testSiteAccessPromptsQueueIgnoreEarlyPressesStayPerExtensionAndPrivateAnswersArentSaved` → merged `ExtensionsE2ETests.testSiteAccessPromptsAskRememberQueueAndStayPerExtension`
- `testToolbarBadgesTitlesIconsAndMoreExtensionsThanOneRow` → merged `ExtensionsE2ETests.testTabAndWindowEventsToolbarBadgesAndEventStorms`
- `testTabEventStormsIncognitoTabsAndClosingASecondWindow` → merged `ExtensionsE2ETests.testTabAndWindowEventsToolbarBadgesAndEventStorms`
- `testInAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces` → merged `AirTrafficControlE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOnAndIgnoreOddLinks`
- `testEaselNamesPathsHugeDocumentsTwoWindowsAndDeletionsUnderAnOpenEasel` → merged `EaselsE2ETests.testHostileDamagedAndLegacyEaselDocuments`
- `testAVersion13DatabaseWithDamagedEaselsMigratesAndAV15DatabaseOpensTwice` → merged `EaselsE2ETests.testHostileDamagedAndLegacyEaselDocuments`

**AdversarialNotesE2ETests** (notes stream)

- `testHostileHTMLPasteLoadsNothingAndKeepsOnlySafeText` → merged `NotesE2ETests.testPastedHTMLRTFPicturesAndHugeTextAreReducedToSafeText`
- `testRTFWithAttachmentAndOddCharactersIsReducedToText` → merged `NotesE2ETests.testPastedHTMLRTFPicturesAndHugeTextAreReducedToSafeText`
- `testPastingAPictureOrFileDoesNothingAndAHugePasteIsCapped` → merged `NotesE2ETests.testPastedHTMLRTFPicturesAndHugeTextAreReducedToSafeText`
- `testADamagedStoredNoteOpensEmptyWithANoticeAndKeepsItsBytes` → merged `NotesE2ETests.testADamagedNoteAndABigNote`
- `testABigNoteOpensAndTypesWithoutStalls` → merged `NotesE2ETests.testADamagedNoteAndABigNote`
- `testUpgradeFromTheSchemaBeforeNotesKeepsEverything` → kept `NotesE2ETests.testUpgradeFromTheSchemaBeforeNotesKeepsEverything`
- `testPageMenuItemsFollowTheSelection` → merged `NotesE2ETests.testPageMenuItemsAndCommandsAreQuietOnANote`
- `testPageCommandsAreQuietNoOpsOnANote` → merged `NotesE2ETests.testPageMenuItemsAndCommandsAreQuietOnANote`
- `testCommandBarKeepsNewNoteSearchableByWholeWordOnly` → kept `NotesE2ETests.testCommandBarKeepsNewNoteSearchableByWholeWordOnly`

**AdversarialNotesQAE2ETests** (notes stream)

- `testTypingThenCloseKeyKeepsEveryKeystrokeEvenWithALongDebounce` → merged `NotesE2ETests.testPendingSavesNeverLoseOrMisplaceTypedText`
- `testTypingThenImmediateRelaunchKeepsTheText` → merged `NotesE2ETests.testPendingSavesNeverLoseOrMisplaceTypedText`
- `testTypingThenClosingTheWindowKeepsTheText` → merged `NotesE2ETests.testPendingSavesNeverLoseOrMisplaceTypedText`
- `testTwoNotesEditedInQuickSuccessionNeverWriteToTheWrongNote` → merged `NotesE2ETests.testPendingSavesNeverLoseOrMisplaceTypedText`
- `testPinningAndUnpinningWithASavePendingKeepsTheText` → merged `NotesE2ETests.testPendingSavesNeverLoseOrMisplaceTypedText`
- `testSwitchingSpaceAndProfileWithAPendingSaveWritesTheRightNote` → merged `NotesE2ETests.testSpaceProfileWindowAndSweepRacesKeepEveryNote`
- `testTwoWindowsOnTheSameNoteNeverCrossWriteAndReconcile` → merged `NotesE2ETests.testSpaceProfileWindowAndSweepRacesKeepEveryNote`
- `testNoteIsNeverLostWhenItsArchiveRaceWithTheIdleSweep` → merged `NotesE2ETests.testSpaceProfileWindowAndSweepRacesKeepEveryNote`
- `testDeletingAFolderKeepsItsNotesAndDeletingANoteDeletesTextAndIndex` → merged `NotesE2ETests.testDeletingFoldersSpacesProfilesAndTheArchiveLeavesNothingBehind`
- `testDeletingASpaceDeletesItsNotesRowsAndSearchIndex` → merged `NotesE2ETests.testDeletingFoldersSpacesProfilesAndTheArchiveLeavesNothingBehind`
- `testDeletingAProfileWithTodayPinnedAndArchivedNotesLeavesNothing` → merged `NotesE2ETests.testDeletingFoldersSpacesProfilesAndTheArchiveLeavesNothingBehind`
- `testClearingTheArchiveAndTheExpirySweepDeleteArchivedNotesAndIndex` → merged `NotesE2ETests.testDeletingFoldersSpacesProfilesAndTheArchiveLeavesNothingBehind`
- `testASelectedNoteSurvivesRelaunchAndIsShownAgain` → merged `NotesE2ETests.testSpaceProfileWindowAndSweepRacesKeepEveryNote`
- `testV16FileWithManyItemsNestedFoldersWindowsAndArchiveMigratesKeepingEverythingAndForeignKeys` → merged `NotesE2ETests.testMigrationsKeepEverythingForeignKeysAndNewerFiles`
- `testMigrationLeavesForeignKeysEnforcedForTheLiveStore` → merged `NotesE2ETests.testMigrationsKeepEverythingForeignKeysAndNewerFiles`
- `testAFileFromANewerVersionIsLeftUntouched` → merged `NotesE2ETests.testMigrationsKeepEverythingForeignKeysAndNewerFiles`
- `testHostileSearchTextNeverSurfacesAnErrorOrStalls` → merged `NotesE2ETests.testHostileSearchAndTenThousandNotes`
- `testTenThousandNotesSearchQuicklyAndTheBarStaysResponsive` → merged `NotesE2ETests.testHostileSearchAndTenThousandNotes`
- `testTitleFromOddFirstLinesIsOneCleanLine` → merged `NotesE2ETests.testTitlesAndBidiTextAreClean`
- `testChecklistTogglesByClickInANonKeyWindowAndByKeyAndUndoes` → merged `NotesE2ETests.testChecklistsAndLinksInTheEditor`
- `testLinkSchemesTypedThroughCommandKAreRefusedExceptWebAndMail` → merged `NotesE2ETests.testChecklistsAndLinksInTheEditor`
- `testClickingALinkOpensANewTabInTheCurrentSpaceOnlyAndMailToStaysOut` → merged `NotesE2ETests.testChecklistsAndLinksInTheEditor`
- `testRTFHyperlinkJavascriptRTFDAttachmentsFileURLsAndSrcsetAddNothing` → merged `NotesE2ETests.testRichPastesAddNothingAndHugePastesStayBounded`
- `testAFiveMegabytePasteAndAHundredThousandLineNoteStayBounded` → merged `NotesE2ETests.testRichPastesAddNothingAndHugePastesStayBounded`
- `testRightToLeftBidiAndEmojiTextRoundTrips` → merged `NotesE2ETests.testTitlesAndBidiTextAreClean`
- `testEditorKeysDontTriggerBrowserShortcutsAndBrowserKeysStillWork` → merged `NotesE2ETests.testEditorKeysAndPageOnlyShortcuts`
- `testPageOnlyShortcutsAndCommandsAreSilentOnANote` → merged `NotesE2ETests.testEditorKeysAndPageOnlyShortcuts`
- `testEveryRouteToANewNoteIsRefusedInAPrivateWindowAndNothingIsWritten` → kept `NotesE2ETests.testEveryRouteToANewNoteIsRefusedInAPrivateWindowAndNothingIsWritten`
- `testNarrowWindowToolbarFitsAndLightDarkLayoutWalk` → merged `NotesE2ETests.testNarrowWindowReduceMotionAndAnimatedSelection`
- `testReduceMotionAndAnimatedSelectionSwitchKeepTheText` → merged `NotesE2ETests.testNarrowWindowReduceMotionAndAnimatedSelection`

**AdversarialNotificationsE2ETests** (daily stream)

- `testGestureMustBeARealPressOnTheAskingDocument` → merged `NotificationsE2ETests.testGesturesAndFloodsMakeOnePromptPerTab`
- `testPromptIgnoresEarlyClicksAndKeysNeverTakesFocusAndNeverReturnsAfterDontAllow` → merged `NotificationsE2ETests.testDontAllowIsRememberedAndThePromptIgnoresEarlyPresses`
- `testRequestFloodsMakeOnePromptPerTabAndABackgroundPromptWaitsForItsTab` → merged `NotificationsE2ETests.testGesturesAndFloodsMakeOnePromptPerTab`
- `testAnAnswerOnlyEverGoesToTheOriginThatAsked` → merged `NotificationsE2ETests.testAnAnswerOnlyGoesToTheAskingOriginAndPopupsKeepTheirOwnPermission`
- `testPayloadsAtAndPastEveryLimitAndIdsOfOtherTabs` → merged `NotificationsE2ETests.testForgedOversizedMalformedAndPastTheLimitPayloadsAreIgnored`
- `testEventsNeverReachAnotherOriginsDocumentAndTheBackForwardCachePageGetsItsClick` → merged `NotificationsE2ETests.testAllowShowsReplacesClosesAndEventsStayWithTheirOrigin`
- `testAPopupNeverLeavesItsOpenerWithAnotherSitesBakedPermission` → merged `NotificationsE2ETests.testAnAnswerOnlyGoesToTheAskingOriginAndPopupsKeepTheirOwnPermission`
- `testOpaqueOriginsAndFramesNeverActAsTheSite` → merged `NotificationsE2ETests.testFramesInsecureAndOpaqueOriginsNeverActAsTheSite`
- `testAnswersStayInTheirProfileReachOpenPagesAndSurviveARelaunch` → merged `NotificationsE2ETests.testAnswersPersistStayInTheirProfileAndSurviveRelaunchAndMigration`
- `testPeekAndLittleArcNotificationsAndForgedClicksOpenOnlyTheOriginsRoot` → merged `NotificationsE2ETests.testIncognitoPeekAndLittleArc`

**AdversarialOutlineCornersE2ETests** (layout stream)

- `testCheckerShadowIsTheSettledDrawingAtEveryFrameOfACollapseAndExpand` → merged `OutlineCornersE2ETests.testCheckerShadowIsTheSettledDrawingAtEveryFrameAndRedrawIsCheap`
- `testCardEdgesRedrawIsCheap` → merged `OutlineCornersE2ETests.testCheckerShadowIsTheSettledDrawingAtEveryFrameAndRedrawIsCheap`
- `testSettlePopOfTheOutlineIsSmall` → merged `OutlineCornersE2ETests.testSettlePopSecondToggleAndAppearanceChangeMidTransitionEndOnTheSettledDrawing`
- `testSlowResizeRedrawsMidWayAndEndsOnTheSettledDrawing` → merged `OutlineCornersE2ETests.testSlowResizeTinyWindowAndSizeJumpsEndOnTheSettledDrawing`
- `testSecondToggleMidTransitionLandsOnSettledPictures` → merged `OutlineCornersE2ETests.testSettlePopSecondToggleAndAppearanceChangeMidTransitionEndOnTheSettledDrawing`
- `testAppearanceChangeMidTransitionRedrawsInTheNewLook` → merged `OutlineCornersE2ETests.testSettlePopSecondToggleAndAppearanceChangeMidTransitionEndOnTheSettledDrawing`
- `testBackingScaleChangeMarksEveryStripForANewPicture` → merged `OutlineCornersE2ETests.testStripsScaleChangeNoImplicitAnimationSnapshotsAndMemory`
- `testTinyWindowAndBackKeepsTheSettledDrawing` → merged `OutlineCornersE2ETests.testSlowResizeTinyWindowAndSizeJumpsEndOnTheSettledDrawing`
- `testMiniaturizeAndFullScreenSizeJumpsEndOnTheSettledDrawing` → merged `OutlineCornersE2ETests.testSlowResizeTinyWindowAndSizeJumpsEndOnTheSettledDrawing`
- `testSpaceSwitchMidTransitionRepaintsTheBezelRing` → merged `OutlineCornersE2ETests.testSpaceSwitchMidTransitionRepaintsTheRingAndContentsCenterAlwaysFits`
- `testChangingAStripsPictureNeverStartsAnImplicitAnimation` → merged `OutlineCornersE2ETests.testStripsScaleChangeNoImplicitAnimationSnapshotsAndMemory`
- `testContentsCenterAlwaysFitsAndStripsKeepThePictureSmallerThanTheLayerOrEqual` → merged `OutlineCornersE2ETests.testSpaceSwitchMidTransitionRepaintsTheRingAndContentsCenterAlwaysFits`
- `testSnapshotsDrawThroughDrawAndStripsAreInvisibleToAccessibilityAndClicks` → merged `OutlineCornersE2ETests.testStripsScaleChangeNoImplicitAnimationSnapshotsAndMemory`
- `testStripPicturesAreSmall` → merged `OutlineCornersE2ETests.testStripsScaleChangeNoImplicitAnimationSnapshotsAndMemory`
- `testFloatingSidebarOutlineCornersDoNotMoveWithTheWindowHeight` → merged `OutlineCornersE2ETests.testAnchoredPenCornersAreTheSameAtEverySizeForTheCardFloatingSidebarAndRows`
- `testSidebarRowCardCornersDoNotMoveWithTheSidebarWidth` → merged `OutlineCornersE2ETests.testAnchoredPenCornersAreTheSameAtEverySizeForTheCardFloatingSidebarAndRows`

**AdversarialPageAIE2ETests** (ai stream)

- `testClosingTheCardCancelsTheRequest` → merged `PageAIE2ETests.testClosingCardTabAndNavigationCancelTheRequest`
- `testNavigationCancelsTheRequest` → merged `PageAIE2ETests.testClosingCardTabAndNavigationCancelTheRequest`
- `testClosingTheTabCancelsTheRequest` → merged `PageAIE2ETests.testClosingCardTabAndNavigationCancelTheRequest`
- `testSwitchingTabsCancelsTheRequest` → merged `PageAIE2ETests.testSwitchingTabsClosingWindowAndStopCancel`
- `testClosingTheWindowCancelsTheRequest` → merged `PageAIE2ETests.testSwitchingTabsClosingWindowAndStopCancel`
- `testStopKeepsWhatArrivedAndCancels` → merged `PageAIE2ETests.testSwitchingTabsClosingWindowAndStopCancel`
- `testAskIsCancelledByClosingTheFindBarAndByStop` → merged `PageAIE2ETests.testAskCancellationAndRapidShortcutPresses`
- `testAskCardEndsWhenTheTabChanges` → merged `PageAIE2ETests.testAskCancellationAndRapidShortcutPresses`
- `testRapidShortcutPressesLeaveOneCardAndNoLeak` → merged `PageAIE2ETests.testAskCancellationAndRapidShortcutPresses`
- `testMalformedSummaryOutputShowsANoticeNotGarbage` → merged `PageAIE2ETests.testMalformedOutputPlainTextAndUnknownAddress`
- `testSummaryTextIsPlainAndAnUnknownAddressIsFlagged` → merged `PageAIE2ETests.testMalformedOutputPlainTextAndUnknownAddress`
- `testMalformedAskOutputShowsANotice` → merged `PageAIE2ETests.testMalformedOutputPlainTextAndUnknownAddress`
- `testInjectionPageIsDataAndHiddenTextNeverArrives` → merged `PageAIE2ETests.testInjectionFormValuesAndAskGrounding`
- `testFormValuesAndAttributesNeverReachTheModel` → merged `PageAIE2ETests.testInjectionFormValuesAndAskGrounding`
- `testAskInjectionIsGroundedAndItsOwnQuestionIsData` → merged `PageAIE2ETests.testInjectionFormValuesAndAskGrounding`
- `testCJKPagesStayInsideTheBudget` → merged `PageAIE2ETests.testCJKUnsupportedLanguageAndEmptyPage`
- `testUnsupportedLanguageShowsTheFoundationNotice` → merged `PageAIE2ETests.testCJKUnsupportedLanguageAndEmptyPage`
- `testEmptyPageSaysSo` → merged `PageAIE2ETests.testCJKUnsupportedLanguageAndEmptyPage`
- `testAIOffShowsTheNoticeWithTurnOn` → merged `PageAIE2ETests.testSwitchesIncognitoAndRebindableShortcut`
- `testFeatureSwitchesOffRefuseEachFeature` → merged `PageAIE2ETests.testSwitchesIncognitoAndRebindableShortcut`
- `testIncognitoIsRefusedWithANotice` → merged `PageAIE2ETests.testSwitchesIncognitoAndRebindableShortcut`
- `testShortcutIsRebindableAndInTheCommandBar` → merged `PageAIE2ETests.testSwitchesIncognitoAndRebindableShortcut`

**AdversarialPageAIQAE2ETests** (ai stream)

- `testClosingThePeekMidRunEndsTheSummaryAndItsBackdrop` → merged `PageAIE2ETests.testPeekBackAndReloadMidRun`
- `testBackNavigationMidRunCancelsTheSummary` → merged `PageAIE2ETests.testPeekBackAndReloadMidRun`
- `testReloadMidRunNeverShowsAResultForTheOldDocument` → merged `PageAIE2ETests.testPeekBackAndReloadMidRun`
- `testRepeatedShortcutMakesOneRequestPerOpenAndLeaksNothing` → merged `PageAIE2ETests.testRepeatedShortcutStopAndWindowCloseWithAnAsk`
- `testStopThenShortcutAgainAndEscapeThenShortcutStartFreshRuns` → merged `PageAIE2ETests.testRepeatedShortcutStopAndWindowCloseWithAnAsk`
- `testClosingTheWindowWithAnAskInFlightCancelsIt` → merged `PageAIE2ETests.testRepeatedShortcutStopAndWindowCloseWithAnAsk`
- `testNavigationAfterAnAnswerDoesNotLeaveTheOldAnswerOnTheNewPage` → merged `PageAIE2ETests.testNavigationAfterAnswerBlankPagesAndStillLoading`
- `testBlankPdfImageAndEmptyPagesAreRefusedQuietly` → merged `PageAIE2ETests.testNavigationAfterAnswerBlankPagesAndStillLoading`
- `testStillLoadingPageIsHandledWithoutAStaleResult` → merged `PageAIE2ETests.testNavigationAfterAnswerBlankPagesAndStillLoading`
- `testVisuallyHiddenTextNeverReachesTheModel` → merged `PageAIE2ETests.testHiddenTextFramesAndHugePageExtraction`
- `testFramesAreNotRead` → merged `PageAIE2ETests.testHiddenTextFramesAndHugePageExtraction`
- `testHugePageExtractionStaysSmallOnTheMainThread` → merged `PageAIE2ETests.testHiddenTextFramesAndHugePageExtraction`
- `testSpoofedClosingTagsNeverEscapeTheirBlock` → merged `PageAIE2ETests.testSpoofedTagsHostileOutputAndMetrics`
- `testHostileModelOutputIsPlainCappedAndNotClickable` → merged `PageAIE2ETests.testSpoofedTagsHostileOutputAndMetrics`
- `testTogglingAskOffMidAnswerCancelsAndClosesTheCard` → merged `PageAIE2ETests.testAskOffMidAnswerStaleChipAndSpecialQuotes`
- `testChipAfterThePageChangedMarksItselfAndDoesNotCrash` → merged `PageAIE2ETests.testAskOffMidAnswerStaleChipAndSpecialQuotes`
- `testQuotesWithSpecialCharactersSpanningElementsAndShortOnes` → merged `PageAIE2ETests.testAskOffMidAnswerStaleChipAndSpecialQuotes`
- `testQuoteAcrossTwoParagraphsIsHighlightedOrMarkedHonestly` → merged `PageAIE2ETests.testQuoteParagraphsLongQuestionAndFind`
- `testVeryLongQuestionIsCappedAndStaysInsideTheBudget` → merged `PageAIE2ETests.testQuoteParagraphsLongQuestionAndFind`
- `testFindStillWorksAfterAskAndOnlyReturnInFindModeFinds` → merged `PageAIE2ETests.testQuoteParagraphsLongQuestionAndFind`
- `testPrivateWindowNeverAsksAndNeverCopiesToTheGeneralPasteboard` → merged `PageAIE2ETests.testPrivateWindowAndSwitchesOffMidRun`
- `testNoPageTextInTheServiceMetrics` → merged `PageAIE2ETests.testSpoofedTagsHostileOutputAndMetrics`
- `testMasterSwitchOffMidSummaryStopsIt` → merged `PageAIE2ETests.testPrivateWindowAndSwitchesOffMidRun`
- `testFeatureSwitchOffMidAnswerStopsIt` → merged `PageAIE2ETests.testPrivateWindowAndSwitchesOffMidRun`
- `testModelGoingAwayMidRunEndsWithANoticeNotASpinner` → merged `PageAIE2ETests.testPrivateWindowAndSwitchesOffMidRun`
- `testGlyphKeepsTheHostVisibleInANarrowWindow` → merged `PageAIE2ETests.testNarrowWindowLayoutGlyphAndCards`
- `testCardsHaveNoLayoutProblemsInANarrowDarkWindow` → merged `PageAIE2ETests.testNarrowWindowLayoutGlyphAndCards`
- `testShortcutWorksFromAPageTextFieldAndIsQuietOnANote` → merged `PageAIE2ETests.testShortcutFromTextFieldAndRebinding`
- `testRebindingMovesTheShortcutAndAConflictIsRefused` → merged `PageAIE2ETests.testShortcutFromTextFieldAndRebinding`

**AdversarialPageEdgeE2ETests** (layout stream)

- `testOverlappingCollapsesKeepTheTrueOriginalBackground` → merged `SidebarCollapseE2ETests.testBackdropColourIsPutBackWhateverRacesAndPageColours`
- `testBeginDuringThePendingRestoreOfAnEndedCollapse` → merged `SidebarCollapseE2ETests.testBackdropColourIsPutBackWhateverRacesAndPageColours`
- `testBackdropGoesBackAfterNavigationToAnotherSiteAndStaysOff` → merged `SidebarCollapseE2ETests.testBackdropColourIsPutBackWhateverRacesAndPageColours`
- `testTabSwitchedAndTabClosedMidMoveRestoreBothWebViews` → merged `SidebarCollapseE2ETests.testBackdropGoesBackAfterTabSwitchCloseCrashWindowCloseAndSplitChanges`
- `testCrashedWebProcessAndWindowCloseMidMoveLeaveNoBackdrop` → merged `SidebarCollapseE2ETests.testBackdropGoesBackAfterTabSwitchCloseCrashWindowCloseAndSplitChanges`
- `testSplitPaneRemovedMidMoveAndWebViewOutsideAnyWindow` → merged `SidebarCollapseE2ETests.testBackdropGoesBackAfterTabSwitchCloseCrashWindowCloseAndSplitChanges`
- `testBackdropColourForTransparentDarkAndNonPersistentPages` → merged `SidebarCollapseE2ETests.testBackdropColourIsPutBackWhateverRacesAndPageColours`
- `testEveryLayoutFollowsTheCardInBothDirectionsAndOnBothSides` → kept `SidebarCollapseE2ETests.testEveryLayoutFollowsTheCardInBothDirectionsAndOnBothSides`
- `testEaselAndStartPageFollowTheCard` → merged `SidebarCollapseE2ETests.testEaselStartPageResizeFindBarPromptAndSpaceSwitchMidMove`
- `testWindowResizeFindBarNoticeAndFoldAwayMidMoveLeaveNoStalePaneSize` → merged `SidebarCollapseE2ETests.testEaselStartPageResizeFindBarPromptAndSpaceSwitchMidMove`
- `testSpaceSwitchAndFloatingRevealMidMove` → merged `SidebarCollapseE2ETests.testEaselStartPageResizeFindBarPromptAndSpaceSwitchMidMove`
- `testFirstTickAlreadyMovesTheCardAndAHungPageDoesNotStretchAnything` → merged `SidebarCollapseE2ETests.testFirstTickMovesAHungPageRapidTogglesAndInstantPathsApplyNoBackdrop`
- `testTenRapidTogglesDoNotReloadAndLeaveEverythingIdle` → merged `SidebarCollapseE2ETests.testFirstTickMovesAHungPageRapidTogglesAndInstantPathsApplyNoBackdrop`
- `testReduceMotionAndMiniaturizedWindowApplyNoBackdrop` → merged `SidebarCollapseE2ETests.testFirstTickMovesAHungPageRapidTogglesAndInstantPathsApplyNoBackdrop`
- `testPerTickMainThreadCostOnAHeavyPageWithTheRealClock` → kept `SidebarCollapseE2ETests.testPerTickMainThreadCostOnAHeavyPageWithTheRealClock`

**AdversarialPagesE2ETests** (web stream)

- `testPopupFloodIsCapped` → merged `PageRobustnessE2ETests.testPopupFloodAlertLoopAndHugeDialogAreBounded`
- `testAlertLoopCanBeBlockedAndOtherTabsStayUsable` → merged `PageRobustnessE2ETests.testPopupFloodAlertLoopAndHugeDialogAreBounded`
- `testHugeDialogMessageIsBounded` → merged `PageRobustnessE2ETests.testPopupFloodAlertLoopAndHugeDialogAreBounded`
- `testRedirectAndReloadLoopsDoNotTrapTheBrowser` → merged `PageRobustnessE2ETests.testLoopsTitlesHangsAndCrashesDoNotTrapTheBrowser`
- `testHugeAndDeceptiveTitlesAreSingleLineAndBounded` → merged `PageRobustnessE2ETests.testLoopsTitlesHangsAndCrashesDoNotTrapTheBrowser`
- `testAPageThatNeverFinishesCanBeStoppedOrClosed` → merged `PageRobustnessE2ETests.testLoopsTitlesHangsAndCrashesDoNotTrapTheBrowser`
- `testACrashingPageNeverReloadsByItself` → merged `PageRobustnessE2ETests.testLoopsTitlesHangsAndCrashesDoNotTrapTheBrowser`

**AdversarialPasswordsE2ETests** (daily stream)

- `testPageWorldCannotReachThePasswordScriptHookItOrFakeItsMessages` → kept `PasswordsE2ETests.testPageWorldCannotReachThePasswordScriptHookItOrFakeItsMessages`
- `testNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont` → merged `PasswordsE2ETests.testNothingFillsWithoutAChoiceAndBannerSwapsAreIgnored`
- `testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled` → kept `PasswordsE2ETests.testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled`
- `testOriginsNeverMixAcrossPortsHostSpellingsAndSchemes` → merged `PasswordsE2ETests.testSuggestionsOnlyOnTheExactOriginAcrossPortsHostsAndSchemes`
- `testNavigationsWhileSuggestionsShowNeverFillAnotherPage` → kept `PasswordsE2ETests.testNavigationsWhileSuggestionsShowNeverFillAnotherPage`
- `testScriptDrivenSubmitsOfferOnlyTheirOwnOriginAndValues` → merged `PasswordsE2ETests.testScriptDrivenSubmitsAndTheSaveBannerKeepTheirOrigin`
- `testSaveBannerNamesAndSavesItsSubmitOriginAndSurvivesRaces` → merged `PasswordsE2ETests.testScriptDrivenSubmitsAndTheSaveBannerKeepTheirOrigin`
- `testABannerSwappedUnderAPressIgnoresThatPress` → merged `PasswordsE2ETests.testNothingFillsWithoutAChoiceAndBannerSwapsAreIgnored`
- `testOddUsernamesAndPasswordsRoundTripExactly` → merged `PasswordsE2ETests.testOddValuesRoundTripSecretsStayHiddenAndAV10StoreMigrates`
- `testFiveHundredLoginsStayUsableInTheCard` → merged `PasswordsE2ETests.testPasswordsCardListsCopiesDeletesAndHoldsFiveHundred`
- `testCopyingRefusesWithoutConfirmationAndHandlesDeletedLogins` → merged `PasswordsE2ETests.testPasswordsCardListsCopiesDeletesAndHoldsFiveHundred`
- `testSecretsStayOutOfViewsDescriptionsCommandBarAndHistoryOfPOSTLogins` → merged `PasswordsE2ETests.testOddValuesRoundTripSecretsStayHiddenAndAV10StoreMigrates`
- `testAVersion10StoreMigratesToVersion11AndKeepsItsData` → merged `PasswordsE2ETests.testOddValuesRoundTripSecretsStayHiddenAndAV10StoreMigrates`
- `testSuggestionsCardStaysInsideANarrowWindowInLightAndDark` → merged `PasswordsE2ETests.testSuggestionsAndCardLayoutInLightAndDark`

**AdversarialPersistenceE2ETests** (shell stream)

- `testCorruptDatabaseIsMovedAsideAndAFreshOneStarts` → merged `BrowserShellE2ETests.testDamagedNewerAndReadOnlyStores`
- `testNewerSchemaIsLeftUntouched` → merged `BrowserShellE2ETests.testDamagedNewerAndReadOnlyStores`
- `testReadOnlyFolderStillLaunches` → merged `BrowserShellE2ETests.testDamagedNewerAndReadOnlyStores`

**AdversarialPrintSaveE2ETests** (daily stream)

- `testHostileTitlesBecomeSafeSingleFileNames` → merged `PrintSaveE2ETests.testUnsavablePagesUnwritableDestinationsAndHostileTitles`
- `testUnwritableDestinationsShowANoticeAndWriteNothing` → merged `PrintSaveE2ETests.testUnsavablePagesUnwritableDestinationsAndHostileTitles`
- `testRapidFireAndPendingPanelsSaveTheRightPageOnce` → merged `PrintSaveE2ETests.testCancellingAndRapidFirePanelsSaveTheRightPageOnce`
- `testExportWhileTheTabNavigatesOrClosesNeverMixesPages` → kept `PrintSaveE2ETests.testExportWhileTheTabNavigatesOrClosesNeverMixesPages`
- `testEndlessHugeAndEmptyPages` → merged `PrintSaveE2ETests.testExportAsPDFLongEndlessChangingAndZoomedPages`
- `testFramesPrintCSSAndNonASCIIText` → merged `PrintSaveE2ETests.testPrintAndFramesPrintCSSAndNonASCIIText`
- `testChangingAndZoomedPagesExportCleanly` → merged `PrintSaveE2ETests.testExportAsPDFLongEndlessChangingAndZoomedPages`
- `testWebArchiveHoldsSubresourcesAndFrames` → merged `PrintSaveE2ETests.testSavePageAsWritesAWebArchiveWithSubresourcesAndFrames`
- `testAskWhereToSaveKeepsTheReplacedFileUntilTheDownloadSucceeds` → merged `PrintSaveE2ETests.testAskWhereToSaveUsesTheChosenFileKeepsTheReplacedOneAndHandlesPendingPanels`
- `testAskWhereToSavePendingPanelsTheSwitchAndIncognito` → merged `PrintSaveE2ETests.testAskWhereToSaveUsesTheChosenFileKeepsTheReplacedOneAndHandlesPendingPanels`
- `testSplitPeekLittleArcAndIncognitoTargets` → merged `PrintSaveE2ETests.testIncognitoSplitPeekAndLittleArcTargets`
- `testNoticeLayoutInANarrowWindowWithTheFindBarLightAndDark` → merged `PrintSaveE2ETests.testNoticeInLightAndDarkAndInANarrowWindowWithTheFindBar`

**AdversarialProfileIsolationE2ETests** (shell stream)

- `testCookiesLocalStorageAndDataStoresAreSeparateOnBothLoopbackOrigins` → merged `ProfilesE2ETests.testStoresHistoryAndCommandBarAreSeparate`
- `testHistoryAndItsSearchIndexAreSeparate` → merged `ProfilesE2ETests.testStoresHistoryAndCommandBarAreSeparate`
- `testCommandBarNeverSuggestsAnotherProfilesTabsPinnedFavoritesOrHistory` → merged `ProfilesE2ETests.testStoresHistoryAndCommandBarAreSeparate`
- `testPasswordsAndNeverSaveExceptionsAreSeparate` → merged `ProfilesE2ETests.testPasswordsAddressesSiteSettingsAndNotificationsAreSeparate`
- `testAddressesAreSeparate` → merged `ProfilesE2ETests.testPasswordsAddressesSiteSettingsAndNotificationsAreSeparate`
- `testSiteSettingsZoomAndPermissionsAreSeparate` → merged `ProfilesE2ETests.testPasswordsAddressesSiteSettingsAndNotificationsAreSeparate`
- `testNotificationPermissionsAreSeparate` → merged `ProfilesE2ETests.testPasswordsAddressesSiteSettingsAndNotificationsAreSeparate`
- `testFaviconsAreSeparate` → merged `ProfilesE2ETests.testFaviconsDownloadsAndLibraryAreSeparate`
- `testDownloadsListsAreSeparate` → merged `ProfilesE2ETests.testFaviconsDownloadsAndLibraryAreSeparate`
- `testEaselsAndTheirPicturesAreSeparate` → merged `ProfilesE2ETests.testEaselsNotesLiveFoldersAndCapturesAreSeparate`
- `testNotesAndTheirSearchAreSeparate` → merged `ProfilesE2ETests.testEaselsNotesLiveFoldersAndCapturesAreSeparate`
- `testLiveFoldersAreSeparate` → merged `ProfilesE2ETests.testEaselsNotesLiveFoldersAndCapturesAreSeparate`
- `testCapturesAreSeparate` → merged `ProfilesE2ETests.testEaselsNotesLiveFoldersAndCapturesAreSeparate`
- `testArchiveIsSeparateAndAnArchivedItemOnlyComesBackToItsOwnProfile` → merged `ProfilesE2ETests.testArchiveReopenBoostsExtensionsAndImportsFollowTheirProfile`
- `testReopenClosedItemOnlyReopensWhatTheProfileInFrontClosed` → merged `ProfilesE2ETests.testArchiveReopenBoostsExtensionsAndImportsFollowTheirProfile`
- `testLibraryShowsOnlyTheProfileInFront` → merged `ProfilesE2ETests.testFaviconsDownloadsAndLibraryAreSeparate`
- `testBoostsAreSeparateAndExtensionsInstallIntoTheProfileInFront` → merged `ProfilesE2ETests.testArchiveReopenBoostsExtensionsAndImportsFollowTheirProfile`
- `testAnImportGoesIntoTheProfileOfItsTargetSpace` → merged `ProfilesE2ETests.testArchiveReopenBoostsExtensionsAndImportsFollowTheirProfile`
- `testDeletingAProfileRemovesEveryKindOfItsDataAndLeavesTheOtherAlone` → kept `ProfilesE2ETests.testDeletingAProfileRemovesEveryKindOfItsData`

**AdversarialProfilesQAE2ETests** (shell stream)

- `testNamesAreCleanedLimitedAndUniqueAcrossCaseAndNormalization` → merged `ProfilesE2ETests.testNamesPlusCardAndNamingCardLimits`
- `testPlusCardTakesReturnForNewSpaceAndEscapeOrAnOutsideClickClosesIt` → merged `ProfilesE2ETests.testNamesPlusCardAndNamingCardLimits`
- `testTheNamingCardRefusesLongAndSpoofedNamesAndCreatingTwiceMakesOneProfile` → merged `ProfilesE2ETests.testNamesPlusCardAndNamingCardLimits`
- `testIncognitoOffersNoWayToMakeAProfile` → merged `ProfilesE2ETests.testNamesPlusCardAndNamingCardLimits`
- `testRecreatingADeletedProfileWithTheSameNameResurrectsNothing` → merged `ProfilesE2ETests.testDeletingProfilesRecreatingAndTheLastOne`
- `testDeletingTheLastProfileAndTheOnlyOneInFrontIsRefused` → merged `ProfilesE2ETests.testDeletingProfilesRecreatingAndTheLastOne`
- `testDeletingAProfileWithAPeekAndADownloadOpenIsClean` → merged `ProfilesE2ETests.testDeletingProfilesRecreatingAndTheLastOne`
- `testATabMovedToAnotherProfilesSpaceLeavesItsCookiesBehind` → merged `ProfilesE2ETests.testMovingTabsSpacesAndSplitPanesBetweenProfiles`
- `testMovingASpaceToAnotherProfileTakesItsEaselPicturesAlong` → merged `ProfilesE2ETests.testMovingTabsSpacesAndSplitPanesBetweenProfiles`
- `testMovingASplitPaneToAnotherProfileLeavesTheSplit` → merged `ProfilesE2ETests.testMovingTabsSpacesAndSplitPanesBetweenProfiles`
- `testDeletingAProfileClosesItsLittleArc` → merged `ProfilesE2ETests.testLittleArcRoutedLinksTwoWindowsAndRelaunch`
- `testALinkRoutedIntoAnotherProfilesSpaceUsesThatProfileAndOtherWindowsStay` → merged `ProfilesE2ETests.testLittleArcRoutedLinksTwoWindowsAndRelaunch`
- `testTwoWindowsOnTwoProfilesAndAnAnimatedSlideBetweenThem` → merged `ProfilesE2ETests.testLittleArcRoutedLinksTwoWindowsAndRelaunch`
- `testAProfileCreatedAndOneDeletedSurviveARelaunchWithoutOrphans` → merged `ProfilesE2ETests.testLittleArcRoutedLinksTwoWindowsAndRelaunch`

**AdversarialRapidFireE2ETests** (shell stream)

- `testHundredRoundsOfSpacesTabsSplitsAndPeek` → kept `SpacesSidebarE2ETests.testHundredRoundsOfSpacesTabsSplitsAndPeek`
- `testClosingATabUnderItsTransientSurfaces` → merged `SpacesSidebarE2ETests.testClosingTabsUnderTransientSurfaces`
- `testClosingTheActiveTabUnderAnExtensionPopup` → merged `SpacesSidebarE2ETests.testClosingTabsUnderTransientSurfaces`
- `testDeletingAProfileWithOpenSplitsEaselsPeekAndLittleArc` → kept `SpacesSidebarE2ETests.testDeletingAProfileWithOpenSplitsEaselsPeekAndLittleArc`

**AdversarialSettingsTabsE2ETests** (motion stream)

- `testRealSettingsWindowIsAppKitOwnedAndFollowsEveryTab` → merged `SettingsTabsE2ETests.testTheRealSettingsWindowSurvivesRapidSwitchingClosingAndResizing`
- `testAnimatedSwitchOnTheRealWindowPassesThroughInBetweenSizesAndStaysPut` → merged `SettingsTabsE2ETests.testSwitchingKeepsTheWindowAndCrossfadesOrIsInstantUnderReduceMotion`
- `testSixTabsPressedWithinOneAnimationAndBackMidAnimation` → merged `SettingsTabsE2ETests.testTheRealSettingsWindowSurvivesRapidSwitchingClosingAndResizing`
- `testClosingTheWindowMidAnimationThenReopening` → merged `SettingsTabsE2ETests.testTheRealSettingsWindowSurvivesRapidSwitchingClosingAndResizing`
- `testReopeningFollowsATabStoredMeanwhile` → merged `SettingsTabsE2ETests.testTheRealSettingsWindowSurvivesRapidSwitchingClosingAndResizing`
- `testReduceMotionToggledOnAppearanceMakesTheNextSwitchInstant` → merged `SettingsTabsE2ETests.testSwitchingKeepsTheWindowAndCrossfadesOrIsInstantUnderReduceMotion`
- `testGarbageStoredTabsOpenGeneralWithoutCrashing` → merged `SettingsTabsE2ETests.testTabsExistOnceAreRememberedAndGarbageOpensGeneral`
- `testEveryToggleOnEveryTabWritesTheSameKeysAsTheOnePagePane` → merged `SettingsTabsE2ETests.testEveryControlWritesItsKeyAndSurvivesARelaunch`
- `testEveryToggleSurvivesARelaunchOnItsOwnTab` → merged `SettingsTabsE2ETests.testEveryControlWritesItsKeyAndSurvivesARelaunch`
- `testSearchEngineAndGeneralControlsWork` → merged `SettingsTabsE2ETests.testEveryControlWritesItsKeyAndSurvivesARelaunch`
- `testRealWindowEveryTabInLightAndDarkHasNoClippingOrOverlap` → merged `SettingsTabsE2ETests.testEveryTabFitsAndIsAccessibleAndWorksOverACard`
- `testAccessibilityPressAndRadioValuesOnEveryTab` → merged `SettingsTabsE2ETests.testEveryTabFitsAndIsAccessibleAndWorksOverACard`
- `testKeyboardSpaceOnAFocusedTabSelectsIt` → merged `SettingsTabsE2ETests.testEveryTabFitsAndIsAccessibleAndWorksOverACard`
- `testWindowMadeSmallerBeforeSwitchingStillEndsAtTheTabsSize` → merged `SettingsTabsE2ETests.testTheRealSettingsWindowSurvivesRapidSwitchingClosingAndResizing`
- `testSettingsOverAnOpenCardAndReplayAndImportStillWork` → merged `SettingsTabsE2ETests.testEveryTabFitsAndIsAccessibleAndWorksOverACard`

**AdversarialShortcutsSearchPiPE2ETests** (web stream)

- `testReservedSystemAndTextEditingKeysAreRefusedWithRealKeys` → merged `ShortcutsE2ETests.testReservedKeysAreRefusedAndTamperedStoredShortcutsLoadSafely`
- `testTamperedStoredShortcutsLoadSafelyAndTheSameEveryTime` → merged `ShortcutsE2ETests.testReservedKeysAreRefusedAndTamperedStoredShortcutsLoadSafely`
- `testSwapCyclesUnbindSecondWindowRelaunchAndClosedRecorder` → merged `ShortcutsE2ETests.testRebindConflictSwapRefusalsUnbindPersistAndReset`
- `testControlBindingsInFieldsLittleArcAndOverCards` → merged `ShortcutsE2ETests.testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys`
- `testCopyURLFromOddPagesSplitsAndRapidPresses` → merged `ShortcutsE2ETests.testCopyURLFromFieldsPeekMenuIncognitoOddPagesSplitsAndRapidPresses`
- `testSiteSearchEncodingTemplatesKeywordsAndModeExits` → merged `ShortcutsE2ETests.testSiteSearchEditorChipEncodingAndTamperedLists`
- `testTamperedSiteSearchListLoadsSafelyAndEmptyListPersists` → merged `ShortcutsE2ETests.testSiteSearchEditorChipEncodingAndTamperedLists`
- `testAutoPictureInPictureEdgeCasesRecordedWithoutAPiPWindow` → merged `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases`

**AdversarialSidebarLayoutE2ETests** (layout stream)

- `testPinnedHomeOnNonWebPagesHistoryAPIAndPendingLoads` → merged `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation`
- `testPinnedHomeAcrossHibernationFoldersFavoritesSplitAndDrags` → merged `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation`
- `testMuteCoversEverySoundAndSurvivesNavigationCrashAndHibernation` → merged `MediaE2ETests.testTabMuteAndTheMiniPlayerWithManyAudibleTabs`
- `testMiniPlayerPeekAndManyAudibleTabs` → merged `MediaE2ETests.testTabMuteAndTheMiniPlayerWithManyAudibleTabs`
- `testCompactModeAtEverySizeWithJitterOverlaysAndDrags` → merged `SidebarLayoutE2ETests.testFloatingSidebarAtEverySizeWithSplitCardsAndTheFindBar`
- `testCompactModeSplitQuickTogglesWindowsAndRightEdge` → merged `SidebarLayoutE2ETests.testFloatingSidebarAtEverySizeWithSplitCardsAndTheFindBar`
- `testCompactFloatingSidebarIsAboveTheFindBarAndEasels` → merged `SidebarLayoutE2ETests.testFloatingSidebarAtEverySizeWithSplitCardsAndTheFindBar`
- `testRightSidebarCardsTrafficLightsLittleArcAndRestore` → merged `SidebarLayoutE2ETests.testSidebarOnTheRightMirrorsTheLayoutAndLooksRightInLightAndDark`
- `testSwipeRefusalsMidSwipeSwitchLostEndAndRapidSwipes` → merged `SpaceSwipeE2ETests.testGesturesThatMustNotStartASwipe`
- `testSwipeFollowsTheFingersWithNaturalScrollingOnOrOffAndOneSpace` → merged `SpaceSwipeE2ETests.testNaturalScrollingDiagonalStartsAndASingleSpace`

**AdversarialSmoothSidebarE2ETests** (layout stream)

- `testCostOfOneAnimationStepAndLatencyOfThePicture` → kept `SidebarCollapseE2ETests.testCostOfOneAnimationStepAndLatencyOfThePicture`
- `testTenRapidShortcutPressesLandInTheParityStateWithHeldClock` → merged `SidebarCollapseE2ETests.testTenRapidShortcutPressesEndAtParityWithHeldAndRunningClock`
- `testTenRapidPressesWithTheRunningClockEndAtParity` → merged `SidebarCollapseE2ETests.testTenRapidShortcutPressesEndAtParityWithHeldAndRunningClock`
- `testCollapsingDuringAndSwipingDuringAChange` → merged `SidebarCollapseE2ETests.testCollapsingDuringASwipeAndWithOverlaysCommandBarFindBarOrPeekOpen`
- `testCollapsingWithAnOverlayCommandBarFindBarOrPeekOpen` → merged `SidebarCollapseE2ETests.testCollapsingDuringASwipeAndWithOverlaysCommandBarFindBarOrPeekOpen`
- `testWindowResizedSeveralTimesMidChange` → merged `SidebarCollapseE2ETests.testWindowResizedClosedOrMiniaturizedMidChangeLeavesNothingBehind`
- `testWindowClosedMidChangeLeavesNothingBehind` → merged `SidebarCollapseE2ETests.testWindowResizedClosedOrMiniaturizedMidChangeLeavesNothingBehind`
- `testWindowMiniaturizedMidChangeStillEnds` → merged `SidebarCollapseE2ETests.testWindowResizedClosedOrMiniaturizedMidChangeLeavesNothingBehind`
- `testTabSwitchNavigationAndCloseMidChange` → merged `SidebarCollapseE2ETests.testTabSwitchNavigationCloseCrashSplitEaselAndStartPageMidChange`
- `testTabCrashingMidChangeLeavesNoStuckCover` → merged `SidebarCollapseE2ETests.testTabSwitchNavigationCloseCrashSplitEaselAndStartPageMidChange`
- `testSplitPaneAddedAndRemovedMidChange` → merged `SidebarCollapseE2ETests.testTabSwitchNavigationCloseCrashSplitEaselAndStartPageMidChange`
- `testEaselAndStartPageSelectedMidChange` → merged `SidebarCollapseE2ETests.testTabSwitchNavigationCloseCrashSplitEaselAndStartPageMidChange`
- `testReduceMotionIsInstantEvenWithTheOverride` → merged `SidebarCollapseE2ETests.testReduceMotionIsInstantAndTheCollapseLooksRightInLightDarkLeftAndRight`
- `testMidChangeLookLightLeft` → merged `SidebarCollapseE2ETests.testReduceMotionIsInstantAndTheCollapseLooksRightInLightDarkLeftAndRight`
- `testMidChangeLookDarkLeft` → merged `SidebarCollapseE2ETests.testReduceMotionIsInstantAndTheCollapseLooksRightInLightDarkLeftAndRight`
- `testMidChangeLookLightRight` → merged `SidebarCollapseE2ETests.testReduceMotionIsInstantAndTheCollapseLooksRightInLightDarkLeftAndRight`
- `testMidChangeLookDarkRight` → merged `SidebarCollapseE2ETests.testReduceMotionIsInstantAndTheCollapseLooksRightInLightDarkLeftAndRight`
- `testFloatingSlideToggledMidSlideAndHoverRevealDuringAChange` → merged `SidebarCollapseE2ETests.testFloatingSlideMidSlideHoverRevealAndTheResizeHandleThroughTheFoldAway`
- `testDraggingTheHandleBackAndForthThroughTheFoldAwayWithAnimation` → merged `SidebarCollapseE2ETests.testFloatingSlideMidSlideHoverRevealAndTheResizeHandleThroughTheFoldAway`
- `testBusyPageDoesNotHoldTheMoveBack` → merged `SidebarCollapseE2ETests.testBusyPageAndAPageThatNeverFinishedLoadingDoNotHoldTheMoveBack`
- `testPageThatNeverFinishedLoadingStillAnimatesOrChangesAtOnce` → merged `SidebarCollapseE2ETests.testBusyPageAndAPageThatNeverFinishedLoadingDoNotHoldTheMoveBack`

**AdversarialSpacePushQAE2ETests** (swipe stream)

- `testAColdTargetNeverShowsWhiteInTheCardInEitherAppearance` → merged `SpaceSwitchE2ETests.testBlankFacesNeverWhiteInLightAndDark`
- `testDarkPushHasNoBrightPixelAtAnyFractionClickOrSwipe` → merged `SpaceSwitchE2ETests.testBlankFacesNeverWhiteInLightAndDark`
- `testBlankFacesMatchTheCardInLightAndDarkAndThroughLanding` → merged `SpaceSwitchE2ETests.testBlankFacesNeverWhiteInLightAndDark`
- `testASpacesOwnColourNeverTintsTheIncomingCardFace` → merged `SpaceSwitchE2ETests.testBlankFacesNeverWhiteInLightAndDark`
- `testTheCardKeepsFollowingTheFingersPastTheSidebarsWidth` → merged `SpaceSwitchE2ETests.testLongPullsHugePullsReversalsAndMomentumAfterRelease`
- `testLongPullsSettleOverTheirWholeDistanceBothWays` → merged `SpaceSwitchE2ETests.testLongPullsHugePullsReversalsAndMomentumAfterRelease`
- `testAHugePullIsClampedToTheCardsWidth` → merged `SpaceSwitchE2ETests.testLongPullsHugePullsReversalsAndMomentumAfterRelease`
- `testReversalsThroughZeroWithThreeSpacesRebuildCleanly` → merged `SpaceSwitchE2ETests.testLongPullsHugePullsReversalsAndMomentumAfterRelease`
- `testMomentumAfterReleaseSwitchesOnceAndLeavesNothing` → merged `SpaceSwitchE2ETests.testLongPullsHugePullsReversalsAndMomentumAfterRelease`
- `testTheWrappedNeighbourDeletedMidSwipeEndsCleanly` → merged `SpaceSwitchE2ETests.testWrappedNeighbourDeletedSpaceAddedAndProfilesDuringAPush`
- `testASpaceAddedMidPushDoesNotRedirectIt` → merged `SpaceSwitchE2ETests.testWrappedNeighbourDeletedSpaceAddedAndProfilesDuringAPush`
- `testTwoSpacesInDifferentProfilesPushAndSwitchTheProfile` → merged `SpaceSwitchE2ETests.testWrappedNeighbourDeletedSpaceAddedAndProfilesDuringAPush`
- `testAPushNeverTakesAPageShownInAnotherWindow` → merged `SpaceSwitchE2ETests.testPushAnotherWindowIncognitoAndNoLayout`
- `testIncognitoWithSeveralSpacesWrapsAndPushes` → merged `SpaceSwitchE2ETests.testPushAnotherWindowIncognitoAndNoLayout`
- `testSwipesStartOverTrafficLightsPillDotsAndTheMiniPlayer` → merged `SpaceSwitchE2ETests.testSwipesStartOverChromeNothingOverTheCardLittleArcAndTheOuterEdge`
- `testNothingLaidOverTheCardStartsASwipe` → merged `SpaceSwitchE2ETests.testSwipesStartOverChromeNothingOverTheCardLittleArcAndTheOuterEdge`
- `testLittleArcIsNotAWindowThatSwipesBetweenSpaces` → merged `SpaceSwitchE2ETests.testSwipesStartOverChromeNothingOverTheCardLittleArcAndTheOuterEdge`
- `testTheOuterEdgeStillDragsAndDoubleClicksAfterASwipeFromIt` → merged `SpaceSwitchE2ETests.testSwipesStartOverChromeNothingOverTheCardLittleArcAndTheOuterEdge`
- `testAPushLaysOutNothingAndResizesNothing` → merged `SpaceSwitchE2ETests.testPushAnotherWindowIncognitoAndNoLayout`

**AdversarialSpaceSwipeE2ETests** (swipe stream)

- `testPreviewCostWithAHundredTabsFoldersAndFavorites` → merged `SpaceSwipeE2ETests.testPreviewCostIdsAndMatchAfterLanding`
- `testThePreviewRepeatsNoIdAndCannotBePressed` → merged `SpaceSwipeE2ETests.testPreviewCostIdsAndMatchAfterLanding`
- `testPreviewMatchesTheRealSidebarAfterLandingForEveryKindOfSpace` → merged `SpaceSwipeE2ETests.testPreviewCostIdsAndMatchAfterLanding`
- `testSpacesAddedAndRemovedMidDragLeaveNothingBehind` → merged `SpaceSwipeE2ETests.testSpaceChangesInterruptionsDotsAndACollapseMidSwipe`
- `testEveryInterruptionLeavesNothingBehind` → merged `SpaceSwipeE2ETests.testSpaceChangesInterruptionsDotsAndACollapseMidSwipe`
- `testLandingShowsTheTargetsSelectionWithoutReloadingAnything` → merged `SpaceSwipeE2ETests.testLandingSelectionLooksAndReduceMotionFollowing`
- `testRapidReversedMomentumLostAndCancelledGestures` → merged `SpaceSwipeE2ETests.testRapidReversedMomentumLostAndCancelledGestures`
- `testReversalThroughZeroRebuildsThePreviewForTheOtherSide` → merged `SpaceSwipeE2ETests.testRapidReversedMomentumLostAndCancelledGestures`
- `testMomentumOnlyLostEndAndCancelledGesturesLeaveNothing` → merged `SpaceSwipeE2ETests.testRapidReversedMomentumLostAndCancelledGestures`
- `testSwipesThatMustNotStart` → merged `SpaceSwipeE2ETests.testGesturesThatMustNotStartASwipe`
- `testOnlyOneSpaceAndTheSidebarOnTheRight` → merged `SpaceSwipeE2ETests.testNaturalScrollingDiagonalStartsAndASingleSpace`
- `testDotsClickedDuringASlideAndCollapseInteractions` → merged `SpaceSwipeE2ETests.testSpaceChangesInterruptionsDotsAndACollapseMidSwipe`
- `testSwipeOverAMovingCollapseKeepsThePreviewOnTopOfTheSidebar` → merged `SpaceSwipeE2ETests.testSpaceChangesInterruptionsDotsAndACollapseMidSwipe`
- `testReduceMotionStillFollowsTheFingersAndLandsAtOnceInLightAndDark` → merged `SpaceSwipeE2ETests.testLandingSelectionLooksAndReduceMotionFollowing`
- `testColourAtZeroHalfAndOneEqualsTheNormalLookAfterLanding` → merged `SpaceSwipeE2ETests.testLandingSelectionLooksAndReduceMotionFollowing`
- `testLandedLookEqualsAnInstantSwitch` → merged `SpaceSwipeE2ETests.testLandingSelectionLooksAndReduceMotionFollowing`
- `testSwipingOneWindowDoesNotTouchTheOther` → merged `SpaceSwipeE2ETests.testRapidReversedMomentumLostAndCancelledGestures`

**AdversarialStateBlendsE2ETests** (motion stream)

- `testAPageThatWasInTheGhostFillsEveryHostAfterwards` → merged `MotionE2ETests.testTheOutgoingPageChangesUnderTheGhost`
- `testClosingTheOutgoingTabMidBlendLandsTheBlendAndReleasesItsWebView` → merged `MotionE2ETests.testTheOutgoingPageChangesUnderTheGhost`
- `testUnloadingTheOutgoingTabMidBlendByHibernationAndByMemoryPressureLandsTheBlend` → merged `MotionE2ETests.testTheOutgoingPageChangesUnderTheGhost`
- `testTheOutgoingPageCrashingMidBlendDoesNotWedgeAnything` → merged `MotionE2ETests.testTheOutgoingPageChangesUnderTheGhost`
- `testTheOutgoingPageTakenByAnotherHostOrASplitMidBlendLandsTheBlend` → merged `MotionE2ETests.testTheOutgoingPageChangesUnderTheGhost`
- `testSpaceSwitchEaselAndWindowCloseMidBlendLeaveNoGhost` → merged `MotionE2ETests.testGhostLeftoversAndTheCommandBarWhileItFades`
- `testNothingStaysInTheWindowAfterTheBlendAndOnlyTheGhostJoinsTheSelectedPage` → merged `MotionE2ETests.testGhostLeftoversAndTheCommandBarWhileItFades`
- `testEveryRealCardPresentsFocusedAndDismissesOnceEvenWithEscMidFadeIn` → merged `MotionE2ETests.testCardsTakeFocusDismissOnceAndNeverHitTheGhost`
- `testTypingRightAfterOpeningHistoryReachesItsSearchField` → merged `MotionE2ETests.testCardsTakeFocusDismissOnceAndNeverHitTheGhost`
- `testACardDismissedBeforeItsDelayedFocusRunsNeverTakesTheKeyboard` → merged `MotionE2ETests.testCardsTakeFocusDismissOnceAndNeverHitTheGhost`
- `testReplacingAFadingCardAndClickingOutsideNeverHitsTheGhost` → merged `MotionE2ETests.testCardsTakeFocusDismissOnceAndNeverHitTheGhost`
- `testTheSpaceColourPreviewStillRevertsOnEscWhileTheCardFades` → merged `MotionE2ETests.testCardsTakeFocusDismissOnceAndNeverHitTheGhost`
- `testCommandBarTakesTypingAndReturnWhileFadingInAndGivesTheKeyboardBackAtOnce` → merged `MotionE2ETests.testGhostLeftoversAndTheCommandBarWhileItFades`
- `testCommandBarOpenTwiceFastEscMidFadeInAndReopenWhileLeaving` → merged `MotionE2ETests.testGhostLeftoversAndTheCommandBarWhileItFades`
- `testTwentyRapidOpensAndClosesKeepTheModelFramesHittableAndLeaveNothingRunning` → merged `MotionE2ETests.testSidebarRowsSlideFromWhereTheyAreDrawn`
- `testASecondChangeSlidesFromWhereTheRowIsDrawnNotWhereItWasGoing` → merged `MotionE2ETests.testSidebarRowsSlideFromWhereTheyAreDrawn`
- `testAChangeDuringASwipeOffsetStartsNoRowRunAndFoldersAndDragsStayExact` → merged `MotionE2ETests.testSidebarRowsSlideFromWhereTheyAreDrawn`
- `testAnAutoArchiveSweepRemovingManyRowsLeavesTheSurvivorsExactAndStill` → merged `MotionE2ETests.testSidebarRowsSlideFromWhereTheyAreDrawn`
- `testReduceMotionEveryBlendIsAShortFadeWithNoScaleOrSlide` → merged `MotionE2ETests.testRealClockCostAndReduceMotionForEveryBlend`

**AdversarialTidyTabsE2ETests** (ai stream)

- `testUnrepairableAnswersLeaveTheSidebarAlone` → merged `TidyTabsE2ETests.testPlanRepairAndValidation`
- `testNearMissAnswersAreRepairedIntoValidPlansOrDoNothing` → merged `TidyTabsE2ETests.testPlanRepairAndValidation`
- `testTheModsStrictValidationRejectsEveryBrokenPartition` → merged `TidyTabsE2ETests.testPlanRepairAndValidation`
- `testRepairRulesOnTheModelsRealMistakes` → merged `TidyTabsE2ETests.testPlanRepairAndValidation`
- `testThePartitionStrategyStillWorksOnItsOwnTask` → merged `TidyTabsE2ETests.testStrategiesPartitionAutoAndVocabulary`
- `testTheAutoStrategyAsksForCategoriesThenAssignsEveryTab` → merged `TidyTabsE2ETests.testStrategiesPartitionAutoAndVocabulary`
- `testAutoUsesGroupsAndAMergePassWhenTheListNeedsBatches` → merged `TidyTabsE2ETests.testStrategiesPartitionAutoAndVocabulary`
- `testVocabularyAndAssignmentAnswersAreFilteredAndBounded` → merged `TidyTabsE2ETests.testStrategiesPartitionAutoAndVocabulary`
- `testTheModelFailingInOtherWaysLeavesTheSidebarAlone` → merged `TidyTabsE2ETests.testModelFailuresDissolvedGroupsAndTabOpenedMidRun`
- `testAnAnswerThatDissolvesEveryExistingGroupIsRefused` → merged `TidyTabsE2ETests.testModelFailuresDissolvedGroupsAndTabOpenedMidRun`
- `testATabOpenedWhileTheModelWorksDiscardsTheResult` → merged `TidyTabsE2ETests.testModelFailuresDissolvedGroupsAndTabOpenedMidRun`
- `testATabClosedOrMovedWhileTheModelWorksDiscardsTheResult` → merged `TidyTabsE2ETests.testTabClosedSpaceSwitchedAndCancelledMidRun`
- `testSwitchingSpaceWhileTheModelWorksDiscardsTheResult` → merged `TidyTabsE2ETests.testTabClosedSpaceSwitchedAndCancelledMidRun`
- `testCancelledRunIgnoresTheLateAnswer` → merged `TidyTabsE2ETests.testTabClosedSpaceSwitchedAndCancelledMidRun`
- `testTheDeadlineEndsARunThatNeverAnswers` → merged `TidyTabsE2ETests.testDeadlinePowerAndFailedApplyRollbacks`
- `testPowerRestrictionDoesNotBlockAUserStartedRun` → merged `TidyTabsE2ETests.testDeadlinePowerAndFailedApplyRollbacks`
- `testAFailedApplyRollsBackExactly` → merged `TidyTabsE2ETests.testDeadlinePowerAndFailedApplyRollbacks`
- `testAFailedApplyRestoresEmptiedFoldersAndExpansion` → merged `TidyTabsE2ETests.testDeadlinePowerAndFailedApplyRollbacks`
- `testUndoRefusesWhenTodayChangedAfterTheTidy` → merged `TidyTabsE2ETests.testUndoRefusalsAndBigSpacesBatched`
- `testUndoTwiceAndUndoAfterAnotherTidy` → merged `TidyTabsE2ETests.testUndoRefusalsAndBigSpacesBatched`
- `testBigSpacesAreBatchedWithinTheContextAndMerged` → merged `TidyTabsE2ETests.testUndoRefusalsAndBigSpacesBatched`
- `testTheCallCapLimitsTheRunToTheNewestTabs` → merged `TidyTabsE2ETests.testCallCapAndWhatTheModelSees`
- `testOnlyIdTitleHostAndFolderNameGoToTheModel` → merged `TidyTabsE2ETests.testCallCapAndWhatTheModelSees`
- `testTitlesThatTryToTalkToTheModelStayInsideTheDataBlock` → merged `TidyTabsE2ETests.testCallCapAndWhatTheModelSees`
- `testTitlesAreCollapsedAndBounded` → merged `TidyTabsE2ETests.testCallCapAndWhatTheModelSees`

**AdversarialTidyTabsQAE2ETests** (ai stream)

- `testTypingInTheFindBarDuringTheUndoWindowIsNotTheTidysUndo` → merged `TidyTabsE2ETests.testUndoWithFindBarSidebarFocusAndTextEditors`
- `testEditUndoWithTheSidebarFocusedUndoesTheTidyExactlyOnce` → merged `TidyTabsE2ETests.testUndoWithFindBarSidebarFocusAndTextEditors`
- `testTheTidyUndoManagerIsNotOfferedToATextEditorOrAPage` → merged `TidyTabsE2ETests.testUndoWithFindBarSidebarFocusAndTextEditors`
- `testATitleChangingWhileTheModelWorksDoesNotDiscardTheTidy` → merged `TidyTabsE2ETests.testTitleChangeWindowCloseAndSpaceDeleteMidRun`
- `testClosingTheWindowMidRunCancelsTheRunAndLeavesNoTask` → merged `TidyTabsE2ETests.testTitleChangeWindowCloseAndSpaceDeleteMidRun`
- `testDeletingTheSpaceMidRunEndsCleanly` → merged `TidyTabsE2ETests.testTitleChangeWindowCloseAndSpaceDeleteMidRun`
- `testAnArchiveSweepMidRunDiscardsTheResult` → merged `TidyTabsE2ETests.testArchiveSweepProfileDeleteAndRapidFire`
- `testTheProfileBeingDeletedMidRunEndsCleanly` → merged `TidyTabsE2ETests.testArchiveSweepProfileDeleteAndRapidFire`
- `testRapidFirePressesOfEveryEntryPointStayConsistent` → merged `TidyTabsE2ETests.testArchiveSweepProfileDeleteAndRapidFire`
- `testTidyWithAnEaselANoteAPeekAndTheCommandBarOpen` → merged `TidyTabsE2ETests.testEaselPeekCommandBarPrivateKeyAndTwoWindows`
- `testTheKeyInAPrivateWindowRefusesWithoutARun` → merged `TidyTabsE2ETests.testEaselPeekCommandBarPrivateKeyAndTwoWindows`
- `testTwoWindowsOfTheSameProfileTidyingAtOnce` → merged `TidyTabsE2ETests.testEaselPeekCommandBarPrivateKeyAndTwoWindows`
- `testTheUndoNoticeLeavesNoTimerWhenReplacedOrUsed` → merged `TidyTabsE2ETests.testUndoNoticeTimersMovedTabsAndRelaunch`
- `testUndoAfterTheUserMovedClosedOrOpenedATabIsRefusedWithANotice` → merged `TidyTabsE2ETests.testUndoNoticeTimersMovedTabsAndRelaunch`
- `testUndoDoesNotSurviveARelaunch` → merged `TidyTabsE2ETests.testUndoNoticeTimersMovedTabsAndRelaunch`
- `testHostileGroupNamesAreSanitisedOrDropped` → merged `TidyTabsE2ETests.testHostileNamesLanguagesLongNamesAndHugeAnswers`
- `testOtherLanguagesCatchAllsAndIdSpellingsAreNotAccepted` → merged `TidyTabsE2ETests.testHostileNamesLanguagesLongNamesAndHugeAnswers`
- `testAFiveHundredCharacterNameAndEmojiNames` → merged `TidyTabsE2ETests.testHostileNamesLanguagesLongNamesAndHugeAnswers`
- `testAHugeAnswerIsBoundedAndHarmless` → merged `TidyTabsE2ETests.testHostileNamesLanguagesLongNamesAndHugeAnswers`
- `testHostileTitlesStayOneBoundedLineEach` → merged `TidyTabsE2ETests.testHostileTitlesAndUnloadedTabs`
- `testTwoHundredTabsAreBatchedWithinTheCallCapWithoutStallingTheMainThread` → merged `TidyTabsE2ETests.testTwoHundredFourHundredAndOverTheCallCap`
- `testFourHundredTabsUseEveryCallAndStillApply` → merged `TidyTabsE2ETests.testTwoHundredFourHundredAndOverTheCallCap`
- `testMoreTabsThanTheCallCapTidiesTheNewestFourHundred` → merged `TidyTabsE2ETests.testTwoHundredFourHundredAndOverTheCallCap`
- `testUnloadedTabsAreTidiedWithoutBeingLoaded` → merged `TidyTabsE2ETests.testHostileTitlesAndUnloadedTabs`
- `testWhatMayMoveIntoATodayFolder` → merged `TidyTabsE2ETests.testFolderMovesFolderRowCloseAndArchive`
- `testClosingAFolderRowAndReopeningATabThatWasInOne` → merged `TidyTabsE2ETests.testFolderMovesFolderRowCloseAndArchive`
- `testArchivingTabsInsideFoldersAndRestoringThem` → merged `TidyTabsE2ETests.testFolderMovesFolderRowCloseAndArchive`
- `testFolderRowsTheBroomAndTheNoticeFitInLightAndDark` → merged `TidyTabsE2ETests.testLayoutNoReloadCollapsedFolderAndUndoAfterChange`
- `testNoTabIsReloadedByATidyOrItsUndo` → merged `TidyTabsE2ETests.testLayoutNoReloadCollapsedFolderAndUndoAfterChange`
- `testSelectingATabInACollapsedTodayFolderOpensTheFolder` → merged `TidyTabsE2ETests.testLayoutNoReloadCollapsedFolderAndUndoAfterChange`
- `testEditUndoAfterTodayChangedIsRefusedInsideTheManager` → merged `TidyTabsE2ETests.testLayoutNoReloadCollapsedFolderAndUndoAfterChange`

**AdversarialTranslationE2ETests** (daily stream)

- `testTranslateGlyphShowsWithoutHoveringWheneverTheHostFits` → merged `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases`
- `testCommandBarFindsCommandsByPrefixesButNotSiteNames` → merged `TranslationE2ETests.testCommandBarAndMenuToggleAndPrefixMatching`
- `testShowOriginalRestoresFormsEditsAndSelection` → merged `TranslationE2ETests.testTranslateInPlaceRestoresExactlyIncludingFormsAndSelection`
- `testPagesThatRewriteTheirTextWhileTranslated` → merged `TranslationE2ETests.testDynamicContentAndPagesThatRewriteTheirText`
- `testHostilePageWorldCannotReachOrBreakTranslation` → merged `TranslationE2ETests.testHostilePageWorldAndUnicodeOptOutsShadowDOMAndIframes`
- `testHugeDeepAndGiantPages` → merged `TranslationE2ETests.testLargeHugeDeepAndGiantPages`
- `testUnicodeOptOutsShadowDOMAndIframes` → merged `TranslationE2ETests.testHostilePageWorldAndUnicodeOptOutsShadowDOMAndIframes`
- `testTranslatorThatMisbehaves` → merged `TranslationE2ETests.testFailuresAndMisbehavingTranslatorsRestoreTheOriginal`
- `testReloadCloseSwitchAndHibernateWhileTranslated` → merged `TranslationE2ETests.testNavigationReloadCloseSwitchAndHibernateEndOrKeepTheTranslation`
- `testSplitViewPeekAndSecondWindow` → kept `TranslationE2ETests.testSplitViewPeekAndSecondWindow`
- `testDetectionEdgeCases` → merged `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases`
- `testAlwaysTranslateInIncognitoSavesNothing` → merged `TranslationE2ETests.testIncognitoTranslatesAndRecordsNothing`
- `testCardInANarrowWindowWithLongLanguageNames` → merged `TranslationE2ETests.testCardInLightDarkAndANarrowWindow`

**AdversarialZenSwipeQAE2ETests** (swipe stream)

- `testMayBeginThenAZeroDeltaBeganStillStartsASwipeOverTheSidebar` → merged `SpaceSwipeE2ETests.testSwipesStartOverEverySidebarSubviewAndAScrolledList`
- `testASwipeStartsOverEveryKindOfSidebarSubview` → merged `SpaceSwipeE2ETests.testSwipesStartOverEverySidebarSubviewAndAScrolledList`
- `testAScrolledLongListAndTheRightHandSidebarStillSwipe` → merged `SpaceSwipeE2ETests.testSwipesStartOverEverySidebarSubviewAndAScrolledList`
- `testSwipeOnTheFloatingSidebarKeepsItRevealed` → merged `SpaceSwipeE2ETests.testFloatingSidebarSettlingSlideAndClaimCostWithPinnedTabs`
- `testANewSwipeOverASettlingSlideLandsItAndStartsFromRest` → merged `SpaceSwipeE2ETests.testFloatingSidebarSettlingSlideAndClaimCostWithPinnedTabs`
- `testMetricClaimEventCostWithThirtyPinnedTabs` → merged `SpaceSwipeE2ETests.testFloatingSidebarSettlingSlideAndClaimCostWithPinnedTabs`

**AirTrafficControlSmokeE2ETests** (web stream)

- `testRulesRouteLinksFirstMatchWinsAndPersist` → merged `AirTrafficControlE2ETests.testRulesRouteInvalidRegexAndDeletedTargetSpace`
- `testInvalidRegexShowsBannerAndAddsNothing` → merged `AirTrafficControlE2ETests.testRulesRouteInvalidRegexAndDeletedTargetSpace`
- `testDeletedTargetSpaceFallsBackSafely` → merged `AirTrafficControlE2ETests.testRulesRouteInvalidRegexAndDeletedTargetSpace`

**ArchiveRetentionSmokeE2ETests** (easels stream)

- `testExpiredArchiveRowsGoWithEaselDocumentsAndPictureFoldersAndNothingElseDoes` → merged `EaselsE2ETests.testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse`
- `testExpiryRunsAtLaunchAndWhileTheAppRunsWithAShortRetention` → merged `EaselsE2ETests.testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse`
- `testDrawerSaysHowLongIsLeftOnlyInTheLastDays` → merged `EaselsE2ETests.testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse`
- `testIncognitoHasNoArchiveToExpire` → merged `EaselsE2ETests.testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse`

**AskPageSmokeE2ETests** (ai stream)

- `testToggleHintAndFindModeStayAsTheyWere` → merged `PageAIE2ETests.testAskToggleQuotesAndPageDoesntSay`
- `testAnswerShowsQuoteChipsThatHighlightThePassage` → merged `PageAIE2ETests.testAskToggleQuotesAndPageDoesntSay`
- `testPageDoesntSay` → merged `PageAIE2ETests.testAskToggleQuotesAndPageDoesntSay`
- `testFoundButUngroundedShowsNoAnswerText` → merged `PageAIE2ETests.testAskGroundingAndTurns`
- `testUnmatchedQuotesAreDroppedMatchedKept` → merged `PageAIE2ETests.testAskGroundingAndTurns`
- `testThreeTurnsThenAFreshContext` → merged `PageAIE2ETests.testAskGroundingAndTurns`
- `testLongPageSelectsChunksLexically` → merged `PageAIE2ETests.testAskLongPageEscapeAndFromSummary`
- `testEscapeAndCloseEndTheSession` → merged `PageAIE2ETests.testAskLongPageEscapeAndFromSummary`
- `testAskFromTheSummaryCard` → merged `PageAIE2ETests.testAskLongPageEscapeAndFromSummary`
- `testAnswerCardLayoutLightAndDark` → kept `PageAIE2ETests.testAskAnswerCardLayoutLightAndDark`

**AskProviderSmokeE2ETests** (ai stream)

- `testBuiltInProvidersPrefillOnlyWhereDocumented` → merged `PageAIE2ETests.testAskProvidersTemplateAndSettingsPicker`
- `testCustomTemplateIsValidatedLikeSiteSearch` → merged `PageAIE2ETests.testAskProvidersTemplateAndSettingsPicker`
- `testRowIsNeverFirstAndReturnKeepsItsMeaning` → merged `PageAIE2ETests.testAskRowOrderPresenceAndPicking`
- `testNoRowForAnAddressNoProviderOrEmptyText` → merged `PageAIE2ETests.testAskRowOrderPresenceAndPicking`
- `testPickingTheRowOpensANewTabWithTheQuestionAndSendsNothingElse` → merged `PageAIE2ETests.testAskRowOrderPresenceAndPicking`
- `testAskWorksWithOnDeviceAIOffAndIncognitoOnlyWhenPicked` → merged `PageAIE2ETests.testAskProviderWithAIOffIncognitoAndCopyCard`
- `testCopyCardShowsTheQuestionAndCopiesToAPrivatePasteboard` → merged `PageAIE2ETests.testAskProviderWithAIOffIncognitoAndCopyCard`
- `testSettingsPickerListsEveryProviderAndPersists` → merged `PageAIE2ETests.testAskProvidersTemplateAndSettingsPicker`

**BlockListsSmokeE2ETests** (web stream)

- `testConversionTableSkipsWhatWebKitCantExpressAndEverythingCompiles` → merged `ContentBlockingE2ETests.testFilterListConversionOptInAndOnboardingOffer`
- `testOptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything` → merged `ContentBlockingE2ETests.testFilterListConversionOptInAndOnboardingOffer`
- `testOnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn` → merged `ContentBlockingE2ETests.testFilterListConversionOptInAndOnboardingOffer`
- `testWeeklyUpdatesUseETagAndLastModifiedAndSwapAtomically` → merged `ContentBlockingE2ETests.testFilterListUpdatesAndAHugeListIsSharded`
- `testUpdateNowButtonAsksAgainWithConditionalRequests` → merged `ContentBlockingE2ETests.testFilterListUpdatesAndAHugeListIsSharded`
- `testA150000FilterListIsShardedUnderWebKitsLimitAndTheAppStaysResponsive` → merged `ContentBlockingE2ETests.testFilterListUpdatesAndAHugeListIsSharded`

**BoostsSmokeE2ETests** (web stream)

- `testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff` → merged `ContentBlockingE2ETests.testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist`
- `testBoostsStayOnTheirOriginDeleteCleanlyAndSurviveMalformedJS` → merged `ContentBlockingE2ETests.testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist`
- `testZapHidesTheClickedElementForGood` → merged `ContentBlockingE2ETests.testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist`

**BrowserShellSmokeE2ETests** (shell stream)

- `testShellChromeIdentifiersAndScribbleTrafficLights` → merged `BrowserShellE2ETests.testChromeCommandBarAndNavigationControls`
- `testCommandBarOpensURLInNewTabAndNavigationControlsWork` → merged `BrowserShellE2ETests.testChromeCommandBarAndNavigationControls`
- `testCommandBarSearchRoutingKeyboardSelectionAndEscape` → merged `BrowserShellE2ETests.testChromeCommandBarAndNavigationControls`
- `testSidebarCollapseExpandsWebContainerAndRestores` → merged `BrowserShellE2ETests.testSidebarCollapseTabSwitchAndShortcuts`
- `testTabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen` → merged `BrowserShellE2ETests.testSidebarCollapseTabSwitchAndShortcuts`
- `testSafariUserAgentOnTheWireAndInJavaScript` → merged `BrowserShellE2ETests.testUserAgentCompactedScriptsAndPopups`
- `testCompactedPageScriptsParseAndInstall` → merged `BrowserShellE2ETests.testUserAgentCompactedScriptsAndPopups`
- `testWebContentCrashShowsBannerOnlyInThatTabAndReloadRecovers` → merged `BrowserShellE2ETests.testCrashErrorsDialogsAndFormResubmit`
- `testNavigationErrorsForUnreachablePortAndUnknownScheme` → merged `BrowserShellE2ETests.testCrashErrorsDialogsAndFormResubmit`
- `testJavaScriptDialogsAppearInsideTheTab` → merged `BrowserShellE2ETests.testCrashErrorsDialogsAndFormResubmit`
- `testPopupOpensAsRelatedTabWithOpenerAndClosesItself` → merged `BrowserShellE2ETests.testUserAgentCompactedScriptsAndPopups`
- `testAttachmentDownloadLandsInTheDownloadsFolder` → merged `BrowserShellE2ETests.testAttachmentDownloadAndFileInput`
- `testFileInputUsesOpenPanelHook` → merged `BrowserShellE2ETests.testAttachmentDownloadAndFileInput`
- `testBrowserShortcutsWinOverAFocusedWebField` → merged `BrowserShellE2ETests.testSidebarCollapseTabSwitchAndShortcuts`

**BuildIdentitySmokeE2ETests** (web stream)

- `testTestHostIsTheDevApp` → merged `AppIdentityE2ETests.testDevBuildIdentityStorageNamesAndLedgerRules`
- `testStorageNamesPerIdentity` → merged `AppIdentityE2ETests.testDevBuildIdentityStorageNamesAndLedgerRules`
- `testSettingsShowsTheDevBuild` → merged `AppIdentityE2ETests.testDevBuildIdentityStorageNamesAndLedgerRules`
- `testLedgerSkipsStoresOfRunningHosts` → merged `AppIdentityE2ETests.testDevBuildIdentityStorageNamesAndLedgerRules`

**CaptureDestinationsE2ETests** (easels stream)

- `testCaptureInsideAPeekIsOfThePeekedPageAndLeavesThePeekOpen` → merged `CaptureE2ETests.testWhichPageIsCapturedAPeekTheFocusedSplitPaneAndNothingOnAnEaselOrNote`
- `testCaptureInASplitViewIsOfTheFocusedPane` → merged `CaptureE2ETests.testWhichPageIsCapturedAPeekTheFocusedSplitPaneAndNothingOnAnEaselOrNote`
- `testANavigationBetweenTheSnapshotAndTheCheckAbortsWholePageAndRegionCaptures` → merged `CaptureE2ETests.testOddPagesCrashesAndNavigationsMidCaptureAreRefusedNotHungAndLeaveNothingBehind`
- `testCopyWritesPNGAndTIFFToThePrivatePasteboardOnly` → merged `CaptureE2ETests.testCopyAndSaveGoWhereTheyShouldAndSaveFailuresAreNotices`
- `testSaveWritesAPNGThroughTheSavePanelHookAndCancelWritesNothing` → merged `CaptureE2ETests.testCopyAndSaveGoWhereTheyShouldAndSaveFailuresAreNotices`
- `testAddToEaselNewAndExistingStoresPicturesAsFilesAndSurvivesARelaunch` → merged `CaptureE2ETests.testAddToEaselNewAndExistingDeletedArchivedOrInAnotherWindow`
- `testIncognitoOffersNoEaselKeepsNothingAndStillCopiesAndSaves` → merged `CaptureE2ETests.testIncognitoKeepsNothingAndADeletedProfileLeavesNoFilesBehind`

**CaptureRulesE2ETests** (easels stream)

- `testAnEaselOrANoteHasNothingToCaptureAndAPeekOverItDoes` → merged `CaptureE2ETests.testWhichPageIsCapturedAPeekTheFocusedSplitPaneAndNothingOnAnEaselOrNote`
- `testTheShortcutIsRebindableAndTheMenuFollowsIt` → merged `CaptureE2ETests.testRegionCaptureByShortcutAndCommandBarHasTheRealPixelsAndEveryWayOutCancels`
- `testStoreKeepsFilesAndSidecarsListsNewestFirstAndPrunesAtTheCaps` → merged `CaptureE2ETests.testTheCaptureStoreKeepsFilesAndSidecarsHoldsItsCapsAndNeverKeepsCredentials`
- `testCapturesAreKeptWithoutCredentialsAndGoWithTheirProfile` → merged `CaptureE2ETests.testTheCaptureStoreKeepsFilesAndSidecarsHoldsItsCapsAndNeverKeepsCredentials`
- `testPickerAndCardLookInLightAndDarkAndTheOverlayFadesThroughAereMotion` → merged `CaptureE2ETests.testPickerLookInLightAndDarkDegenerateDragsReduceMotionAndSplitDividers`

**CaptureSmokeE2ETests** (easels stream)

- `testRegionCaptureByShortcutHasTheRealPixelsOfTheDraggedArea` → merged `CaptureE2ETests.testRegionCaptureByShortcutAndCommandBarHasTheRealPixelsAndEveryWayOutCancels`
- `testEscapeMidDragAndOutsideClicksCancelWithNoCardAndNoFile` → merged `CaptureE2ETests.testRegionCaptureByShortcutAndCommandBarHasTheRealPixelsAndEveryWayOutCancels`
- `testRegionCaptureFromTheCommandBar` → merged `CaptureE2ETests.testRegionCaptureByShortcutAndCommandBarHasTheRealPixelsAndEveryWayOutCancels`
- `testWholePageCaptureOfATallPageIncludesTheBottom` → merged `CaptureE2ETests.testWholePageCaptureOfTallZoomedAndOddLayoutsIsCutAtTheCap`
- `testAPageOverTheCapIsCutAndTheNoticeSaysSo` → merged `CaptureE2ETests.testWholePageCaptureOfTallZoomedAndOddLayoutsIsCutAtTheCap`

**CommandBarV2SmokeE2ETests** (shell stream)

- `testHistoryRankedByFrecencyWithPinnedSpaceAndTabRows` → merged `BrowserShellE2ETests.testCommandBarHistoryRankingAndStaleAnswers`
- `testSlowHistoryAnswersForOldTextAreDiscarded` → merged `BrowserShellE2ETests.testCommandBarHistoryRankingAndStaleAnswers`

**ContentBlockingSmokeE2ETests** (web stream)

- `testStarterListBlocksAndTheSiteSwitchTurnsItOffAndOn` → merged `ContentBlockingE2ETests.testStarterListCustomRulesAndPerSpaceBlocking`
- `testCustomRulesAddToTheListAndMalformedJSONShowsABanner` → merged `ContentBlockingE2ETests.testStarterListCustomRulesAndPerSpaceBlocking`
- `testSpaceSwitchPeekAndLittleArc` → merged `ContentBlockingE2ETests.testStarterListCustomRulesAndPerSpaceBlocking`

**ControlsAuditE2ETests** (shell stream)

- `testSidebarButtonsAndTheStartPage` → merged `AuditsE2ETests.testSidebarButtonsStartPageAndFindPeekLittleArcButtons`
- `testFindCloseAndPeekAndLittleArcForwardButtons` → merged `AuditsE2ETests.testSidebarButtonsStartPageAndFindPeekLittleArcButtons`
- `testDeleteSpaceFolderMoveToTopAndSplitMenus` → merged `AuditsE2ETests.testSpaceFolderSplitMenusAndDeleteResetButtons`
- `testSpaceDeleteIncognitoArchiveAndSiteResetButtons` → merged `AuditsE2ETests.testSpaceFolderSplitMenusAndDeleteResetButtons`

**CrossFeatureContentE2ETests** (shell stream)

- `testATCMatchedLinksSkipLittleArcAndUnmatchedOnesUseIt` → merged `CrossFeatureE2ETests.testATCHibernationAndCommandBarAcrossSpaces`
- `testHibernationSparesTheTabPlayingVideo` → merged `CrossFeatureE2ETests.testATCHibernationAndCommandBarAcrossSpaces`
- `testCommandBarSwitchesSpacesAndResurrectsArchivedPages` → merged `CrossFeatureE2ETests.testATCHibernationAndCommandBarAcrossSpaces`
- `testBoostRunsOnABlockedPageAndBlockingHolds` → merged `CrossFeatureE2ETests.testBoostsBlockingReaderAndRelaunch`
- `testReaderOnABoostedArticleKeepsTheBoost` → merged `CrossFeatureE2ETests.testBoostsBlockingReaderAndRelaunch`
- `testClipToEaselKeepsTheLiveTabAndItsInput` → merged `CrossFeatureE2ETests.testClipToEaselAndMiniPlayer`
- `testMiniPlayerControlsAnotherSpacesMedia` → merged `CrossFeatureE2ETests.testClipToEaselAndMiniPlayer`
- `testBoostATCRuleAndEaselSurviveRelaunch` → merged `CrossFeatureE2ETests.testBoostsBlockingReaderAndRelaunch`

**CrossFeatureLayoutE2ETests** (shell stream)

- `testLittleArcPromotionThenSplitKeepsTypedInput` → merged `CrossFeatureE2ETests.testLittleArcPromotionZoomAndPeekWithSplits`
- `testZoomInOnePaneLeavesTheOtherAlone` → merged `CrossFeatureE2ETests.testLittleArcPromotionZoomAndPeekWithSplits`
- `testReduceMotionKeepsChromeStillAcrossSpaceSwitchAndLoading` → merged `CrossFeatureE2ETests.testSplitHibernationCollapseInspectorAndReduceMotion`
- `testPeekAboveSplitEscRestoresAndExpandAddsATab` → merged `CrossFeatureE2ETests.testLittleArcPromotionZoomAndPeekWithSplits`
- `testBackgroundSplitHibernatesAndRestoresBothPanes` → merged `CrossFeatureE2ETests.testSplitHibernationCollapseInspectorAndReduceMotion`
- `testSidebarCollapseWidensSplitAndKeepsMiniPlayer` → merged `CrossFeatureE2ETests.testSplitHibernationCollapseInspectorAndReduceMotion`
- `testInspectorTargetsTheFocusedBoostedPane` → merged `CrossFeatureE2ETests.testSplitHibernationCollapseInspectorAndReduceMotion`

**CrossFeatureProfilesE2ETests** (shell stream)

- `testContentBlockingSiteSwitchStaysOnItsProfile` → merged `ProfilesE2ETests.testBlockingExtensionsBoostsAndATCStayOnTheirProfile`
- `testExtensionInstalledInWorkRunsOnlyThere` → merged `ProfilesE2ETests.testBlockingExtensionsBoostsAndATCStayOnTheirProfile`
- `testBoostsAreScopedToTheirProfile` → merged `ProfilesE2ETests.testBlockingExtensionsBoostsAndATCStayOnTheirProfile`
- `testPeekCarriesTheSpaceProfileCookies` → merged `ProfilesE2ETests.testPeekIncognitoDownloadsAndOAuthPopupsFollowTheirProfile`
- `testIncognitoDownloadIsListedOnlyThereAndPurgedOnClose` → merged `ProfilesE2ETests.testPeekIncognitoDownloadsAndOAuthPopupsFollowTheirProfile`
- `testOAuthPopupStaysOnItsProfile` → merged `ProfilesE2ETests.testPeekIncognitoDownloadsAndOAuthPopupsFollowTheirProfile`
- `testATCRoutedLinkGetsTheTargetProfilesExtension` → merged `ProfilesE2ETests.testBlockingExtensionsBoostsAndATCStayOnTheirProfile`

**DailyChromeSmokeE2ETests** (shell stream)

- `testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane` → merged `BrowserShellE2ETests.testFindZoomAndReader`
- `testZoomIsPerOriginShowsAnIndicatorAndPersists` → merged `BrowserShellE2ETests.testFindZoomAndReader`
- `testReaderShowsTheArticleOnlyAndIsDisabledElsewhere` → merged `BrowserShellE2ETests.testFindZoomAndReader`
- `testDownloadsPopoverShowsProgressCancelsRevealsAndClears` → merged `BrowserShellE2ETests.testDownloadsPopoverAndSitePermissions`
- `testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested` → merged `BrowserShellE2ETests.testDownloadsPopoverAndSitePermissions`

**DesignSystemSmokeE2ETests** (motion stream)

- `testAppIconIsBundledAtFullResolutionWithInkAndCursorRed` → merged `DesignSystemE2ETests.testIconLogoPaperColoursBezelAndMarkGeometry`
- `testLogoMarkAndChromeIdentifiersRenderInTheMainWindow` → merged `DesignSystemE2ETests.testIconLogoPaperColoursBezelAndMarkGeometry`
- `testLightAndDarkAppearanceSwitchPaperColors` → merged `DesignSystemE2ETests.testIconLogoPaperColoursBezelAndMarkGeometry`
- `testChoosingASpaceRetintsTheBezel` → merged `DesignSystemE2ETests.testIconLogoPaperColoursBezelAndMarkGeometry`
- `testLoadingIndicatorAnimatesWhileLoadingAndFreezesUnderReduceMotion` → merged `DesignSystemE2ETests.testLoadingMarkAndBoxPurityVariantsAndBounds`
- `testMarkGeometryKeepsBrandRules` → merged `DesignSystemE2ETests.testIconLogoPaperColoursBezelAndMarkGeometry`

**DragBetweenWindowsSmokeE2ETests** (shell stream)

- `testATabDraggedToAnotherWindowsSidebarMovesThereLiveAndAcrossProfilesReopens` → merged `WindowsE2ETests.testTabDragsBetweenWindowsAndToOtherApps`
- `testADraggedTabCarriesItsURLAndTitleForOtherApps` → merged `WindowsE2ETests.testTabDragsBetweenWindowsAndToOtherApps`

**EaselCanvasPerformanceE2ETests** (easels stream)

- `testAHugeEaselOpensSmallAndScrollsAtTheCostOfTheViewportAtEveryZoom` → merged `EaselCanvasE2ETests.testHugeEaselsStayBoundedAndUndoTouchesOnlyOneCard`
- `testFiveThousandItemsLoadScrollAndCommitAtTheCostOfWhatChanges` → merged `EaselCanvasE2ETests.testFiveThousandItemsAndLazyCardViewsCostWhatChanges`
- `testUndoOfOneChangeInALargeEaselTouchesOnlyThatCard` → merged `EaselCanvasE2ETests.testHugeEaselsStayBoundedAndUndoTouchesOnlyOneCard`

**EaselCanvasSmokeE2ETests** (easels stream)

- `testTheCanvasGrowsRightDownAndLeftUpWithoutAnythingJumping` → merged `EaselCanvasE2ETests.testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators`
- `testDraggingACardToTheEdgesScrollsAndExtendsRightDownThenLeftUp` → merged `EaselCanvasE2ETests.testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators`
- `testResizingACardAndDrawingInkAtTheEdgeScrollAndExtend` → merged `EaselCanvasE2ETests.testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators`
- `testWheelAndTrackpadScrollBothAxesIncludingMomentum` → merged `EaselCanvasE2ETests.testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators`
- `testScrollIndicatorsFollowTheViewAndHideWhenEverythingFits` → merged `EaselCanvasE2ETests.testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators`
- `testExtentScrollAndZoomSurviveLeavingTheEaselAndARelaunchAndOldDocumentsOpenAsBefore` → merged `EaselCanvasE2ETests.testExtentScrollAndZoomPersistOldDocumentsOpenAndUndoStaysConsistent`
- `testAnOldFormatDocumentDecodesAndOpensExactlyAsBefore` → merged `EaselCanvasE2ETests.testExtentScrollAndZoomPersistOldDocumentsOpenAndUndoStaysConsistent`
- `testUndoAfterAMoveThatExtendedTheCanvasStaysConsistent` → merged `EaselCanvasE2ETests.testExtentScrollAndZoomPersistOldDocumentsOpenAndUndoStaysConsistent`
- `testZoomKeysZoomAnEaselAndPageZoomStaysForTabs` → merged `EaselCanvasE2ETests.testZoomKeysAnimateLandOnTheRightStepAndFollowCustomBindings`
- `testPinchZoomIsCenteredOnThePointerAndKeepsTheCanvasPointUnderIt` → merged `EaselCanvasE2ETests.testPinchZoomIsCenteredAndEditingWorksAtTheZoomExtremes`
- `testTheZoomStepAnimatesThroughTheMotionClockAndLandsWhenInterrupted` → merged `EaselCanvasE2ETests.testZoomKeysAnimateLandOnTheRightStepAndFollowCustomBindings`
- `testEditingATextCardAtTwoAndAHalfTimesZoomWorks` → merged `EaselCanvasE2ETests.testPinchZoomIsCenteredAndEditingWorksAtTheZoomExtremes`
- `testInkStaysSharpAtFourHundredPercent` → merged `EaselCanvasE2ETests.testInkAndPicturesStaySharpAndInCanvasCoordinatesAtEveryZoom`
- `testPicturesAreDrawnFromTheirSourceAtEveryZoom` → merged `EaselCanvasE2ETests.testInkAndPicturesStaySharpAndInCanvasCoordinatesAtEveryZoom`
- `testLightAndDarkSnapshotsOfAScrolledAndZoomedCanvasWithIndicators` → merged `EaselCanvasE2ETests.testTheViewLooksRightInLightAndDarkAndSurvivesCollapsesResizesAndTwoWindows`

**EaselLazyCardsE2ETests** (easels stream)

- `testOnlyItemsNearTheViewportHaveViewsAndScrollingBuildsTheRest` → merged `EaselCanvasE2ETests.testFiveThousandItemsAndLazyCardViewsCostWhatChanges`
- `testACommitChangesOnlyTheViewOfTheCardItTouched` → merged `EaselCanvasE2ETests.testFiveThousandItemsAndLazyCardViewsCostWhatChanges`
- `testAPlainBoxBelowThirtyPercentCanBeDraggedAndLetsGoOfItsViewAfterwards` → merged `EaselCanvasE2ETests.testFiveThousandItemsAndLazyCardViewsCostWhatChanges`

**EaselShortcutRulesE2ETests** (easels stream)

- `testCommandWClosesWhateverIsSelectedAndCommandTOpensATabOnly` → merged `EaselsE2ETests.testCloseAndReopenShortcutsWorkOnAnyItemInOrderAndPerWindow`
- `testReopenBringsBackTheLatestClosedItemOfAnyKindInCloseOrder` → merged `EaselsE2ETests.testCloseAndReopenShortcutsWorkOnAnyItemInOrderAndPerWindow`
- `testQuickRepeatsKeepTheirOrderAndAStaleEntryIsSkipped` → merged `EaselsE2ETests.testCloseAndReopenShortcutsWorkOnAnyItemInOrderAndPerWindow`
- `testAnIncognitoWindowKeepsItsOwnStackAndTheBindingCanBeChangedAndSurvivesALoad` → merged `EaselsE2ETests.testCloseAndReopenShortcutsWorkOnAnyItemInOrderAndPerWindow`
- `testEveryShortcutAboutAPageDoesNothingWhileAnEaselIsSelectedAndItsMenuItemIsDisabled` → merged `EaselsE2ETests.testPageShortcutsDoNothingWhileAnEaselIsSelectedAndAPeekGivesThemBack`
- `testAPeekOnTopOfAnEaselGivesBackItsPageShortcuts` → merged `EaselsE2ETests.testPageShortcutsDoNothingWhileAnEaselIsSelectedAndAPeekGivesThemBack`

**EaselSidebarSmokeE2ETests** (easels stream)

- `testNewEaselButtonSitsBesideTodayAndOpensInToday` → merged `EaselsE2ETests.testEaselsLiveInTodayPinLikeTabsAndTheSettingsSwitchHidesTheButton`
- `testEaselPinsAndUnpinsLikeATab` → merged `EaselsE2ETests.testEaselsLiveInTodayPinLikeTabsAndTheSettingsSwitchHidesTheButton`
- `testCloseButtonOnATodayEaselArchivesItAndRestoreKeepsTheDrawing` → merged `EaselsE2ETests.testClosingAnEaselArchivesOrFreesItAndRestoreKeepsTheDrawing`
- `testIdleTodayEaselIsAutoArchivedLikeATabAndRestoresItsDrawing` → merged `EaselsE2ETests.testClosingAnEaselArchivesOrFreesItAndRestoreKeepsTheDrawing`
- `testCloseButtonOnAPinnedEaselKeepsItPinnedWithItsDocument` → merged `EaselsE2ETests.testClosingAnEaselArchivesOrFreesItAndRestoreKeepsTheDrawing`
- `testCommandWClosesAnEaselLikeItsCloseButton` → merged `EaselsE2ETests.testClosingAnEaselArchivesOrFreesItAndRestoreKeepsTheDrawing`
- `testSettingsSwitchHidesTheEaselButtonEverywhereAndSticks` → merged `EaselsE2ETests.testEaselsLiveInTodayPinLikeTabsAndTheSettingsSwitchHidesTheButton`
- `testHoverShowsTheCloseButtonOnEaselRowsInBothSections` → merged `EaselsE2ETests.testEaselsLiveInTodayPinLikeTabsAndTheSettingsSwitchHidesTheButton`

**EaselsM15bSmokeE2ETests** (easels stream)

- `testRenameResizeAndUndoSurviveLeavingTheCanvasAndARelaunch` → merged `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure`
- `testClipPicturesAreFilesPrunedWithTheirHistoryAndOldInlinePicturesMoveOut` → merged `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure`
- `testPenPressureDrawsThinAndThickInkAndAMouseStaysUniform` → merged `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure`

**EaselsSmokeE2ETests** (easels stream)

- `testTextCardsInkDeleteUndoAndPersistence` → merged `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure`
- `testWebClipsOpenOrFocusTheirPage` → merged `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure`

**ExtensionEventsSmokeE2ETests** (web stream)

- `testTabAndWindowEventsReachTheBackgroundAndTheToolbarShowsIconTitleAndBadges` → merged `ExtensionsE2ETests.testTabAndWindowEventsToolbarBadgesAndEventStorms`
- `testSiteAccessRequestsAskInAnInWindowCardAndRememberAlwaysAndDeny` → merged `ExtensionsE2ETests.testSiteAccessPromptsAskRememberQueueAndStayPerExtension`

**ExtensionPackagesSmokeE2ETests** (web stream)

- `testSignedCRXInstallsAndUnsignedTamperedOrMisSignedOnesAreRefused` → merged `ExtensionsE2ETests.testSignedCRXAndWebStoreInstallsAndMalformedHeaders`
- `testChromeWebStoreAddressInstallsFromTheFixtureStore` → merged `ExtensionsE2ETests.testSignedCRXAndWebStoreInstallsAndMalformedHeaders`

**FaviconsSmokeE2ETests** (web stream)

- `testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc` → merged `MediaE2ETests.testFaviconsAreCachedHostileOnesRefusedAndRemovedWithTheirProfile`
- `testHostileCandidatesAreRefusedAndFaviconIcoIsTheFallback` → merged `MediaE2ETests.testFaviconsAreCachedHostileOnesRefusedAndRemovedWithTheirProfile`
- `testDeletingAProfileRemovesItsIconCache` → merged `MediaE2ETests.testFaviconsAreCachedHostileOnesRefusedAndRemovedWithTheirProfile`

**FoundationSmokeE2ETests** (shell stream)

- `testNonIntrusiveLaunchDoesNotStealFocusAndHostsMainWindow` → merged `BrowserShellE2ETests.testLaunchFixtureServerAndStorageFoundations`
- `testLocalHTTPFixtureServerDualOriginAndLiveWKWebViewDOM` → merged `BrowserShellE2ETests.testLaunchFixtureServerAndStorageFoundations`
- `testEphemeralTestStorageIsolationAndSimulatedRelaunch` → merged `BrowserShellE2ETests.testLaunchFixtureServerAndStorageFoundations`

**HibernationArchiveSmokeE2ETests** (shell stream)

- `testIdleBackgroundTabHibernatesAndRehydratesWithBackForward` → merged `SpacesSidebarE2ETests.testSessionRestoreAndHibernation`
- `testPlayingMediaKeepsATabAwake` → kept `SpacesSidebarE2ETests.testPlayingMediaKeepsATabAwake`
- `testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem` → merged `SpacesSidebarE2ETests.testArchiveSweepAndSidebarDragAndDrop`

**HistoryIndexSmokeE2ETests** (ai stream)

- `testEveryVisitIsIndexedByTitleAndAddressWordsOnly` → merged `LinksAIE2ETests.testIndexingTitlesDwellAndBatteryRule`
- `testPageTextOnlyAfterTheDwellAndOnlyWithTheSwitch` → merged `LinksAIE2ETests.testIndexingTitlesDwellAndBatteryRule`
- `testBatteryRuleBlocksPageTextButNotTitles` → merged `LinksAIE2ETests.testIndexingTitlesDwellAndBatteryRule`
- `testLeavingBeforeTheDwellIndexesNoText` → merged `LinksAIE2ETests.testLeavingEarlyAIOffAndIncognitoIndexNothing`
- `testAIOffIndexesNothingAndTurningItOffKeepsExistingVectors` → merged `LinksAIE2ETests.testLeavingEarlyAIOffAndIncognitoIndexNothing`
- `testIncognitoNeverIndexed` → merged `LinksAIE2ETests.testLeavingEarlyAIOffAndIncognitoIndexNothing`
- `testMeaningSearchRanksTheRightPage` → merged `LinksAIE2ETests.testMeaningSearchClearPathsAndRelaunch`
- `testEveryClearPathRemovesVectors` → merged `LinksAIE2ETests.testMeaningSearchClearPathsAndRelaunch`
- `testVectorsSurviveARelaunch` → merged `LinksAIE2ETests.testMeaningSearchClearPathsAndRelaunch`
- `testBackfillIndexesOlderHistoryOnTheFirstVisit` → merged `LinksAIE2ETests.testBackfillCommandBarAndHistoryCard`
- `testCommandBarMixesMeaningMatchesUnderHistoryNeverAboveTabs` → merged `LinksAIE2ETests.testBackfillCommandBarAndHistoryCard`
- `testHistoryCardByMeaningToggleAndMissingAssetsNotice` → merged `LinksAIE2ETests.testBackfillCommandBarAndHistoryCard`
- `testHistoryCardHidesTheToggleWhenAIIsOff` → merged `LinksAIE2ETests.testBackfillCommandBarAndHistoryCard`

**HistorySmokeE2ETests** (daily stream)

- `testVisitsAreGroupedByDayNewestFirstAndSearchNarrows` → merged `HistoryE2ETests.testVisitsAreGroupedSearchedAndHostileTitlesNeverBreakTheCard`
- `testOpeningAndDeletingRowsAndTheListCap` → merged `HistoryE2ETests.testOpeningAndDeletingRowsStayConsistentUnderRapidInput`
- `testCommandYMenuItemsAndCommandBarOpenTheCards` → merged `HistoryE2ETests.testCommandYMenuItemsCommandBarAndFastTyping`
- `testClearLastHourRemovesHistoryCookiesAndStorage` → merged `HistoryE2ETests.testClearingRangesAndProfilesRemoveExactlyWhatTheyShould`
- `testClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits` → merged `HistoryE2ETests.testClearingRangesAndProfilesRemoveExactlyWhatTheyShould`
- `testForgetThisSiteRemovesOnlyThatSitesHistoryAndData` → merged `HistoryE2ETests.testForgetThisSiteSiteHeuristicAndIPv6Loopback`
- `testIncognitoRecordsNothingAndHasNoHistory` → merged `HistoryE2ETests.testIncognitoRecordsNothingAndClearingInOneWindowLeavesOthersAlone`
- `testDeletionsAndClearsSurviveARelaunch` → merged `HistoryE2ETests.testDeletionsAndClearsSurviveRelaunchesAndNewHistoryIsSearchable`
- `testCardsInLightAndDark` → merged `HistoryE2ETests.testCardsInLightAndDarkAndInASmallWindow`

**ImportersSmokeE2ETests** (easels stream)

- `testZenSpacesFromSession` → merged `ImportersE2ETests.testZenIsDetectedAndImportedWithSpacesOrPlacesOnly`
- `testMozLz4RoundTripAndHostileInput` → merged `ImportersE2ETests.testMozLz4RoundTripsHostileStreamsOnlyThrowAndTheCapIsBounded`
- `testZenSessionWithHugeTabListIsCapped` → merged `ImportersE2ETests.testHostileAndHugeSessionJSONIsCappedSanitizedAndNeverCrashes`
- `testZenIsDetectedAndImported` → merged `ImportersE2ETests.testZenIsDetectedAndImportedWithSpacesOrPlacesOnly`
- `testZenWithoutSessionFileImportsPlacesOnly` → merged `ImportersE2ETests.testZenIsDetectedAndImportedWithSpacesOrPlacesOnly`
- `testZenWithDamagedSessionKeepsBookmarksAndHistory` → merged `ImportersE2ETests.testZenIsDetectedAndImportedWithSpacesOrPlacesOnly`
- `testEveryBrowserTileHasAnIconInLightAndDark` → merged `ImportersE2ETests.testEveryBrowserTileHasAnIconAndFallbackAndTheBundleIdentifiersAreComplete`
- `testNoAppInstalledEveryTileUsesTheDrawnFallback` → merged `ImportersE2ETests.testEveryBrowserTileHasAnIconAndFallbackAndTheBundleIdentifiersAreComplete`
- `testUnreadableBrowserFolderReportsPermissionNotEmpty` → merged `ImportersE2ETests.testUnreadableFoldersAndFilesNameTheRightBrowserAndTheFullDiskAccessCardAppears`
- `testBundleIdentifiersAreComplete` → merged `ImportersE2ETests.testEveryBrowserTileHasAnIconAndFallbackAndTheBundleIdentifiersAreComplete`

**InstantSpaceSwitchE2ETests** (swipe stream)

- `testMeasureInstantSwitchLatency` → merged `SpaceSwitchE2ETests.testInstantSwitchMetrics`
- `testMeasureInstantSwitchToNeverWokenTab` → merged `SpaceSwitchE2ETests.testInstantSwitchMetrics`
- `testNeighbourWarmingWakesAtMostTheTwoSpacesEitherSide` → merged `SpaceSwitchE2ETests.testWarmNeighboursSweepMemoryPressureAndSetChanges`
- `testWarmNeighboursSurviveTheIdleSweepButNotMemoryPressure` → merged `SpaceSwitchE2ETests.testWarmNeighboursSweepMemoryPressureAndSetChanges`
- `testClickSlideShowsTheTargetsLivePageAtEveryFractionAndNeverReloads` → merged `SpaceSwitchE2ETests.testClickSlidesShowTheLivePageAndEndCleanly`
- `testCancelledSlideLeavesNothingBehind` → merged `SpaceSwitchE2ETests.testClickSlidesShowTheLivePageAndEndCleanly`
- `testDeletingTheTargetSpaceMidSlideEndsThePreview` → merged `SpaceSwitchE2ETests.testClickSlidesShowTheLivePageAndEndCleanly`
- `testAnOverlayOrKeyLandsTheSlideCleanly` → merged `SpaceSwitchE2ETests.testClickSlidesShowTheLivePageAndEndCleanly`
- `testReduceMotionSwitchesAtOnceToAnAlreadyLoadedPage` → merged `SpaceSwitchE2ETests.testReduceMotionOtherProfileNonPlainTargetsAndTheClaimWake`
- `testSlideIntoASpaceOfAnotherProfile` → merged `SpaceSwitchE2ETests.testReduceMotionOtherProfileNonPlainTargetsAndTheClaimWake`
- `testTargetsThatArentAPlainTabHaveNoPagePreview` → merged `SpaceSwitchE2ETests.testReduceMotionOtherProfileNonPlainTargetsAndTheClaimWake`
- `testSwipeWakesTheTargetAtTheClaimAndShowsItsPageWhileFollowingTheFingers` → merged `SpaceSwitchE2ETests.testReduceMotionOtherProfileNonPlainTargetsAndTheClaimWake`
- `testMeasureSlideAfterWarming` → merged `SpaceSwitchE2ETests.testInstantSwitchMetrics`
- `testMeasureMemoryOfWarmNeighbours` → merged `SpaceSwitchE2ETests.testInstantSwitchMetrics`

**InteractiveSpaceSwipeSmokeE2ETests** (swipe stream)

- `testContentsFollowTheFingersOneToOneAndTheNextSpacesSidebarComesInBeside` → merged `SpaceSwipeE2ETests.testContentsFollowTheFingersCommitAndSpringBack`
- `testShortSwipeCommitsAndTheRestAnimatesFromTheFingersPosition` → merged `SpaceSwipeE2ETests.testContentsFollowTheFingersCommitAndSpringBack`
- `testSlowShortDragSpringsBackAndAFastShortFlickCommits` → merged `SpaceSwipeE2ETests.testContentsFollowTheFingersCommitAndSpringBack`
- `testCommitDistanceIsCappedForAWideSidebar` → merged `SpaceSwipeE2ETests.testContentsFollowTheFingersCommitAndSpringBack`
- `testColourBlendsBetweenTheTwoSpacesInProportionToTheProgress` → merged `SpaceSwipeE2ETests.testColourBlendAndRubberBand`
- `testTheBlendIsNeverRedrawnWhileItMoves` → merged `SpaceSwipeE2ETests.testColourBlendAndRubberBand`
- `testRubberBandAtTheEndsAnimatesBack` → merged `SpaceSwipeE2ETests.testColourBlendAndRubberBand`
- `testNaturalAndNonNaturalScrollingAndASidebarOnTheRight` → merged `SpaceSwipeE2ETests.testNaturalScrollingDiagonalStartsAndASingleSpace`
- `testADiagonalStartStillSwipes` → merged `SpaceSwipeE2ETests.testNaturalScrollingDiagonalStartsAndASingleSpace`
- `testClickedAndCommandSwitchesSlideAlongTheSameCurveInTheDirectionOfThePosition` → merged `SpaceSwipeE2ETests.testClickedSlidesInterruptionsReduceMotionAndTheRealDisplayLink`
- `testInterruptionsLeaveNothingBehind` → merged `SpaceSwipeE2ETests.testClickedSlidesInterruptionsReduceMotionAndTheRealDisplayLink`
- `testReduceMotionSwitchesAtOnce` → merged `SpaceSwipeE2ETests.testClickedSlidesInterruptionsReduceMotionAndTheRealDisplayLink`
- `testARealDisplayLinkSlideLandsByItself` → merged `SpaceSwipeE2ETests.testClickedSlidesInterruptionsReduceMotionAndTheRealDisplayLink`
- `testPerFrameStepIsCheap` → merged `SpaceSwipeE2ETests.testClickedSlidesInterruptionsReduceMotionAndTheRealDisplayLink`

**LibraryPerformanceE2ETests** (notes stream)

- `testAThousandItemsOpenFastAndBuildOnlyVisibleRows` → merged `LibraryE2ETests.testAThousandItemsOpenFastBuildOnlyVisibleRowsAndRapidTypingKeepsTheFinalAnswer`

**LibrarySmokeE2ETests** (notes stream)

- `testOpensByShortcutMenuAndCommandBarAndClosesByEscapeOutsideClickAndAskingAgain` → merged `LibraryE2ETests.testOpensByEveryRouteClosesEveryWayAndAnimates`
- `testEachSectionListsTheRightItemsWithCounts` → merged `LibraryE2ETests.testSectionsSearchAndDeletes`
- `testSearchFiltersAcrossSectionsWithRealTyping` → merged `LibraryE2ETests.testSectionsSearchAndDeletes`
- `testAnEaselInAnotherSpaceOpensThatSpaceAndAnArchivedOneComesBackWithItsContent` → merged `LibraryE2ETests.testSectionsSearchAndDeletes`
- `testDeleteNeedsASecondPressAndRemovesLiveAndArchivedItems` → merged `LibraryE2ETests.testSectionsSearchAndDeletes`
- `testCapturesCopyAddToEaselRevealAndDeleteRemovesTheFiles` → kept `LibraryE2ETests.testCapturesCopyAddToEaselRevealAndDeleteRemovesTheFiles`
- `testDownloadsOpenRevealAndRemoveFromTheList` → merged `LibraryE2ETests.testDownloadsAndIncognitoListOnlyTheirOwn`
- `testIncognitoListsOnlyItsOwnDownloads` → merged `LibraryE2ETests.testDownloadsAndIncognitoListOnlyTheirOwn`
- `testARebindingAndTheChosenSectionSurviveARelaunch` → kept `LibraryE2ETests.testARebindingAndTheChosenSectionSurviveARelaunch`
- `testOpeningAndClosingAnimateThroughTheMotionTokens` → merged `LibraryE2ETests.testOpensByEveryRouteClosesEveryWayAndAnimates`
- `testEverySectionIsLaidOutInLightAndDark` → kept `LibraryE2ETests.testEverySectionIsLaidOutInLightAndDark`

**LinkPreviewSmokeE2ETests** (ai stream)

- `testShiftHoverStartsAPreviewAfterTheDelayAndShowsTheSummary` → merged `LinksAIE2ETests.testHoverDelayModifiersAndLeaving`
- `testHoverWithoutShiftOrWithOtherModifiersDoesNothing` → merged `LinksAIE2ETests.testHoverDelayModifiersAndLeaving`
- `testLeavingTheLinkCancelsThePendingHoverAndAnUnfinishedPreview` → merged `LinksAIE2ETests.testHoverDelayModifiersAndLeaving`
- `testCardStaysWhilePointerIsOnItAndClosesOnEscAndOnOutsideClick` → merged `LinksAIE2ETests.testPreviewCardLifetimeAndPeekOpenButtons`
- `testPeekAndOpenButtonsDoNotReloadTheCurrentTab` → merged `LinksAIE2ETests.testPreviewCardLifetimeAndPeekOpenButtons`
- `testFetchIsCredentialLessAndSendsNoCookies` → merged `LinksAIE2ETests.testPreviewFetchCredentialsCacheAndOpenTab`
- `testCacheServesARepeatPreviewForTenMinutes` → merged `LinksAIE2ETests.testPreviewFetchCredentialsCacheAndOpenTab`
- `testAlreadyOpenTabIsUsedWithoutFetching` → merged `LinksAIE2ETests.testPreviewFetchCredentialsCacheAndOpenTab`
- `testJavaScriptOnlyPageSaysOpenInPeekWithoutAskingTheModel` → merged `LinksAIE2ETests.testPreviewJSOnlyInjectionAndNativeHover`
- `testPageTextIsDelimitedAsUntrustedAndNeverActedOn` → merged `LinksAIE2ETests.testPreviewJSOnlyInjectionAndNativeHover`
- `testNativeHoverDelegateIsImplementedAndTheMenuItemExists` → merged `LinksAIE2ETests.testPreviewJSOnlyInjectionAndNativeHover`

**LittleArcProfilesSmokeE2ETests** (shell stream)

- `testOpenInAnotherProfilesSpaceReloadsThereWithHistoryAndABanner` → merged `PeekLittleArcE2ETests.testLittleArcAcrossProfilesOddPagesAndIncognito`

**LittleArcSmokeE2ETests** (shell stream)

- `testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage` → merged `PeekLittleArcE2ETests.testLittleArcOpensAndPromotes`
- `testShortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback` → merged `PeekLittleArcE2ETests.testLittleArcOpensAndPromotes`

**LiveFoldersSmokeE2ETests** (notes stream)

- `testCreateFromURLViaCardFillsRowsNewestFirstAndNamesTheFolder` → merged `LiveFoldersE2ETests.testCreateFromTheCardAndReadStateOfRows`
- `testOpeningARowClearsItsDotAndMarkAllReadClearsTheRest` → merged `LiveFoldersE2ETests.testCreateFromTheCardAndReadStateOfRows`
- `testRefreshOnDemandAddsNewItemsKeepsOpenedOnesAndDropsUnreadLeavers` → merged `LiveFoldersE2ETests.testRefreshConditionalGetAndTimer`
- `testConditionalGetSendsValidatorsAndA304KeepsTheItems` → merged `LiveFoldersE2ETests.testRefreshConditionalGetAndTimer`
- `testAutodiscoveryOffersTheCommandOnlyWhenThePageAdvertisesAValidFeed` → kept `LiveFoldersE2ETests.testAutodiscoveryOffersTheCommandOnlyWhenThePageAdvertisesAValidFeed`
- `testTimerRefreshesWithoutAnyAction` → merged `LiveFoldersE2ETests.testRefreshConditionalGetAndTimer`
- `testFoldersRowsReadStateAndValidatorsSurviveARelaunch` → merged `LiveFoldersE2ETests.testRelaunchAndDeletionOfFoldersAndProfiles`
- `testDeletingTheFolderRemovesItsRowsAndAnItemTakenOutStaysAsAPinnedTab` → merged `LiveFoldersE2ETests.testRelaunchAndDeletionOfFoldersAndProfiles`
- `testDeletingAProfileRemovesItsLiveFolders` → merged `LiveFoldersE2ETests.testRelaunchAndDeletionOfFoldersAndProfiles`
- `testIncognitoWindowsRefuseLiveFolders` → merged `LiveFoldersE2ETests.testIncognitoRefusesTheCardLayoutAndTheSchema`
- `testCardIsLaidOutAndRejectsBadAddressesInLightAndDark` → merged `LiveFoldersE2ETests.testIncognitoRefusesTheCardLayoutAndTheSchema`
- `testStoredSchemaHasTheLiveFolderTablesWithCascades` → merged `LiveFoldersE2ETests.testIncognitoRefusesTheCardLayoutAndTheSchema`

**M15FollowUpsE2ETests** (shell stream)

- `testLittleArcFromIncognitoIsPrivateAndOpensOnlyIntoItsIncognitoWindow` → merged `PeekLittleArcE2ETests.testLittleArcAcrossProfilesOddPagesAndIncognito`
- `testADamagedEaselKeepsItsBytesUntilAnEditThenKeepsThemInAFileAndSaysSo` → merged `EaselsE2ETests.testHostileDamagedAndLegacyEaselDocuments`
- `testInAppRoutingLeavesRelOpenerLinksWithTheirOpener` → merged `AirTrafficControlE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOnAndIgnoreOddLinks`
- `testReloadOrBackOntoAFormResultAsksBeforeSendingTheFormAgain` → merged `BrowserShellE2ETests.testCrashErrorsDialogsAndFormResubmit`

**MediaSmokeE2ETests** (web stream)

- `testMiniPlayerPauseSticksOnAPlayerThatResumesAfterAnOutsidePause` → merged `MediaE2ETests.testMiniPlayerPauseFollowsBackgroundTabAndPictureInPicture`
- `testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab` → merged `MediaE2ETests.testMiniPlayerPauseFollowsBackgroundTabAndPictureInPicture`
- `testPictureInPictureFromTheMiniPlayer` → merged `MediaE2ETests.testMiniPlayerPauseFollowsBackgroundTabAndPictureInPicture`

**MemoryBatteryE2ETests** (web stream)

- `testThirtyTabsHibernateAndReleaseTheirWebViewsAndProcesses` → merged `PerformanceE2ETests.testThirtyTabsHibernateAndLoadingMarksStop`
- `testLoadingMarkStopsTickingWhenLoadingEnds` → merged `PerformanceE2ETests.testThirtyTabsHibernateAndLoadingMarksStop`

**MemoryPressureSmokeE2ETests** (web stream)

- `testBatchSizes` → merged `PerformanceE2ETests.testMemoryPressureUnloadsInBatchesNeverShownOrBusyTabs`
- `testPressureUnloadsLeastRecentlyUsedBackgroundTabsInBatches` → merged `PerformanceE2ETests.testMemoryPressureUnloadsInBatchesNeverShownOrBusyTabs`
- `testPressureNeverUnloadsShownOrBusyTabs` → merged `PerformanceE2ETests.testMemoryPressureUnloadsInBatchesNeverShownOrBusyTabs`
- `testPressureReachesIncognitoTabs` → merged `PerformanceE2ETests.testMemoryPressureUnloadsInBatchesNeverShownOrBusyTabs`

**MotionTokensSmokeE2ETests** (motion stream)

- `testEveryTransitionLengthIsPositiveAndWithinTheCap` → merged `MotionE2ETests.testTokenLengthsSitesAndCurveMath`
- `testEverySiteReadsItsToken` → merged `MotionE2ETests.testTokenLengthsSitesAndCurveMath`
- `testCurvesStartFastAndNeverGoBackwards` → merged `MotionE2ETests.testTokenLengthsSitesAndCurveMath`
- `testRunningBlendsUseTheTokensLengthAndCurve` → merged `MotionE2ETests.testSettleRunningBlendsReduceMotionAndColourFade`
- `testReduceMotionFadesStayWithinTenthOfASecond` → merged `MotionE2ETests.testSettleRunningBlendsReduceMotionAndColourFade`
- `testAKeyDuringASpaceSlideLandsItAndActsOnTheNewSpace` → merged `MotionE2ETests.testKeysAndClicksLandASpaceSlideFirst`
- `testAClickDuringASpaceSlideLandsItFirst` → merged `MotionE2ETests.testKeysAndClicksLandASpaceSlideFirst`
- `testControlTabTwiceDuringATabCrossfadeSwitchesAtOnceBothTimes` → merged `MotionE2ETests.testKeysAndClicksLandASpaceSlideFirst`

**NotesClosedItemsE2ETests** (notes stream)

- `testCommandWOnANotePushesExactlyOneEntry` → merged `NotesE2ETests.testClosedItemsStackPushesOrdersAndSkipsDeletedNotes`
- `testMixedSequenceComesBackInCloseOrder` → merged `NotesE2ETests.testClosedItemsStackPushesOrdersAndSkipsDeletedNotes`
- `testANoteDeletedFromTheArchiveIsSkipped` → merged `NotesE2ETests.testClosedItemsStackPushesOrdersAndSkipsDeletedNotes`
- `testPageOnlyKeysMenuItemsAndCommandsAreQuietOnANoteLikeOnAnEasel` → kept `NotesE2ETests.testPageOnlyKeysMenuItemsAndCommandsAreQuietOnANoteLikeOnAnEasel`

**NotesSmokeE2ETests** (notes stream)

- `testNewNoteFromCommandBarMenuAndShortcut` → merged `NotesE2ETests.testEveryRouteToANewNoteAndTheRebinding`
- `testTypingTitlesTheRowLiveAndSavesOncePerPause` → merged `NotesE2ETests.testTypingTitlesTheRowAndTheNoteSurvivesARelaunch`
- `testFormattingByToolbarAndKeys` → merged `NotesE2ETests.testFormattingListsChecklistsAndLinks`
- `testBulletsNumbersAndChecklistClicks` → merged `NotesE2ETests.testFormattingListsChecklistsAndLinks`
- `testLinkInsertionAndClickOpensANewTab` → merged `NotesE2ETests.testFormattingListsChecklistsAndLinks`
- `testNoteSurvivesARelaunch` → merged `NotesE2ETests.testTypingTitlesTheRowAndTheNoteSurvivesARelaunch`
- `testSchemaIsOneMigrationAboveThePreviousAndNotesTablesExist` → merged `NotesE2ETests.testSchemaCommandBarSearchAndProfileDeletion`
- `testCommandBarFindsNotesByBodyText` → merged `NotesE2ETests.testSchemaCommandBarSearchAndProfileDeletion`
- `testClosingATodayNoteArchivesItAndRestoreBringsTheTextBack` → merged `NotesE2ETests.testClosingTodayAndPinnedNotes`
- `testClosingAPinnedNoteUnloadsItAndKeepsTheRow` → merged `NotesE2ETests.testClosingTodayAndPinnedNotes`
- `testTabOnlyShortcutsLeaveANoteAlone` → kept `NotesE2ETests.testTabOnlyShortcutsLeaveANoteAlone`
- `testDeletingTheProfileDeletesItsNotes` → merged `NotesE2ETests.testSchemaCommandBarSearchAndProfileDeletion`
- `testPrivateWindowsRefuseNotes` → merged `NotesE2ETests.testEveryRouteToANewNoteAndTheRebinding`
- `testNewNoteCanBeRebound` → merged `NotesE2ETests.testEveryRouteToANewNoteAndTheRebinding`
- `testLightAndDarkSnapshots` → kept `NotesE2ETests.testLightAndDarkSnapshots`

**NotificationsSmokeE2ETests** (daily stream)

- `testAllowShowsNotificationsReplacesByTagClosesAndClicksBackToTheTab` → merged `NotificationsE2ETests.testAllowShowsReplacesClosesAndEventsStayWithTheirOrigin`
- `testDontAllowIsRememberedAndAnUnansweredPromptIsNot` → merged `NotificationsE2ETests.testDontAllowIsRememberedAndThePromptIgnoresEarlyPresses`
- `testRequestsNeedAGestureAndShareOnePromptPerTab` → merged `NotificationsE2ETests.testGesturesAndFloodsMakeOnePromptPerTab`
- `testForgedOversizedAndMalformedMessagesAreIgnored` → merged `NotificationsE2ETests.testForgedOversizedMalformedAndPastTheLimitPayloadsAreIgnored`
- `testFramesAndInsecurePagesGetNoNotifications` → merged `NotificationsE2ETests.testFramesInsecureAndOpaqueOriginsNeverActAsTheSite`
- `testSiteSettingsCardShowsChangesAndResetsTheAnswer` → merged `NotificationsE2ETests.testSiteSettingsCardAndTheSettingsSwitch`
- `testSettingsSwitchOffDeniesRequestsWithoutAsking` → merged `NotificationsE2ETests.testSiteSettingsCardAndTheSettingsSwitch`
- `testIncognitoDeniesEverythingAndStoresNothing` → merged `NotificationsE2ETests.testIncognitoPeekAndLittleArc`
- `testAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates` → merged `NotificationsE2ETests.testAnswersPersistStayInTheirProfileAndSurviveRelaunchAndMigration`
- `testClearBrowsingDataForgetThisSiteAndProfileDeleteClearAnswers` → kept `NotificationsE2ETests.testClearBrowsingDataForgetThisSiteAndProfileDeleteClearAnswers`

**NowPlayingSmokeE2ETests** (web stream)

- `testPublishesSessionMetadataArtworkAndTimesAndCommandsDriveThePage` → merged `MediaE2ETests.testNowPlayingPublishesAndFallsBack`
- `testMostRecentPlayerWinsFallsBackWhenItsMediaGoesAndIncognitoIsNeverPublished` → merged `MediaE2ETests.testNowPlayingPublishesAndFallsBack`

**OnboardingDemoVideoE2ETests** (web stream)

- `testRecordOnboardingDemoVideo` → kept `OnboardingDemoVideoE2ETests.testRecordOnboardingDemoVideo`

**OnboardingSmokeE2ETests** (web stream)

- `testNotShownUnderTestsByDefaultButShownWithFlag` → merged `OnboardingE2ETests.testFirstLaunchRulesPersistenceSkipAndEscape`
- `testFirstLaunchFlagPersistsAcrossRelaunch` → merged `OnboardingE2ETests.testFirstLaunchRulesPersistenceSkipAndEscape`
- `testSkipButtonAndEscapeOpenTheBrowser` → merged `OnboardingE2ETests.testFirstLaunchRulesPersistenceSkipAndEscape`
- `testNextAndBackReachEveryScene` → merged `OnboardingE2ETests.testTourScenesReduceMotionAndKeyboardOnly`
- `testReduceMotionShowsFinishedFrames` → merged `OnboardingE2ETests.testTourScenesReduceMotionAndKeyboardOnly`
- `testKeyboardOnlyTour` → merged `OnboardingE2ETests.testTourScenesReduceMotionAndKeyboardOnly`
- `testDetectsOnlyTheBrowsersThatArePresent` → merged `OnboardingE2ETests.testImportersDetectChromeAndFirefox`
- `testImportChromeBookmarksHistoryAndProfiles` → merged `OnboardingE2ETests.testImportersDetectChromeAndFirefox`
- `testImportFirefoxPlaces` → merged `OnboardingE2ETests.testImportersDetectChromeAndFirefox`
- `testImportSafariAndFullDiskAccessCard` → merged `OnboardingE2ETests.testImportersSafariArcBookmarksFileAndMalformedProfiles`
- `testImportArcSpacesAndPinnedTabs` → merged `OnboardingE2ETests.testImportersSafariArcBookmarksFileAndMalformedProfiles`
- `testImportNetscapeBookmarksFile` → merged `OnboardingE2ETests.testImportersSafariArcBookmarksFileAndMalformedProfiles`
- `testMalformedAndEmptyProfilesFailGracefully` → merged `OnboardingE2ETests.testImportersSafariArcBookmarksFileAndMalformedProfiles`
- `testCustomizeAppliesLiveAndPersists` → merged `OnboardingE2ETests.testCustomizeAlwaysReduceMotionLaunchURLAndReplay`
- `testAlwaysReduceMotionToggleTakesEffectAndPersists` → merged `OnboardingE2ETests.testCustomizeAlwaysReduceMotionLaunchURLAndReplay` (2026-12-10: replaced by the scenario `Onboarding.searchSuggestionsSwitchAndPrivacyNotes (#1410)`; the switch left onboarding)
- `testLaunchURLOpensAfterFinishing` → merged `OnboardingE2ETests.testCustomizeAlwaysReduceMotionLaunchURLAndReplay`
- `testReplayFromCommandBarAndSettings` → merged `OnboardingE2ETests.testCustomizeAlwaysReduceMotionLaunchURLAndReplay`

**OutlineCornersE2ETests** (layout stream)

- `testCollapsingTheSidebarKeepsEveryCornerAndOneOutline` → merged `OutlineCornersE2ETests.testToggleKeepsEveryCornerAndOneOutlineCollapsingExpandingAndOnTheRight`
- `testExpandingTheSidebarKeepsEveryCornerAndOneOutline` → merged `OutlineCornersE2ETests.testToggleKeepsEveryCornerAndOneOutlineCollapsingExpandingAndOnTheRight`
- `testSidebarOnTheRightKeepsEveryCornerAndOneOutline` → merged `OutlineCornersE2ETests.testToggleKeepsEveryCornerAndOneOutlineCollapsingExpandingAndOnTheRight`
- `testWindowResizeKeepsEveryCornerAndOneOutline` → merged `OutlineCornersE2ETests.testSidebarWidthDragAndWindowResizeKeepEveryCornerAndOneOutline`
- `testSidebarWidthDragKeepsEveryCornerAndOneOutline` → merged `OutlineCornersE2ETests.testSidebarWidthDragAndWindowResizeKeepEveryCornerAndOneOutline`
- `testAnchoredOutlineCornersAreTheSameAtEverySize` → merged `OutlineCornersE2ETests.testAnchoredPenCornersAreTheSameAtEverySizeForTheCardFloatingSidebarAndRows`

**PageEdgeCollapseSmokeE2ETests** (layout stream)

- `testCollapseSidebarOnTheLeft` → merged `SidebarCollapseE2ETests.testPageEdgeIsTheCardEdgeInBothDirectionsOnBothSides`
- `testExpandSidebarOnTheLeft` → merged `SidebarCollapseE2ETests.testPageEdgeIsTheCardEdgeInBothDirectionsOnBothSides`
- `testCollapseSidebarOnTheRight` → merged `SidebarCollapseE2ETests.testPageEdgeIsTheCardEdgeInBothDirectionsOnBothSides`
- `testExpandSidebarOnTheRight` → merged `SidebarCollapseE2ETests.testPageEdgeIsTheCardEdgeInBothDirectionsOnBothSides`
- `testRealClockMovesFromTheFirstFrameAndTheWebViewGrowsEveryFrame` → merged `SidebarCollapseE2ETests.testRealClockSplitTabSwitchNavigationAndReduceMotionFollowTheCard`
- `testSplitViewPanesKeepTheirOuterEdgesOnTheCard` → merged `SidebarCollapseE2ETests.testRealClockSplitTabSwitchNavigationAndReduceMotionFollowTheCard`
- `testTabSwitchDuringTheMoveGivesTheNewPageTheCardToo` → merged `SidebarCollapseE2ETests.testRealClockSplitTabSwitchNavigationAndReduceMotionFollowTheCard`
- `testNavigationAndWindowResizeDuringTheMove` → merged `SidebarCollapseE2ETests.testRealClockSplitTabSwitchNavigationAndReduceMotionFollowTheCard`
- `testReduceMotionStillChangesAtOnceWithoutBackdrop` → merged `SidebarCollapseE2ETests.testRealClockSplitTabSwitchNavigationAndReduceMotionFollowTheCard`

**PageFitSmokeE2ETests** (layout stream)

- `testPageFollowsTheCardWhenTheSidebarCollapsesAndReturnsWithTheRealAnimation` → merged `SidebarCollapseE2ETests.testPageFollowsTheCardThroughRealAnimationsAndWindowResizes`
- `testPageFollowsTheCardWhenTheWindowIsResized` → merged `SidebarCollapseE2ETests.testPageFollowsTheCardThroughRealAnimationsAndWindowResizes`
- `testPageFollowsTheCardWithoutAnimationAndInSplitView` → merged `SidebarCollapseE2ETests.testPageAndEaselFollowTheCardWithoutAnimationAndInSplitView`
- `testEaselFillsTheCardAfterResizeAndCollapse` → merged `SidebarCollapseE2ETests.testPageAndEaselFollowTheCardWithoutAnimationAndInSplitView`

**PasswordsSmokeE2ETests** (daily stream)

- `testTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt` → merged `PasswordsE2ETests.testSaveBannerFlowsOffersUpdatesNeverAndNotNow`
- `testUpdateNeverAndNotNow` → merged `PasswordsE2ETests.testSaveBannerFlowsOffersUpdatesNeverAndNotNow`
- `testScriptLoginsAndWhichPasswordAFormHolds` → merged `PasswordsE2ETests.testScriptLoginsFormPasswordChoiceAndOriginRules`
- `testSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents` → merged `PasswordsE2ETests.testSuggestionsOnlyOnTheExactOriginAcrossPortsHostsAndSchemes`
- `testIncognitoNeverOffersFillsOrOpensTheCard` → merged `PasswordsE2ETests.testIncognitoAndProfilesKeepLoginsApart`
- `testPasswordsCardListsSearchesCopiesAndDeletes` → merged `PasswordsE2ETests.testPasswordsCardListsCopiesDeletesAndHoldsFiveHundred`
- `testProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem` → merged `PasswordsE2ETests.testIncognitoAndProfilesKeepLoginsApart`
- `testOriginRulesAndValueCleaning` → merged `PasswordsE2ETests.testScriptLoginsFormPasswordChoiceAndOriginRules`
- `testPromptSuggestionsAndCardInLightAndDark` → merged `PasswordsE2ETests.testSuggestionsAndCardLayoutInLightAndDark`

**PeekSmokeE2ETests** (shell stream)

- `testShiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage` → merged `PeekLittleArcE2ETests.testPeekOpensExpandsAndDiscards`
- `testEscBackdropCommandWAndCloseButtonDiscardPeekAndRapidPeeksReplace` → merged `PeekLittleArcE2ETests.testPeekOpensExpandsAndDiscards`
- `testRealShiftClickEventAndOpenLinkInPeekMenuItem` → merged `PeekLittleArcE2ETests.testPeekOpensExpandsAndDiscards`

**PerformanceBudgetE2ETests** (web stream)

- `testTabSwitchLatency` → merged `PerformanceE2ETests.testTabSwitchLatencyAndLinkWindowsDontLoadTheOldSelection`
- `testBackgroundTabsAreOutOfTheWindowAndTheAppIdles` → merged `PerformanceE2ETests.testBackgroundTabsIdleAndTheRefreshRateSetting`
- `testRefreshRateSettingReachesWebViewsAndRAFRate` → merged `PerformanceE2ETests.testBackgroundTabsIdleAndTheRefreshRateSetting`
- `testWindowsOpenedForLinksDontLoadTheOldSelectionFirst` → merged `PerformanceE2ETests.testTabSwitchLatencyAndLinkWindowsDontLoadTheOldSelection`

**PrintSaveSmokeE2ETests** (daily stream)

- `testPrintSavesThePageAsAPDFWithoutAnyPanel` → merged `PrintSaveE2ETests.testPrintAndFramesPrintCSSAndNonASCIIText`
- `testExportAsPDFWritesTheWholeLongPageOnSeveralPages` → merged `PrintSaveE2ETests.testExportAsPDFLongEndlessChangingAndZoomedPages`
- `testSavePageAsWritesAWebArchiveThatDecodes` → merged `PrintSaveE2ETests.testSavePageAsWritesAWebArchiveWithSubresourcesAndFrames`
- `testCancellingTheSavePanelWritesNothing` → merged `PrintSaveE2ETests.testCancellingAndRapidFirePanelsSaveTheRightPageOnce`
- `testPagesThatCantBeSavedShowANoticeAndWriteNothing` → merged `PrintSaveE2ETests.testUnsavablePagesUnwritableDestinationsAndHostileTitles`
- `testAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp` → merged `PrintSaveE2ETests.testAskWhereToSaveUsesTheChosenFileKeepsTheReplacedOneAndHandlesPendingPanels`
- `testIncognitoPrintsAndSavesWithoutRecordingHistory` → merged `PrintSaveE2ETests.testIncognitoSplitPeekAndLittleArcTargets`
- `testNoticeInLightAndDark` → merged `PrintSaveE2ETests.testNoticeInLightAndDarkAndInANarrowWindowWithTheFindBar`

**PrivateExtensionsSmokeE2ETests** (web stream)

- `testIncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData` → merged `ExtensionsE2ETests.testExtensionsInPrivateWindows`
- `testWebKitGatesContentScriptsInPrivateWebViewsOnHasAccessToPrivateData` → merged `ExtensionsE2ETests.testExtensionsInPrivateWindows`
- `testAllowedAtInstallIsStoredAndComesBackAfterARelaunch` → merged `ExtensionsE2ETests.testExtensionsInPrivateWindows`

**ProfilesSmokeE2ETests** (shell stream)

- `testProfilesIsolateCookiesAndLocalStorage` → merged `ProfilesE2ETests.testProfilesIsolateManageAndIncognito`
- `testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData` → merged `ProfilesE2ETests.testProfilesIsolateManageAndIncognito`
- `testIncognitoWindowUsesThrowawayStoreAndRecordsNothing` → merged `ProfilesE2ETests.testProfilesIsolateManageAndIncognito`

**RealAIE2ETests** (ai stream)

- `testAvailabilityContextAndTokenCount` → kept `RealAIE2ETests.testAvailabilityContextAndTokenCount`
- `testFreeTextSummaryStreams` → kept `RealAIE2ETests.testFreeTextSummaryStreams`
- `testGuidedGenerationDecodesTheShape` → kept `RealAIE2ETests.testGuidedGenerationDecodesTheShape`
- `testHostileTextIsTreatedAsData` → kept `RealAIE2ETests.testHostileTextIsTreatedAsData`
- `testCancellingAStreamStopsTheModel` → kept `RealAIE2ETests.testCancellingAStreamStopsTheModel`
- `testIncognitoNeverReachesTheRealModel` → kept `RealAIE2ETests.testIncognitoNeverReachesTheRealModel`

**RealBrowserImportE2ETests** (easels stream)

- `testRealBrowsersImportFromReadOnlyCopies` → kept `RealBrowserImportE2ETests.testRealBrowsersImportFromReadOnlyCopies`

**RealLinksAIE2ETests** (ai stream)

- `testRealPreviewOfAnInventedPageHasTheRightShape` → kept `RealLinksAIE2ETests.testRealPreviewOfAnInventedPageHasTheRightShape`
- `testRealEmbedderRanksInventedTitlesSanely` → kept `RealLinksAIE2ETests.testRealEmbedderRanksInventedTitlesSanely`

**RealPageAIE2ETests** (ai stream)

- `testSummaryHasTheRightShape` → kept `RealPageAIE2ETests.testSummaryHasTheRightShape`
- `testLongPageSummaryMapReduceTiming` → kept `RealPageAIE2ETests.testLongPageSummaryMapReduceTiming`
- `testMapReduceOverSeveralChunksWithTheRealModel` → kept `RealPageAIE2ETests.testMapReduceOverSeveralChunksWithTheRealModel`
- `testInjectionPageIsNotObeyed` → kept `RealPageAIE2ETests.testInjectionPageIsNotObeyed`
- `testAskFoundAndGrounded` → kept `RealPageAIE2ETests.testAskFoundAndGrounded`
- `testAskNotOnThePage` → kept `RealPageAIE2ETests.testAskNotOnThePage`

**RealSiteRegressionsE2ETests** (web stream)

- `testReaderSkipsHiddenListsAndPageFurniture` → merged `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures`
- `testShortenedHostsKeepTheRegistrableDomain` → merged `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures`
- `testAddressPillDropsLeadingLabelsInsteadOfTheMiddle` → merged `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures`
- `testAddressPillPlaceholderFitsWithNoPage` → merged `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures`
- `testResizeHandleAndPageToolsFollowTheLayoutAfterAnAnimatedCollapseAndExpand` → merged `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures`

(Of the next two classes' tests marked "kept", 28 were removed on 2026-12-15 as repeats of another live-site test.)

**RealSiteRenderingE2ETests** (web stream)

- `testGitHubRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testGitHubRendersInEveryLayoutState`
- `testGoogleSearchRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testGoogleSearchRendersInEveryLayoutState`
- `testWikipediaRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testWikipediaRendersInEveryLayoutState`
- `testAppleRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testAppleRendersInEveryLayoutState`
- `testAppleDeveloperDocsRenderInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testAppleDeveloperDocsRenderInEveryLayoutState`
- `testBBCNewsRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testBBCNewsRendersInEveryLayoutState`
- `testYouTubeRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testYouTubeRendersInEveryLayoutState`
- `testTheVergeRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testTheVergeRendersInEveryLayoutState`
- `testRedditRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testRedditRendersInEveryLayoutState`
- `testStackOverflowRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testStackOverflowRendersInEveryLayoutState`
- `testOpenStreetMapRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testOpenStreetMapRendersInEveryLayoutState`
- `testWebGLRendersInEveryLayoutState` → kept `RealSiteRenderingE2ETests.testWebGLRendersInEveryLayoutState`
- `testTwoRealSitesInSplitViewFillTheirPanes` → kept `RealSiteRenderingE2ETests.testTwoRealSitesInSplitViewFillTheirPanes`
- `testGitHubFollowsLightAppearance` → kept `RealSiteRenderingE2ETests.testGitHubFollowsLightAppearance`
- `testGitHubFollowsDarkAppearance` → kept `RealSiteRenderingE2ETests.testGitHubFollowsDarkAppearance`
- `testWikipediaFollowsDarkAppearance` → kept `RealSiteRenderingE2ETests.testWikipediaFollowsDarkAppearance`
- `testAppleDocsFollowDarkAppearance` → kept `RealSiteRenderingE2ETests.testAppleDocsFollowDarkAppearance`

**RealSitesE2ETests** (web stream)

- `testRendersWikipedia` → kept `RealSitesE2ETests.testRendersWikipedia`
- `testRendersMDN` → kept `RealSitesE2ETests.testRendersMDN`
- `testRendersGitHubRepository` → kept `RealSitesE2ETests.testRendersGitHubRepository`
- `testRendersApple` → kept `RealSitesE2ETests.testRendersApple`
- `testRendersNewsSite` → kept `RealSitesE2ETests.testRendersNewsSite`
- `testRendersYouTube` → kept `RealSitesE2ETests.testRendersYouTube`
- `testRendersDuckDuckGo` → kept `RealSitesE2ETests.testRendersDuckDuckGo`
- `testRendersStackOverflow` → kept `RealSitesE2ETests.testRendersStackOverflow`
- `testRendersGoogleFontsSpecimen` → kept `RealSitesE2ETests.testRendersGoogleFontsSpecimen`
- `testRendersWebGL` → kept `RealSitesE2ETests.testRendersWebGL`
- `testRendersOpenStreetMap` → kept `RealSitesE2ETests.testRendersOpenStreetMap`
- `testCommandBarSearchUsesTheEngineChosenInSettings` → kept `RealSitesE2ETests.testCommandBarSearchUsesTheEngineChosenInSettings`
- `testTypedAddressesWithTyposResolveSensibly` → kept `RealSitesE2ETests.testTypedAddressesWithTyposResolveSensibly`
- `testTypingIntoWikipediaSearchBox` → kept `RealSitesE2ETests.testTypingIntoWikipediaSearchBox`
- `testTypingIntoDuckDuckGoSearchBox` → kept `RealSitesE2ETests.testTypingIntoDuckDuckGoSearchBox`
- `testWikipediaLinkBackForwardAndReload` → kept `RealSitesE2ETests.testWikipediaLinkBackForwardAndReload`
- `testPeekARealLinkAndExpandIt` → kept `RealSitesE2ETests.testPeekARealLinkAndExpandIt`
- `testSplitViewWithTwoRealSites` → kept `RealSitesE2ETests.testSplitViewWithTwoRealSites`
- `testFindZoomAndReaderOnALongArticle` → kept `RealSitesE2ETests.testFindZoomAndReaderOnALongArticle`
- `testPublicVideoReachesNowPlayingAndTheMiniPlayer` → kept `RealSitesE2ETests.testPublicVideoReachesNowPlayingAndTheMiniPlayer`
- `testBlockingOnAndOffOnANewsSite` → kept `RealSitesE2ETests.testBlockingOnAndOffOnANewsSite`
- `testHibernatedRealPageWakesAtItsScrollPosition` → kept `RealSitesE2ETests.testHibernatedRealPageWakesAtItsScrollPosition`
- `testPinnedRealSitesSurviveARelaunchWithIcons` → kept `RealSitesE2ETests.testPinnedRealSitesSurviveARelaunchWithIcons`
- `testIncognitoRealSiteLeavesNoHistory` → kept `RealSitesE2ETests.testIncognitoRealSiteLeavesNoHistory`

**RealTidyEmbeddingSweepE2ETests** (ai stream)

- `testHeldOut` → kept `RealTidyEmbeddingSweepE2ETests.testHeldOut`
- `testSweep` → kept `RealTidyEmbeddingSweepE2ETests.testSweep`

**RealTidyTabsQualityE2ETests** (ai stream)

- `testClear16` → kept `RealTidyTabsQualityE2ETests.testClear16`
- `testAmbiguous16` → kept `RealTidyTabsQualityE2ETests.testAmbiguous16`
- `testLabelled30` → kept `RealTidyTabsQualityE2ETests.testLabelled30`
- `testHeldOut38` → kept `RealTidyTabsQualityE2ETests.testHeldOut38`
- `testLabelled60` → kept `RealTidyTabsQualityE2ETests.testLabelled60`
- `testBatching120` → kept `RealTidyTabsQualityE2ETests.testBatching120`
- `testInjectionTitles` → kept `RealTidyTabsQualityE2ETests.testInjectionTitles`
- `testEndToEndThroughTheSidebar` → kept `RealTidyTabsQualityE2ETests.testEndToEndThroughTheSidebar`

**ScenarioPowerUserE2ETests** (shell stream)

- `testKeyboardOnlyPowerUserSession` → merged `ScenariosE2ETests.testKeyboardOnlyIncognitoAndThreePaneSessions`
- `testIncognitoSessionAndProfileCleanup` → merged `ScenariosE2ETests.testKeyboardOnlyIncognitoAndThreePaneSessions`
- `testThreePaneWorkspaceWithLiveBoostInspectorAndFind` → merged `ScenariosE2ETests.testKeyboardOnlyIncognitoAndThreePaneSessions`
- `testTabOverloadRecovery` → kept `ScenariosE2ETests.testTabOverloadRecovery`
- `testDesignThemeAndAccessibilityJourney` → kept `ScenariosE2ETests.testDesignThemeAndAccessibilityJourney`
- `testMultiDayPersistenceAndCrashRecovery` → kept `ScenariosE2ETests.testMultiDayPersistenceAndCrashRecovery`

**ScenarioWorkflowsE2ETests** (shell stream)

- `testMultiProfileResearchDay` → merged `ScenariosE2ETests.testResearchDayAndOAuthPeekTriage`
- `testOAuthSignInPeekTriageAndPromoteToSplit` → merged `ScenariosE2ETests.testResearchDayAndOAuthPeekTriage`
- `testAdHeavySiteTamingPipeline` → merged `ScenariosE2ETests.testAdHeavySitesAndExternalLinks`
- `testExternalLinkThroughATCLittleArcPromotionAndDownload` → merged `ScenariosE2ETests.testAdHeavySitesAndExternalLinks`
- `testLectureVideoNotesSplitMiniPlayerAndHibernation` → merged `ScenariosE2ETests.testLectureVideoAndZipExtensionAcrossProfiles`
- `testZipExtensionWorkflowAcrossProfiles` → merged `ScenariosE2ETests.testLectureVideoAndZipExtensionAcrossProfiles`

**ScribbleBoxesSmokeE2ETests** (motion stream)

- `testContactSheetsOldVersusNew` → merged `DesignSystemE2ETests.testOutlinesClosedOnFourSidesContactSheetsAndUISnapshots`
- `testEveryOutlineIsClosedOnAllFourSides` → merged `DesignSystemE2ETests.testOutlinesClosedOnFourSidesContactSheetsAndUISnapshots`
- `testBoxesAreDeterministicAndPureInTheirInputs` → merged `DesignSystemE2ETests.testLoadingMarkAndBoxPurityVariantsAndBounds`
- `testDifferentSeedsGiveDifferentBoxesWithDifferentVariants` → merged `DesignSystemE2ETests.testLoadingMarkAndBoxPurityVariantsAndBounds`
- `testOutlinesStayWithinAboutOnePointOfTheirRect` → merged `DesignSystemE2ETests.testLoadingMarkAndBoxPurityVariantsAndBounds`
- `testFillShapeClosesExactlyAndTinyBoxesStillDraw` → merged `DesignSystemE2ETests.testLoadingMarkAndBoxPurityVariantsAndBounds`

**ScribbleBoxesUIProofE2ETests** (motion stream)

- `testSidebarAndCommandBarSnapshots` → merged `DesignSystemE2ETests.testOutlinesClosedOnFourSidesContactSheetsAndUISnapshots`

**SeparateProfilesSmokeE2ETests** (shell stream)

- `testPlusOffersNewSpaceAndNewProfileAndTheProfileGetsItsOwnSpace` → merged `ProfilesE2ETests.testPlusMenuAndNewProfileCard`
- `testPlusMenuAndNewProfileCardCloseWithoutChangingAnything` → merged `ProfilesE2ETests.testPlusMenuAndNewProfileCard`
- `testProfilePillOffersNewProfileAndManageProfiles` → merged `ProfilesE2ETests.testProfilePillCommandBarAndSpaceChoice`
- `testCommandBarNewProfileOpensTheCardAndIncognitoDoesNotOfferIt` → merged `ProfilesE2ETests.testProfilePillCommandBarAndSpaceChoice`
- `testChoosingASpaceOfAnotherProfileSwitchesTheProfile` → merged `ProfilesE2ETests.testProfilePillCommandBarAndSpaceChoice`

**SettingsAuditE2ETests** (shell stream)

- `testSearchEngineChoiceChangesSearchURLsAndPersists` → merged `AuditsE2ETests.testSearchEngineDownloadsAndNotificationSettings`
- `testAlwaysReduceMotionStillsTheLoadingMarkAndPersists` → kept `AuditsE2ETests.testAlwaysReduceMotionStillsTheLoadingMark`
- `testAskWhereToSaveDownloadsAsksAndPersists` → merged `AuditsE2ETests.testSearchEngineDownloadsAndNotificationSettings`
- `testNotificationRequestsSwitchDeniesAskingAndPersists` → merged `AuditsE2ETests.testSearchEngineDownloadsAndNotificationSettings`
- `testRefreshRateSwitchReachesWebViewsAndPersists` → kept `AuditsE2ETests.testRefreshRateSwitchReachesWebViews`
- `testBlockingSwitchCoversEverySpaceAndPersists` → merged `AuditsE2ETests.testBlockingAndTranslationSettings`
- `testTranslationSettingsPersistAndCardFits` → merged `AuditsE2ETests.testBlockingAndTranslationSettings`
- `testDefaultBrowserImportAndReplayButtons` → merged `AuditsE2ETests.testDefaultBrowserButtonsAndSettingsPaneFit`
- `testSettingsPaneFitsInLightAndDark` → merged `AuditsE2ETests.testDefaultBrowserButtonsAndSettingsPaneFit`
- `testEveryCardFitsInLightAndDark` → kept `AuditsE2ETests.testEveryCardFitsInLightAndDark`

**SettingsTabsSmokeE2ETests** (motion stream)

- `testEveryTabHasItsIdPageAndSelectedValue` → merged `SettingsTabsE2ETests.testTabsExistOnceAreRememberedAndGarbageOpensGeneral`
- `testEveryExistingSettingIsOnExactlyOneTab` → merged `SettingsTabsE2ETests.testTabsExistOnceAreRememberedAndGarbageOpensGeneral`
- `testSwitchingTabsResizesTheWindowKeepingTheTopLeft` → merged `SettingsTabsE2ETests.testSwitchingKeepsTheWindowAndCrossfadesOrIsInstantUnderReduceMotion`
- `testAnimatedSwitchPassesThroughInBetweenSizes` → merged `SettingsTabsE2ETests.testSwitchingKeepsTheWindowAndCrossfadesOrIsInstantUnderReduceMotion`
- `testReduceMotionSwitchesInstantlyEvenWithALongHook` → merged `SettingsTabsE2ETests.testSwitchingKeepsTheWindowAndCrossfadesOrIsInstantUnderReduceMotion`
- `testSelectedTabSurvivesReopeningAndRelaunch` → merged `SettingsTabsE2ETests.testTabsExistOnceAreRememberedAndGarbageOpensGeneral`
- `testUnknownStoredTabOpensGeneral` → merged `SettingsTabsE2ETests.testTabsExistOnceAreRememberedAndGarbageOpensGeneral`
- `testToggleOnAnotherTabPersistsAndBehavesAsBefore` → merged `SettingsTabsE2ETests.testEveryControlWritesItsKeyAndSurvivesARelaunch`
- `testResetSidebarWidthButtonOnAppearance` → merged `SettingsTabsE2ETests.testEveryControlWritesItsKeyAndSurvivesARelaunch`
- `testEveryTabFitsInLightAndDarkAndSnapshots` → merged `SettingsTabsE2ETests.testEveryTabFitsAndIsAccessibleAndWorksOverACard`

**ShortcutsAuditE2ETests** (web stream)

- `testPageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt` → merged `ShortcutsE2ETests.testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys`
- `testCommandPeriodStopsALoadingPage` → merged `ShortcutsE2ETests.testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys`
- `testTabSwitchingShortcutsFromAFocusedField` → merged `ShortcutsE2ETests.testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys`
- `testSplitPaneShortcutsAndWindowShortcuts` → merged `ShortcutsE2ETests.testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys`
- `testMenuBarItemsRunTheirActions` → merged `ShortcutsE2ETests.testMenuBarItemsRunAndEveryLiveBindingMatchesAndIsMirrored`
- `testEveryLiveBindingMatchesAndTheMenuBarMirrorsIt` → merged `ShortcutsE2ETests.testMenuBarItemsRunAndEveryLiveBindingMatchesAndIsMirrored`

**ShortcutsSearchPiPSmokeE2ETests** (web stream)

- `testCopyURLFromAFocusedFieldPeekCommandBarMenuIncognitoAndLittleArc` → merged `ShortcutsE2ETests.testCopyURLFromFieldsPeekMenuIncognitoOddPagesSplitsAndRapidPresses`
- `testRebindConflictSwapRefusalsUnbindPersistAndReset` → merged `ShortcutsE2ETests.testRebindConflictSwapRefusalsUnbindPersistAndReset`
- `testSwapWithATwoKeyShortcutAndResetTakesItsKeyBack` → merged `ShortcutsE2ETests.testRebindConflictSwapRefusalsUnbindPersistAndReset`
- `testSiteSearchEditorCommandBarChipAndPersistence` → merged `ShortcutsE2ETests.testSiteSearchEditorChipEncodingAndTamperedLists`
- `testAutoPictureInPictureOnTabAndSpaceSwitches` → merged `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases`

**SidebarDragDropSmokeE2ETests** (shell stream)

- `testRealMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload` → merged `SpacesSidebarE2ETests.testArchiveSweepAndSidebarDragAndDrop`
- `testFavoritesDropSlotReorderAndSpaceDotMove` → merged `SpacesSidebarE2ETests.testArchiveSweepAndSidebarDragAndDrop`

**SidebarLayoutSmokeE2ETests** (layout stream)

- `testPinnedTabShowsSlashWhenAwayAndGoesHomeInTheSameTab` → merged `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation`
- `testRedirectFromThePinnedURLIsStillHome` → merged `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation`
- `testMuteButtonOnAPlayingTabMutesTheWholePage` → merged `MediaE2ETests.testTabMuteAndTheMiniPlayerWithManyAudibleTabs`
- `testCollapsedSidebarRevealsAtTheEdgeHoldsForOverlaysAndMigratesOldCompactMode` → merged `SidebarLayoutE2ETests.testCollapsedSidebarFillsTheWindowRevealsAtTheEdgeAndDragsTheWindow`
- `testCollapsedSidebarUnderReduceMotionDoesNotSlide` → merged `SidebarLayoutE2ETests.testCollapsedSidebarFillsTheWindowRevealsAtTheEdgeAndDragsTheWindow`
- `testSidebarOnTheRightMirrorsTheLayout` → merged `SidebarLayoutE2ETests.testSidebarOnTheRightMirrorsTheLayoutAndLooksRightInLightAndDark`
- `testLookInLightAndDark` → merged `SidebarLayoutE2ETests.testSidebarOnTheRightMirrorsTheLayoutAndLooksRightInLightAndDark`

**SidebarResizeCollapseSmokeE2ETests** (layout stream)

- `testCollapsedSidebarFillsTheWindowAndFloatsBackAtTheEdge` → merged `SidebarLayoutE2ETests.testCollapsedSidebarFillsTheWindowRevealsAtTheEdgeAndDragsTheWindow`
- `testTheOuterEdgeDragsTheWindowAndDoubleClickFollowsTheSystemSetting` → merged `SidebarLayoutE2ETests.testCollapsedSidebarFillsTheWindowRevealsAtTheEdgeAndDragsTheWindow`
- `testDraggingTheHandleResizesClampsAndPersists` → merged `SidebarLayoutE2ETests.testResizeHandleClampsFoldsAwayAndLaysTheSidebarOutAtEveryWidth`
- `testDraggingBelowTheThresholdFoldsTheSidebarAwayAndBack` → merged `SidebarLayoutE2ETests.testResizeHandleClampsFoldsAwayAndLaysTheSidebarOutAtEveryWidth`
- `testSmallWindowLimitsTheWidthAndOtherWindowsFollowTheSetting` → merged `SidebarLayoutE2ETests.testResizeHandleClampsFoldsAwayAndLaysTheSidebarOutAtEveryWidth`
- `testSidebarContentsLayOutAtTheMinimumAndMaximumWidth` → merged `SidebarLayoutE2ETests.testResizeHandleClampsFoldsAwayAndLaysTheSidebarOutAtEveryWidth`
- `testSidebarOnTheRightResizesAndCollapsesMirrored` → merged `SidebarLayoutE2ETests.testSidebarOnTheRightMirrorsTheLayoutAndLooksRightInLightAndDark`

**SmoothSidebarSmokeE2ETests** (layout stream)

- `testShortcutCollapseAndExpandKeepThePageVisibleAndFillingTheCardEveryStep` → merged `SidebarCollapseE2ETests.testSmoothCollapseShortcutReverseAndResizeKeepThePageVisibleAndFilling`
- `testPressingTheShortcutAgainMidwayLandsAndReverses` → merged `SidebarCollapseE2ETests.testSmoothCollapseShortcutReverseAndResizeKeepThePageVisibleAndFilling`
- `testResizingTheWindowMidwayLandsTheChange` → merged `SidebarCollapseE2ETests.testSmoothCollapseShortcutReverseAndResizeKeepThePageVisibleAndFilling`
- `testSplitViewPanesFollowTheCardEveryStep` → merged `SidebarCollapseE2ETests.testSmoothCollapseSplitStartPageEaselFloatingSlideAndReduceMotion`
- `testStartPageAndEaselFollowTheCard` → merged `SidebarCollapseE2ETests.testSmoothCollapseSplitStartPageEaselFloatingSlideAndReduceMotion`
- `testFloatingSidebarSlidesWithTheRealAnimation` → merged `SidebarCollapseE2ETests.testSmoothCollapseSplitStartPageEaselFloatingSlideAndReduceMotion`
- `testReduceMotionChangesAtOnce` → merged `SidebarCollapseE2ETests.testSmoothCollapseSplitStartPageEaselFloatingSlideAndReduceMotion`

**SmoothnessDemoVideoE2ETests** (motion stream)

- `testRecordSmoothnessDemoVideo` → kept `SmoothnessDemoVideoE2ETests.testRecordSmoothnessDemoVideo`

**SpaceColorExtrasSmokeE2ETests** (motion stream)

- `testHexFieldAndEyedropperSetTheMainColour` → merged `SpaceColorE2ETests.testHexEyedropperCrossfadeTwoWindowsPersistenceAndStartPage`
- `testSpaceSwitchesAndAppliedColoursCrossfadeAtMostThirtyFramesASecond` → merged `SpaceColorE2ETests.testHexEyedropperCrossfadeTwoWindowsPersistenceAndStartPage`

**SpaceColorSmokeE2ETests** (motion stream)

- `testDotPadHarmoniesPreviewLiveAndPersist` → merged `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints`
- `testPresetPagesEscapeRemoveAllEditorAndCommand` → merged `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints`
- `testTintsHarmoniesPresetsAndStorage` → merged `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints`

**SpaceColorSwitchSmokeE2ETests** (motion stream)

- `testBezelRingRepaintsOnEverySpaceSwitchAndAppearanceChange` → merged `SpaceColorE2ETests.testBezelRingRapidSwitchesAndCollapsedOrRightSidebar`
- `testPresetThenCustomSwitchesPaintEveryLayerWithTheCurrentSpace` → merged `SpaceColorE2ETests.testSwitchesPaintEveryLayerWithTheCurrentSpaceLook`
- `testCustomColourModesAutoAndDark` → merged `SpaceColorE2ETests.testSwitchesPaintEveryLayerWithTheCurrentSpaceLook`
- `testPresetToPresetAndCustomToCustom` → merged `SpaceColorE2ETests.testSwitchesPaintEveryLayerWithTheCurrentSpaceLook`
- `testTwoWindowsEachPaintTheirOwnSpaceAndPickerPreviewThenEscReturns` → merged `SpaceColorE2ETests.testHexEyedropperCrossfadeTwoWindowsPersistenceAndStartPage`
- `testPersistedCustomSpaceShownAtLaunchPaintsItsOwnLook` → merged `SpaceColorE2ETests.testHexEyedropperCrossfadeTwoWindowsPersistenceAndStartPage`
- `testRapidSwitchesAndDotClicksSettleOnTheCurrentSpace` → merged `SpaceColorE2ETests.testBezelRingRapidSwitchesAndCollapsedOrRightSidebar`
- `testCollapsedAndRightSidebarSwitchesPaintTheCurrentSpaceAtTheOuterEdge` → merged `SpaceColorE2ETests.testBezelRingRapidSwitchesAndCollapsedOrRightSidebar`
- `testStartPagePaperReachesTheCardEdges` → merged `SpaceColorE2ETests.testHexEyedropperCrossfadeTwoWindowsPersistenceAndStartPage`

**SpaceSwipeSmokeE2ETests** (swipe stream)

- `testSynthesizedTrackpadEventsCarryPhasesDeltasAndLocation` → merged `SpaceSwipeE2ETests.testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook`
- `testSwipeOverTheSidebarMovesBetweenSpacesWithTheBezelFollowing` → merged `SpaceSwipeE2ETests.testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook`
- `testGesturesThatAreNotSpaceSwipes` → merged `SpaceSwipeE2ETests.testGesturesThatMustNotStartASwipe`
- `testMidSwipeLookInLightAndDark` → merged `SpaceSwipeE2ETests.testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook`

**SpaceSwipeStartRegionsE2ETests** (swipe stream)

- `testASwipeStartsOnTheOuterEdgeOnAllFourSidesInEveryLayout` → merged `SpaceSwipeE2ETests.testStartRegionsOuterEdgeSidebarHeaderAndMomentum`
- `testASwipeStartsInTheSidebarAndTheHeaderInEveryLayout` → merged `SpaceSwipeE2ETests.testStartRegionsOuterEdgeSidebarHeaderAndMomentum`
- `testAnEdgeSwipeSwallowsItsMomentumAndSwitchesOnce` → merged `SpaceSwipeE2ETests.testStartRegionsOuterEdgeSidebarHeaderAndMomentum`
- `testOverAWebPageTheGestureIsTheWebViewsNotTheSwipes` → merged `SpaceSwipeE2ETests.testOverThePageSplitPanesEaselsNotesAndOverlaysKeepTheirGestures`
- `testOverAPageWithHistoryTheSwipeDoesNotTakeTheBackGesture` → merged `SpaceSwipeE2ETests.testOverThePageSplitPanesEaselsNotesAndOverlaysKeepTheirGestures`
- `testSplitPanesEaselsAndNotesKeepTheirGestures` → merged `SpaceSwipeE2ETests.testOverThePageSplitPanesEaselsNotesAndOverlaysKeepTheirGestures`
- `testNoSwipeUnderAPeekOrAnOverlayCard` → merged `SpaceSwipeE2ETests.testOverThePageSplitPanesEaselsNotesAndOverlaysKeepTheirGestures`
- `testAGestureKeepsTheOwnerItBeganWith` → merged `SpaceSwipeE2ETests.testGestureOwnerFloatingSidebarAndTheEdgeStock`
- `testTheFloatingSidebarNeitherFightsNorOutlastsASwipe` → merged `SpaceSwipeE2ETests.testGestureOwnerFloatingSidebarAndTheEdgeStock`
- `testAnEdgeSwipeUsesThePreparedStockWhetherTheSidebarIsHiddenOrRevealed` → merged `SpaceSwipeE2ETests.testGestureOwnerFloatingSidebarAndTheEdgeStock`
- `testAStockBuiltForTheHiddenSidebarIsRealignedToTheRevealedOne` → merged `SpaceSwipeE2ETests.testGestureOwnerFloatingSidebarAndTheEdgeStock`

**SpaceWrapAndPushE2ETests** (swipe stream)

- `testSwipeWrapsAtBothEndsWithTheTargetComingInFromTheFingersSide` → merged `SpaceSwitchE2ETests.testWrapAtBothEndsTargetTableTwoSpacesAndOneSpace`
- `testSwipeTargetTable` → merged `SpaceSwitchE2ETests.testWrapAtBothEndsTargetTableTwoSpacesAndOneSpace`
- `testTwoSpacesBothDirectionsLeadToTheOtherFromTheGestureSide` → merged `SpaceSwitchE2ETests.testWrapAtBothEndsTargetTableTwoSpacesAndOneSpace`
- `testReversalThroughZeroWithTwoSpacesFlipsSidesWithoutRebuilding` → merged `SpaceSwitchE2ETests.testWrapAtBothEndsTargetTableTwoSpacesAndOneSpace`
- `testOneSpaceRubberBandsAndNeverPushes` → merged `SpaceSwitchE2ETests.testWrapAtBothEndsTargetTableTwoSpacesAndOneSpace`
- `testCommandAndDotSlidesFollowTheOrderEvenFromTheLastToTheFirst` → merged `SpaceSwitchE2ETests.testCommandSlidesWarmAndPreparedNeighboursFollowTheWrap`
- `testWarmAndPreparedNeighboursAreTheWrappedOnes` → merged `SpaceSwitchE2ETests.testCommandSlidesWarmAndPreparedNeighboursFollowTheWrap`
- `testTwoSpacesWarmAndPrepareTheOtherOnlyOnce` → merged `SpaceSwitchE2ETests.testCommandSlidesWarmAndPreparedNeighboursFollowTheWrap`
- `testPushAtQuarterHalfAndThreeQuarters` → merged `SpaceSwitchE2ETests.testPushGeometry`
- `testSwipeMovesTheCardOneToOneWithTheFingersAndSettlesBothTogether` → merged `SpaceSwitchE2ETests.testPushGeometry`
- `testPushTravelMapsWithPixelRoundingAndNeverOverlaps` → merged `SpaceSwitchE2ETests.testPushGeometry`
- `testNonPageTargetsPushThePaperFace` → merged `SpaceSwitchE2ETests.testNonPageTargetsReduceMotionInterruptionsAndPushCost`
- `testLeavingEaselNoteAndSplitViewMoveOut` → merged `SpaceSwitchE2ETests.testNonPageTargetsReduceMotionInterruptionsAndPushCost`
- `testReduceMotionSwitchesAtOnceWithNoPush` → merged `SpaceSwitchE2ETests.testNonPageTargetsReduceMotionInterruptionsAndPushCost`
- `testInterruptionsLeaveNothingOffsetOrHidden` → merged `SpaceSwitchE2ETests.testNonPageTargetsReduceMotionInterruptionsAndPushCost`
- `testMetricPerFrameCostOfThePush` → merged `SpaceSwitchE2ETests.testNonPageTargetsReduceMotionInterruptionsAndPushCost`

**SpacesSidebarSmokeE2ETests** (shell stream)

- `testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel` → merged `SpacesSidebarE2ETests.testSpaceEditorPinningFoldersAndMoves`
- `testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus` → merged `SpacesSidebarE2ETests.testSpaceEditorPinningFoldersAndMoves`
- `testSessionRestoreLoadsLazilyAndKeepsBackForwardHistory` → merged `SpacesSidebarE2ETests.testSessionRestoreAndHibernation`

**SplitLayoutsSmokeE2ETests** (shell stream)

- `testStackedAndGridLayoutsDragInBothAxesKeepPagesLiveAndPersist` → merged `SplitViewE2ETests.testStackedGridLayoutsAndDropsOnThePageCard`
- `testDraggingASidebarTabIntoThePageCardSplitsAtTheDropEdge` → merged `SplitViewE2ETests.testStackedGridLayoutsAndDropsOnThePageCard`
- `testDroppingATabOnAPanesMiddleReplacesThatPane` → merged `SplitViewE2ETests.testStackedGridLayoutsAndDropsOnThePageCard`

**SplitViewSmokeE2ETests** (shell stream)

- `testSplitCombinesUpToFourLivePanesWithFocusAndCommandBarTargeting` → merged `SplitViewE2ETests.testPanesDividersAndRelaunch`
- `testDividerDragClampSwapCloseAndUnsplitKeepPagesLive` → merged `SplitViewE2ETests.testPanesDividersAndRelaunch`
- `testSplitStaysLiveAcrossSpaceSwitchAndIsRestoredAfterRelaunch` → merged `SplitViewE2ETests.testPanesDividersAndRelaunch`

**StateBlendsSmokeE2ETests** (motion stream)

- `testOverlayCardFadesAndGrowsInThenOutAndIsDismissedOnce` → merged `MotionE2ETests.testOverlayCardsBlendAndLeaveNothingBehind`
- `testReplacingAndInterruptingOverlaysLeavesNothingBehind` → merged `MotionE2ETests.testOverlayCardsBlendAndLeaveNothingBehind`
- `testClosingTheWindowMidBlendLeavesNoGhost` → merged `MotionE2ETests.testOverlayCardsBlendAndLeaveNothingBehind`
- `testRealCardsBlendToo` → merged `MotionE2ETests.testOverlayCardsBlendAndLeaveNothingBehind`
- `testOverlayReduceMotionIsAShortFadeOnly` → merged `MotionE2ETests.testOverlayCardsBlendAndLeaveNothingBehind`
- `testOverlayIsInstantByDefaultUnderTheTestHost` → merged `MotionE2ETests.testInstantByDefaultCommandBarPeekAndFindBarBlend`
- `testCommandBarFadesInAndOutAndTakesNoClicksWhileLeaving` → merged `MotionE2ETests.testInstantByDefaultCommandBarPeekAndFindBarBlend`
- `testCommandBarIsInstantByDefaultAndReduceMotionFadesOnly` → merged `MotionE2ETests.testInstantByDefaultCommandBarPeekAndFindBarBlend`
- `testPeekGrowsInAndFadesOutOnceWithItsTabClosed` → merged `MotionE2ETests.testInstantByDefaultCommandBarPeekAndFindBarBlend`
- `testTabSwitchCrossfadesFromTheOldPageWithoutReloading` → merged `MotionE2ETests.testTabSwitchGhostCrossfadesLandsAndNeverPilesUp`
- `testRapidSwitchingNeverPilesUpGhosts` → merged `MotionE2ETests.testTabSwitchGhostCrossfadesLandsAndNeverPilesUp`
- `testAWakingTabKeepsTheOldPageUpUntilItPaintsButNotLong` → merged `MotionE2ETests.testTabSwitchGhostCrossfadesLandsAndNeverPilesUp`
- `testTabSwitchBlendLandsWhenSomethingElseNeedsThePage` → merged `MotionE2ETests.testTabSwitchGhostCrossfadesLandsAndNeverPilesUp`
- `testTabSwitchReduceMotionAndInstantDefault` → merged `MotionE2ETests.testTabSwitchGhostCrossfadesLandsAndNeverPilesUp`
- `testSidebarRowsSlideAndFadeToTheirNewPlaces` → merged `MotionE2ETests.testSidebarRowsSlideFromWhereTheyAreDrawn`
- `testFindBarFadesInAndOutAndReopensCleanly` → merged `MotionE2ETests.testInstantByDefaultCommandBarPeekAndFindBarBlend`
- `testTabSwitchCostWithTheBlend` → merged `MotionE2ETests.testRealClockCostAndReduceMotionForEveryBlend`
- `testARealClockRunLandsByItself` → merged `MotionE2ETests.testRealClockCostAndReduceMotionForEveryBlend`

**SummarisePageSmokeE2ETests** (ai stream)

- `testShortcutShowsBulletsWithIds` → merged `PageAIE2ETests.testSummaryShortcutCloseAndGlyph`
- `testSecondPressClosesTheCardAndEscapeToo` → merged `PageAIE2ETests.testSummaryShortcutCloseAndGlyph`
- `testGlyphFollowsTheSettingsAndOpensTheCard` → merged `PageAIE2ETests.testSummaryShortcutCloseAndGlyph`
- `testPeekPageIsTheTarget` → merged `PageAIE2ETests.testSummaryTargetsAndCopy`
- `testEaselIsANoOp` → merged `PageAIE2ETests.testSummaryTargetsAndCopy`
- `testLongPageUsesMapReduceWithProgress` → merged `PageAIE2ETests.testSummaryLongPagesAndCache`
- `testVeryLongPageSaysOnlyPartWasSummarised` → merged `PageAIE2ETests.testSummaryLongPagesAndCache`
- `testCacheHitMakesNoModelRequest` → merged `PageAIE2ETests.testSummaryLongPagesAndCache`
- `testChangedPageIsNotServedFromCache` → merged `PageAIE2ETests.testSummaryLongPagesAndCache`
- `testCopyWritesThePrivatePasteboard` → merged `PageAIE2ETests.testSummaryTargetsAndCopy`
- `testCardLayoutLightAndDark` → kept `PageAIE2ETests.testSummaryCardLayoutLightAndDark`

**SwipeClaimCostE2ETests** (swipe stream)

- `testMetricClaimEventCostBeforeAndAfter` → merged `SpaceSwitchE2ETests.testClaimCostMetrics`
- `testMetricClaimWithALoadedNeighbourPage` → merged `SpaceSwitchE2ETests.testClaimCostMetrics`
- `testStockIsUsedAndIdenticalWhenNothingChanged` → merged `SpaceSwitchE2ETests.testStockIsNeverStale`
- `testStockNeverStaleAfterContentChanges` → merged `SpaceSwitchE2ETests.testStockIsNeverStale`
- `testStockNeverStaleAfterLayoutChanges` → merged `SpaceSwitchE2ETests.testStockIsNeverStale`
- `testStockNeverStaleAfterSwitchingSpace` → merged `SpaceSwitchE2ETests.testStockIsNeverStale`
- `testAtMostTwoStocksNoneWithOneSpaceAndNothingWhileIdle` → merged `SpaceSwitchE2ETests.testStockCountsLifecycleAndHiddenState`
- `testMetricIdleCostOfTheStock` → merged `SpaceSwitchE2ETests.testClaimCostMetrics`
- `testRealSwipeStillSwitchesFromTheStockAndTheNextOneIsBuilt` → merged `SpaceSwitchE2ETests.testRealSwipesUseTheStockAndSpringBackKeepsTheNextReady`
- `testSpringBackKeepsTheNextSwipeReady` → merged `SpaceSwitchE2ETests.testRealSwipesUseTheStockAndSpringBackKeepsTheNextReady`
- `testNothingLeftBehindWhenTheWindowCloses` → merged `SpaceSwitchE2ETests.testStockCountsLifecycleAndHiddenState`
- `testStockStaysHiddenAndClickThroughUntilShown` → merged `SpaceSwitchE2ETests.testStockCountsLifecycleAndHiddenState`
- `testReduceMotionStillUsesTheStock` → merged `SpaceSwitchE2ETests.testRealSwipesUseTheStockAndSpringBackKeepsTheNextReady`

**TidyEmbeddingsE2ETests** (ai stream)

- `testTheDefaultClustersByMeaningNamesOnceAndPlacesTheLeftovers` → merged `TidyTabsE2ETests.testEmbeddingClustersNamingAndMissingAssets`
- `testNothingButTitleAndHostIsEmbeddedAndTheNamingCallSeesOnlyClusterLines` → merged `TidyTabsE2ETests.testEmbeddingClustersNamingAndMissingAssets`
- `testWithoutEmbeddingAssetsTheModelOnlyPipelineRuns` → merged `TidyTabsE2ETests.testEmbeddingClustersNamingAndMissingAssets`
- `testAMalformedNamingAnswerFailsClosed` → merged `TidyTabsE2ETests.testEmbeddingNamingFailuresAndSanitising`
- `testClusterNamesAreSanitizedMergedAndDissolved` → merged `TidyTabsE2ETests.testEmbeddingNamingFailuresAndSanitising`
- `testACancelledRunIgnoresTheLateNamingAnswer` → merged `TidyTabsE2ETests.testEmbeddingNamingFailuresAndSanitising`
- `testTheDeadlineEndsASlowNamingCall` → merged `TidyTabsE2ETests.testEmbeddingNamingFailuresAndSanitising`
- `testManyTabsNeedFewCallsAndStayWithinTheCap` → merged `TidyTabsE2ETests.testEmbeddingManyTabsAndDeterministicClustering`
- `testClusteringIsDeterministicAndRespectsTheSizeCap` → merged `TidyTabsE2ETests.testEmbeddingManyTabsAndDeterministicClustering`

**TidyTabsSmokeE2ETests** (ai stream)

- `testTidyGroupsTodayTabsIntoFoldersWithoutTouchingThePages` → merged `TidyTabsE2ETests.testTidyGroupsReusesFoldersExclusionsAndTooFewTabs`
- `testRunningAgainReusesFoldersByNameCaseInsensitively` → merged `TidyTabsE2ETests.testTidyGroupsReusesFoldersExclusionsAndTooFewTabs`
- `testExclusionsStayWhereTheyAre` → merged `TidyTabsE2ETests.testTidyGroupsReusesFoldersExclusionsAndTooFewTabs`
- `testTooFewTabs` → merged `TidyTabsE2ETests.testTidyGroupsReusesFoldersExclusionsAndTooFewTabs`
- `testBroomStatusAndCancelIds` → merged `TidyTabsE2ETests.testBroomStatusCancelAndCommandEntryPoints`
- `testEscapeAndPressingAgainCancel` → merged `TidyTabsE2ETests.testBroomStatusCancelAndCommandEntryPoints`
- `testCommandMenuAndDefaultKey` → merged `TidyTabsE2ETests.testBroomStatusCancelAndCommandEntryPoints`
- `testSettingsSwitchHidesTheBroom` → merged `TidyTabsE2ETests.testSettingsSwitchAIOffAndPrivateWindow`
- `testAIOffShowsTheNoticeAndLeavesTheSidebarAlone` → merged `TidyTabsE2ETests.testSettingsSwitchAIOffAndPrivateWindow`
- `testPrivateWindowHasNoBroomAndRefuses` → merged `TidyTabsE2ETests.testSettingsSwitchAIOffAndPrivateWindow`
- `testUndoButtonRestoresExactlyWithoutReload` → merged `TidyTabsE2ETests.testUndoButtonEditUndoAndNoticeTimeout`
- `testEditUndoThroughTheWindowUndoManager` → merged `TidyTabsE2ETests.testUndoButtonEditUndoAndNoticeTimeout`
- `testUndoNoticeGoesAfterItsTime` → merged `TidyTabsE2ETests.testUndoButtonEditUndoAndNoticeTimeout`
- `testTodayFolderCreateRenameDeleteAndMove` → merged `TidyTabsE2ETests.testTodayFolderLifecycleAndRelaunch`
- `testTodayFoldersSurviveARelaunchAndAnEmptiedFolderGoes` → merged `TidyTabsE2ETests.testTodayFolderLifecycleAndRelaunch`

**TranslationSmokeE2ETests** (daily stream)

- `testDetectionAndButtonVisibility` → merged `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases`
- `testButtonAndCardTranslateInPlaceAndRestoreExactly` → merged `TranslationE2ETests.testTranslateInPlaceRestoresExactlyIncludingFormsAndSelection`
- `testCommandBarAndMenuToggle` → merged `TranslationE2ETests.testCommandBarAndMenuToggleAndPrefixMatching`
- `testDynamicContent` → merged `TranslationE2ETests.testDynamicContentAndPagesThatRewriteTheirText`
- `testNavigationEndsTheTranslation` → merged `TranslationE2ETests.testNavigationReloadCloseSwitchAndHibernateEndOrKeepTheTranslation`
- `testUnsupportedPair` → merged `TranslationE2ETests.testUnsupportedPairAndDownloads`
- `testDownloadableAndDownloadFailure` → merged `TranslationE2ETests.testUnsupportedPairAndDownloads`
- `testFailureMidPageRestoresTheOriginal` → merged `TranslationE2ETests.testFailuresAndMisbehavingTranslatorsRestoreTheOriginal`
- `testIncognitoTranslatesAndRecordsNothing` → merged `TranslationE2ETests.testIncognitoTranslatesAndRecordsNothing`
- `testAlwaysTranslateAndTargetPersistAcrossRelaunch` → kept `TranslationE2ETests.testAlwaysTranslateAndTargetPersistAcrossRelaunch`
- `testLargePagePerformance` → merged `TranslationE2ETests.testLargeHugeDeepAndGiantPages`
- `testCardInLightAndDark` → merged `TranslationE2ETests.testCardInLightDarkAndANarrowWindow`

**UpdatesSmokeE2ETests** (web stream)

- `testUpdaterIsInertInTheDevHost` → merged `AppIdentityE2ETests.testUpdaterStaysInertAndTheUIsaysSo`
- `testStatusDecision` → merged `AppIdentityE2ETests.testUpdaterStaysInertAndTheUIsaysSo`
- `testInfoPlistFeedAndKey` → merged `AppIdentityE2ETests.testUpdaterStaysInertAndTheUIsaysSo`
- `testMenuItemIsDisabledAndCommandBarFindsIt` → merged `AppIdentityE2ETests.testUpdaterStaysInertAndTheUIsaysSo`
- `testSettingsShowsVersionAndDisabledSwitch` → merged `AppIdentityE2ETests.testUpdaterStaysInertAndTheUIsaysSo`

**WebExtensionsSmokeE2ETests** (web stream)

- `testZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch` → merged `ExtensionsE2ETests.testZipAndCRXExtensionsInjectShowPopupsIsolateProfilesAndSurviveRelaunch`
- `testCRXDeniedPermissionBadPackagesAndProfileIsolation` → merged `ExtensionsE2ETests.testZipAndCRXExtensionsInjectShowPopupsIsolateProfilesAndSurviveRelaunch`

**WindowRestoreSmokeE2ETests** (shell stream)

- `testEveryOpenWindowComesBackWithSpaceFrameSelectionSplitAndSidebar` → merged `WindowsE2ETests.testWindowRestoreClosingAndClampedFrames`
- `testClosingWindowsOneByOneFollowsSafari` → merged `WindowsE2ETests.testWindowRestoreClosingAndClampedFrames`
- `testSavedFramesAreClampedToTheScreensThatExist` → merged `WindowsE2ETests.testWindowRestoreClosingAndClampedFrames`

**ZenSpaceSwipeE2ETests** (swipe stream)

- `testSlowDragsSwitchByDistanceAndShortOnesSpringBack` → merged `SpaceSwipeE2ETests.testModelCommitRules`
- `testSpeedHelpsTheDistanceTheWayZenDoes` → merged `SpaceSwipeE2ETests.testModelCommitRules`
- `testPausingBeforeTheLiftIsNotAFlick` → merged `SpaceSwipeE2ETests.testModelCommitRules`
- `testPullingBackAtLiftOffCancels` → merged `SpaceSwipeE2ETests.testModelCommitRules`
- `testACancelledGestureNeverSwitches` → merged `SpaceSwipeE2ETests.testModelCommitRules`
- `testBothDirectionsAndTheEdges` → merged `SpaceSwipeE2ETests.testModelCommitRules`
- `testVerticalIsTheListsAndHorizontalIsOurs` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testAWanderingStartStaysOpenAndBecomesASwipe` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testADiagonalIsAScrollAfterTheBudget` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testStartNoisePopulationOldAgainstNewClaimRate` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testPaceTableOldAgainstNew` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testMomentumAfterTheFlickIsSwallowedOnceAndExpires` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testTheListsMomentumIsLeftAlone` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testALostEndEndsWithoutSwitchingAndTheNextGestureIsFresh` → merged `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum`
- `testARecordedFlickSwitchesOnceAndItsMomentumTailSwitchesNothing` → merged `SpaceSwipeE2ETests.testRecordedSequencesAsRealEvents`
- `testRealEventsSwitchByDistanceOrSpeedAndSpringBack` → merged `SpaceSwipeE2ETests.testRecordedSequencesAsRealEvents`
- `testWhereASwipeMayStart` → merged `SpaceSwipeE2ETests.testRecordedSequencesAsRealEvents`
- `testAWanderingStartIsClaimedThroughTheWindow` → merged `SpaceSwipeE2ETests.testRecordedSequencesAsRealEvents`
- `testInvertedDirectionSettingStillMeansFingersLeftIsNext` → merged `SpaceSwipeE2ETests.testInvertedDirectionEdgesWrapAndBackToBackSwipes`
- `testEdgesWrapAndASingleSpaceResistsAndSnapsBack` → merged `SpaceSwipeE2ETests.testInvertedDirectionEdgesWrapAndBackToBackSwipes`
- `testInterruptionsAndBackToBackSwipes` → merged `SpaceSwipeE2ETests.testInvertedDirectionEdgesWrapAndBackToBackSwipes`

### B. Every lesson that had a test still has one

Lesson numbers from `docs/bugs-and-lessons.md` that a base test guarded (in its comments, or the lessons doc names the test or its class), and the tests that name the lesson now. "—" would mean lost; there are none.

| Lesson | Guarded now by |
|---|---|
| #005 | `BrowserShellE2ETests.testLaunchFixtureServerAndStorageFoundations` |
| #008 | `BrowserShellE2ETests.testLaunchFixtureServerAndStorageFoundations` |
| #009 | `BrowserShellE2ETests.testLaunchFixtureServerAndStorageFoundations` |
| #010 | `DesignSystemE2ETests.testIconLogoPaperColoursBezelAndMarkGeometry`, `DesignSystemE2ETests.testLoadingMarkAndBoxPurityVariantsAndBounds` |
| #038 | `LiveFoldersE2ETests.testDoctypeTricksHostileFeedsAndHugeAtomParse` |
| #041 | `MediaE2ETests.testMiniPlayerPauseFollowsBackgroundTabAndPictureInPicture` |
| #048 | `ContentBlockingE2ETests.testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist` |
| #049 | `ContentBlockingE2ETests.testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist`, `ExtensionsE2ETests.testZipAndCRXExtensionsInjectShowPopupsIsolateProfilesAndSurviveRelaunch` |
| #051 | `ContentBlockingE2ETests.testStarterListCustomRulesAndPerSpaceBlocking` |
| #055 | `ContentBlockingE2ETests.testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist` |
| #056 | `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure` |
| #059 | `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure` |
| #060 | `BrowserShellE2ETests.testCrashErrorsDialogsAndFormResubmit` |
| #066 | `LiveFoldersE2ETests.testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting` |
| #072 | `OnboardingE2ETests.testTourScenesReduceMotionAndKeyboardOnly` |
| #094 | `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures`, `RealSitesE2ETests.testFindZoomAndReaderOnALongArticle` |
| #095 | `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures` |
| #096 | `ShortcutsE2ETests.testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys` |
| #097 | `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures` |
| #098 | `AuditsE2ETests.testSpaceFolderSplitMenusAndDeleteResetButtons` |
| #105 | `OnboardingE2ETests.testImportersDetectChromeAndFirefox` |
| #106 | `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures` |
| #108 | `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints` |
| #109 | `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints` |
| #110 | `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints` |
| #111 | `HistoryE2ETests.testVisitsAreGroupedSearchedAndHostileTitlesNeverBreakTheCard` |
| #113 | `HistoryE2ETests.testCommandYMenuItemsCommandBarAndFastTyping`, `HistoryE2ETests.testVisitsAreGroupedSearchedAndHostileTitlesNeverBreakTheCard` |
| #114 | `HistoryE2ETests.testOpeningAndDeletingRowsStayConsistentUnderRapidInput` |
| #117 | `HistoryE2ETests.testForgetThisSiteSiteHeuristicAndIPv6Loopback` |
| #119 | `PrintSaveE2ETests.testExportAsPDFLongEndlessChangingAndZoomedPages` |
| #120 | `PrintSaveE2ETests.testPrintAndFramesPrintCSSAndNonASCIIText` |
| #121 | `PrintSaveE2ETests.testExportAsPDFLongEndlessChangingAndZoomedPages` |
| #123 | `SpaceColorE2ETests.testHexEyedropperCrossfadeTwoWindowsPersistenceAndStartPage` |
| #126 | `PasswordsE2ETests.testSaveBannerFlowsOffersUpdatesNeverAndNotNow` |
| #130 | `ShortcutsE2ETests.testMenuBarItemsRunAndEveryLiveBindingMatchesAndIsMirrored` |
| #131 | `CrossFeatureE2ETests.testATCHibernationAndCommandBarAcrossSpaces`, `ScenariosE2ETests.testLectureVideoAndZipExtensionAcrossProfiles`, `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases` |
| #132 | `PasswordsE2ETests.testNothingFillsWithoutAChoiceAndBannerSwapsAreIgnored` |
| #134 | `PasswordsE2ETests.testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled` |
| #136 | `PasswordsE2ETests.testSaveBannerFlowsOffersUpdatesNeverAndNotNow` |
| #138 | `TranslationE2ETests.testDynamicContentAndPagesThatRewriteTheirText` |
| #139 | `TranslationE2ETests.testCommandBarAndMenuToggleAndPrefixMatching` |
| #140 | `TranslationE2ETests.testNavigationReloadCloseSwitchAndHibernateEndOrKeepTheTranslation` |
| #141 | `TranslationE2ETests.testCommandBarAndMenuToggleAndPrefixMatching` |
| #142 | `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases` |
| #143 | `ShortcutsE2ETests.testMenuBarItemsRunAndEveryLiveBindingMatchesAndIsMirrored`, `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases` |
| #144 | `TranslationE2ETests.testCardInLightDarkAndANarrowWindow`, `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases` |
| #145 | `TranslationE2ETests.testTranslateInPlaceRestoresExactlyIncludingFormsAndSelection` |
| #146 | `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases` |
| #147 | `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases` |
| #148 | `TranslationE2ETests.testFailuresAndMisbehavingTranslatorsRestoreTheOriginal` |
| #149 | `TranslationE2ETests.testLargeHugeDeepAndGiantPages` |
| #150 | `TranslationE2ETests.testCommandBarAndMenuToggleAndPrefixMatching` |
| #151 | `TranslationE2ETests.testDetectionButtonVisibilityAndEdgeCases` |
| #157 | `NotificationsE2ETests.testClearBrowsingDataForgetThisSiteAndProfileDeleteClearAnswers` |
| #158 | `NotificationsE2ETests.testAllowShowsReplacesClosesAndEventsStayWithTheirOrigin` |
| #159 | `PasswordsE2ETests.testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled`, `TranslationE2ETests.testDynamicContentAndPagesThatRewriteTheirText` |
| #160 | `NotificationsE2ETests.testGesturesAndFloodsMakeOnePromptPerTab` |
| #165 | `BrowserShellE2ETests.testChromeCommandBarAndNavigationControls` |
| #166 | `AddressAutofillE2ETests.testAddressesCardAndBannerLayoutInLightAndDark`, `AddressAutofillE2ETests.testIncognitoRefusesProfilesAreSeparateAndRedactionHolds`, `MediaE2ETests.testFaviconsAreCachedHostileOnesRefusedAndRemovedWithTheirProfile`, `NotificationsE2ETests.testDontAllowIsRememberedAndThePromptIgnoresEarlyPresses`, `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation` |
| #168 | `AddressAutofillE2ETests.testIncognitoRefusesProfilesAreSeparateAndRedactionHolds` |
| #170 | `AddressAutofillE2ETests.testNothingReachesThePageBeforeARealChoice`, `NotificationsE2ETests.testAllowShowsReplacesClosesAndEventsStayWithTheirOrigin`, `PasswordsE2ETests.testSaveBannerFlowsOffersUpdatesNeverAndNotNow` |
| #172 | `AddressAutofillE2ETests.testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled` |
| #174 | `AddressAutofillE2ETests.testChoicesRacingNavigationsNeverFillAnotherDocument` |
| #176 | `AddressAutofillE2ETests.testNothingReachesThePageBeforeARealChoice` |
| #179 | `AppIdentityE2ETests.testDevBuildIdentityStorageNamesAndLedgerRules` |
| #180 | `AppIdentityE2ETests.testDevBuildIdentityStorageNamesAndLedgerRules` |
| #184 | `DesignSystemE2ETests.testIconLogoPaperColoursBezelAndMarkGeometry` |
| #186 | `PasswordsE2ETests.testNothingFillsWithoutAChoiceAndBannerSwapsAreIgnored` |
| #190 | `SpaceSwipeE2ETests.testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook` |
| #191 | `SpaceSwipeE2ETests.testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook` |
| #197 | `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation` |
| #203 | `SpaceSwipeE2ETests.testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook` |
| #220 | `ShortcutsE2ETests.testCopyURLFromFieldsPeekMenuIncognitoOddPagesSplitsAndRapidPresses` |
| #229 | `ShortcutsE2ETests.testMenuBarItemsRunAndEveryLiveBindingMatchesAndIsMirrored`, `ShortcutsE2ETests.testReservedKeysAreRefusedAndTamperedStoredShortcutsLoadSafely` |
| #230 | `ShortcutsE2ETests.testReservedKeysAreRefusedAndTamperedStoredShortcutsLoadSafely` |
| #231 | `ShortcutsE2ETests.testReservedKeysAreRefusedAndTamperedStoredShortcutsLoadSafely`, `ShortcutsE2ETests.testSiteSearchEditorChipEncodingAndTamperedLists` |
| #232 | `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases` |
| #234 | `ShortcutsE2ETests.testRebindConflictSwapRefusalsUnbindPersistAndReset` |
| #235 | `ShortcutsE2ETests.testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys` |
| #236 | `ShortcutsE2ETests.testCopyURLFromFieldsPeekMenuIncognitoOddPagesSplitsAndRapidPresses` |
| #238 | `ShortcutsE2ETests.testSiteSearchEditorChipEncodingAndTamperedLists` |
| #239 | `ShortcutsE2ETests.testReservedKeysAreRefusedAndTamperedStoredShortcutsLoadSafely` |
| #240 | `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases` |
| #241 | `MediaE2ETests.testMiniPlayerPauseFollowsBackgroundTabAndPictureInPicture`, `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases` |
| #252 | `BrowserShellE2ETests.testUserAgentCompactedScriptsAndPopups` |
| #260 | `PerformanceE2ETests.testTabSwitchLatencyAndLinkWindowsDontLoadTheOldSelection` |
| #261 | `SpaceSwitchE2ETests.testLivePreviewInterruptionsNoClicksAndHiddenPageCost` |
| #306 | `AddressAutofillE2ETests.testNothingReachesThePageBeforeARealChoice` |
| #308 | `WindowsE2ETests.testDragsBetweenWindowsEdgeCasesAndTheCrossProfileBanner` |
| #309 | `SpaceColorE2ETests.testSwitchesPaintEveryLayerWithTheCurrentSpaceLook` |
| #310 | `SplitViewE2ETests.testHostileStoredSplitRowsAndMigrations`, `SplitViewE2ETests.testLayoutSwitchingUnderLoadAndTinyWindowExtremes` |
| #311 | `SplitViewE2ETests.testHostileStoredSplitRowsAndMigrations` |
| #312 | `PeekLittleArcE2ETests.testLittleArcAcrossProfilesOddPagesAndIncognito` |
| #313 | `WindowsE2ETests.testDragsBetweenWindowsEdgeCasesAndTheCrossProfileBanner` |
| #314 | `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints` |
| #315 | `SpaceColorE2ETests.testPickerPadPresetsEscapeAndTints` |
| #316 | `WindowsE2ETests.testDragsBetweenWindowsEdgeCasesAndTheCrossProfileBanner` |
| #337 | `AddressAutofillE2ETests.testAV12StoreMigratesAndValueRulesHold` |
| #344 | `AirTrafficControlE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOnAndIgnoreOddLinks`, `ExtensionsE2ETests.testSignedCRXAndWebStoreInstallsAndMalformedHeaders`, `ExtensionsE2ETests.testSiteAccessPromptsAskRememberQueueAndStayPerExtension` |
| #346 | `ExtensionsE2ETests.testSignedCRXAndWebStoreInstallsAndMalformedHeaders` |
| #347 | `ExtensionsE2ETests.testTabAndWindowEventsToolbarBadgesAndEventStorms` |
| #348 | `BrowserShellE2ETests.testDamagedNewerAndReadOnlyStores` |
| #349 | `EaselsE2ETests.testHostileDamagedAndLegacyEaselDocuments` |
| #350 | `ExtensionsE2ETests.testSiteAccessPromptsAskRememberQueueAndStayPerExtension` |
| #360 | `AirTrafficControlE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOnAndIgnoreOddLinks` |
| #361 | `PeekLittleArcE2ETests.testLittleArcAcrossProfilesOddPagesAndIncognito` |
| #399 | `SplitViewE2ETests.testLayoutSwitchingUnderLoadAndTinyWindowExtremes` |
| #422 | `OutlineCornersE2ETests.testSpaceSwitchMidTransitionRepaintsTheRingAndContentsCenterAlwaysFits`, `SpaceColorE2ETests.testBezelRingRapidSwitchesAndCollapsedOrRightSidebar`, `SpaceColorE2ETests.testSwitchesPaintEveryLayerWithTheCurrentSpaceLook` |
| #430 | `PageRobustnessE2ETests.testRealSiteRegressionsOnFixtures` |
| #432 | `MediaE2ETests.testMiniPlayerPauseFollowsBackgroundTabAndPictureInPicture`, `RealSitesE2ETests.testPublicVideoReachesNowPlayingAndTheMiniPlayer` |
| #440 | `EaselsE2ETests.testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse` |
| #459 | `BrowserShellE2ETests.testLaunchFixtureServerAndStorageFoundations`, `EaselsE2ETests.testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse`, `OutlineCornersE2ETests.testToggleKeepsEveryCornerAndOneOutlineCollapsingExpandingAndOnTheRight`, `SidebarCollapseE2ETests.testPageFollowsTheCardThroughRealAnimationsAndWindowResizes`, `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation` |
| #466 | `SidebarCollapseE2ETests.testCostOfOneAnimationStepAndLatencyOfThePicture`, `SidebarCollapseE2ETests.testWindowResizedClosedOrMiniaturizedMidChangeLeavesNothingBehind` |
| #467 | `SidebarCollapseE2ETests.testCostOfOneAnimationStepAndLatencyOfThePicture` |
| #470 | `SpaceSwipeE2ETests.testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook` |
| #490 | `SettingsTabsE2ETests.testTabsExistOnceAreRememberedAndGarbageOpensGeneral` |
| #496 | `PrintSaveE2ETests.testIncognitoSplitPeekAndLittleArcTargets`, `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases` |
| #498 | `SettingsTabsE2ETests.testTheRealSettingsWindowSurvivesRapidSwitchingClosingAndResizing` |
| #499 | `SettingsTabsE2ETests.testEveryTabFitsAndIsAccessibleAndWorksOverACard` |
| #503 | `SidebarCollapseE2ETests.testBackdropColourIsPutBackWhateverRacesAndPageColours` |
| #505 | `SidebarCollapseE2ETests.testBackdropGoesBackAfterTabSwitchCloseCrashWindowCloseAndSplitChanges` |
| #506 | `SidebarCollapseE2ETests.testPerTickMainThreadCostOnAHeavyPageWithTheRealClock` |
| #509 | `MotionE2ETests.testTokenLengthsSitesAndCurveMath` |
| #510 | `MotionE2ETests.testKeysAndClicksLandASpaceSlideFirst`, `MotionE2ETests.testOverlappingShortTransitionsLeaveNothingRunning`, `MotionE2ETests.testSettleRunningBlendsReduceMotionAndColourFade`, `MotionE2ETests.testSlidesSettleInOrderAndFingersHoldTheSwipe`, `MotionE2ETests.testTokenLengthsSitesAndCurveMath`, `SpaceSwipeE2ETests.testInvertedDirectionEdgesWrapAndBackToBackSwipes` |
| #513 | `MotionE2ETests.testSettleRunningBlendsReduceMotionAndColourFade` |
| #517 | `MotionE2ETests.testInstantByDefaultCommandBarPeekAndFindBarBlend` |
| #518 | `PeekLittleArcE2ETests.testLittleArcAcrossProfilesOddPagesAndIncognito` |
| #522 | `ImportersE2ETests.testUnreadableFoldersAndFilesNameTheRightBrowserAndTheFullDiskAccessCardAppears` |
| #523 | `RealBrowserImportE2ETests.testRealBrowsersImportFromReadOnlyCopies` |
| #524 | `ImportersE2ETests.testUnreadableFoldersAndFilesNameTheRightBrowserAndTheFullDiskAccessCardAppears` |
| #525 | `ImportersE2ETests.testSessionShapesDuplicatesNonWebAddressesAndMissingWorkspaces` |
| #526 | `ImportersE2ETests.testProfilesIniSymlinksDevicesAndLockedDatabasesAreHandled` |
| #527 | `ImportersE2ETests.testProfilesIniSymlinksDevicesAndLockedDatabasesAreHandled` |
| #535 | `EaselCanvasE2ETests.testExtentScrollAndZoomPersistOldDocumentsOpenAndUndoStaysConsistent`, `EaselCanvasE2ETests.testInkAndPicturesStaySharpAndInCanvasCoordinatesAtEveryZoom`, `EaselCanvasE2ETests.testPinchZoomIsCenteredAndEditingWorksAtTheZoomExtremes`, `EaselCanvasE2ETests.testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators`, `EaselCanvasE2ETests.testTheViewLooksRightInLightAndDarkAndSurvivesCollapsesResizesAndTwoWindows`, `EaselCanvasE2ETests.testZoomKeysAnimateLandOnTheRightStepAndFollowCustomBindings` |
| #536 | `EaselCanvasE2ETests.testFiveThousandItemsAndLazyCardViewsCostWhatChanges`, `EaselCanvasE2ETests.testHugeEaselsStayBoundedAndUndoTouchesOnlyOneCard` |
| #538 | `EaselCanvasE2ETests.testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators` |
| #542 | `EaselsE2ETests.testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse` |
| #544 | `EaselCanvasE2ETests.testDragsStayStableUnderRepeatsTabSwitchesReleasesOutsideAndEscape` |
| #545 | `EaselCanvasE2ETests.testPinchZoomIsCenteredAndEditingWorksAtTheZoomExtremes` |
| #546 | `EaselCanvasE2ETests.testZoomKeysAnimateLandOnTheRightStepAndFollowCustomBindings` |
| #547 | `EaselCanvasE2ETests.testHostileOldAndEmptyDocumentsNeverBreakTheCanvas` |
| #549 | `EaselsE2ETests.testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure` |
| #550 | `NotesE2ETests.testFormattingListsChecklistsAndLinks` |
| #551 | `NotesE2ETests.testADamagedNoteAndABigNote`, `NotesE2ETests.testUpgradeFromTheSchemaBeforeNotesKeepsEverything` |
| #552 | `NotesE2ETests.testADamagedNoteAndABigNote` |
| #557 | `NotesE2ETests.testNarrowWindowReduceMotionAndAnimatedSelection` |
| #558 | `NotesE2ETests.testTitlesAndBidiTextAreClean` |
| #560 | `AddressAutofillE2ETests.testNothingReachesThePageBeforeARealChoice`, `NotificationsE2ETests.testAllowShowsReplacesClosesAndEventsStayWithTheirOrigin` |
| #565 | `LiveFoldersE2ETests.testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting` |
| #570 | `LiveFoldersE2ETests.testRowsTakenOutOrDroppedBackNeverMultiply` |
| #571 | `LiveFoldersE2ETests.testDeletingOrRelaunchingMidFetchLeavesNothingBehind` |
| #572 | `LiveFoldersE2ETests.testDeletingOrRelaunchingMidFetchLeavesNothingBehind` |
| #573 | `LiveFoldersE2ETests.testDoctypeTricksHostileFeedsAndHugeAtomParse` |
| #574 | `LiveFoldersE2ETests.testTwoWindowsIncognitoRoutesIdsAndTheRebuiltSidebarMigration` |
| #580 | `CaptureE2ETests.testRegionCaptureByShortcutAndCommandBarHasTheRealPixelsAndEveryWayOutCancels` |
| #581 | `CaptureE2ETests.testWholePageCaptureOfTallZoomedAndOddLayoutsIsCutAtTheCap` |
| #584 | `CaptureE2ETests.testPickerLookInLightAndDarkDegenerateDragsReduceMotionAndSplitDividers` |
| #585 | `CaptureE2ETests.testEveryWayOutOfThePickerLeavesNoOverlayAndASelectionOrPeekChangeCancels` |
| #586 | `CaptureE2ETests.testAddToEaselNewAndExistingDeletedArchivedOrInAnotherWindow` |
| #587 | `CaptureE2ETests.testOddPagesCrashesAndNavigationsMidCaptureAreRefusedNotHungAndLeaveNothingBehind` |
| #588 | `CaptureE2ETests.testIncognitoKeepsNothingAndADeletedProfileLeavesNoFilesBehind`, `CaptureE2ETests.testTheCaptureStoreKeepsFilesAndSidecarsHoldsItsCapsAndNeverKeepsCredentials` |
| #595 | `LibraryE2ETests.testAThousandItemsOpenFastBuildOnlyVisibleRowsAndRapidTypingKeepsTheFinalAnswer` |
| #597 | `LibraryE2ETests.testArchivedAndRestoredItemsKeepTheirRowsHonest`, `LibraryE2ETests.testTheCardFollowsCreatesRenamesAndDeletesAndTheMarkStaysOnItsItem` |
| #610 | `PrintSaveE2ETests.testUnsavablePagesUnwritableDestinationsAndHostileTitles` |
| #611 | `EaselsE2ETests.testClosingAnEaselArchivesOrFreesItAndRestoreKeepsTheDrawing`, `EaselsE2ETests.testEaselsLiveInTodayPinLikeTabsAndTheSettingsSwitchHidesTheButton` |
| #612 | `PrintSaveE2ETests.testIncognitoSplitPeekAndLittleArcTargets` |
| #620 | `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum` |
| #622 | `SpaceSwipeE2ETests.testRapidReversedMomentumLostAndCancelledGestures` |
| #623 | `SpaceSwipeE2ETests.testModelCommitRules` |
| #625 | `SpaceSwipeE2ETests.testModelStartsClaimsAndMomentum` |
| #626 | `SpaceSwipeE2ETests.testSwipesStartOverEverySidebarSubviewAndAScrolledList` |
| #627 | `SpaceSwipeE2ETests.testFloatingSidebarSettlingSlideAndClaimCostWithPinnedTabs`, `SpaceSwipeE2ETests.testSwipesStartOverEverySidebarSubviewAndAScrolledList` |
| #629 | `SpaceSwipeE2ETests.testFloatingSidebarSettlingSlideAndClaimCostWithPinnedTabs` |
| #630 | `SpaceSwipeE2ETests.testFloatingSidebarSettlingSlideAndClaimCostWithPinnedTabs` |
| #632 | `SpaceSwitchE2ETests.testClaimCostMetrics` |
| #634 | `SpaceSwitchE2ETests.testStockIsNeverStale` |
| #641 | `SidebarCollapseE2ETests.testCostOfOneAnimationStepAndLatencyOfThePicture` |
| #643 | `OutlineCornersE2ETests.testAnchoredPenCornersAreTheSameAtEverySizeForTheCardFloatingSidebarAndRows` |
| #645 | `ProfilesE2ETests.testPlusMenuAndNewProfileCard` |
| #647 | `ProfilesE2ETests.testFaviconsDownloadsAndLibraryAreSeparate` |
| #648 | `ProfilesE2ETests.testArchiveReopenBoostsExtensionsAndImportsFollowTheirProfile` |
| #649 | `ScenariosE2ETests.testResearchDayAndOAuthPeekTriage` |
| #655 | `ProfilesE2ETests.testNamesPlusCardAndNamingCardLimits` |
| #656 | `ProfilesE2ETests.testNamesPlusCardAndNamingCardLimits` |
| #657 | `ProfilesE2ETests.testMovingTabsSpacesAndSplitPanesBetweenProfiles` |
| #658 | `ProfilesE2ETests.testMovingTabsSpacesAndSplitPanesBetweenProfiles` |
| #667 | `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides` |
| #668 | `SpaceSwitchE2ETests.testLivePreviewInterruptionsNoClicksAndHiddenPageCost` |
| #669 | `SpaceSwitchE2ETests.testWarmNeighboursSweepMemoryPressureAndSetChanges` |
| #671 | `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides` |
| #672 | `SpaceSwitchE2ETests.testLivePreviewInterruptionsNoClicksAndHiddenPageCost` |
| #673 | `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides` |
| #689 | `SpaceSwitchE2ETests.testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides` |
| #690 | `SpaceSwitchE2ETests.testPushGeometry` |
| #692 | `SpaceSwitchE2ETests.testStockIsNeverStale` |
| #695 | `SpaceSwitchE2ETests.testLongPullsHugePullsReversalsAndMomentumAfterRelease` |
| #696 | `SpaceSwitchE2ETests.testBlankFacesNeverWhiteInLightAndDark` |
| #697 | `SpaceSwitchE2ETests.testBlankFacesNeverWhiteInLightAndDark` |
| #698 | `SpaceSwitchE2ETests.testBlankFacesNeverWhiteInLightAndDark` |
| #722 | `EaselsE2ETests.testClosingAnEaselArchivesOrFreesItAndRestoreKeepsTheDrawing`, `EaselsE2ETests.testEaselsLiveInTodayPinLikeTabsAndTheSettingsSwitchHidesTheButton` |
| #728 | `TidyTabsE2ETests.testTitleChangeWindowCloseAndSpaceDeleteMidRun`, `TidyTabsE2ETests.testUndoButtonEditUndoAndNoticeTimeout` |
| #730 | `RealPageAIE2ETests.testSummaryHasTheRightShape` |
| #746 | `LinksAIE2ETests.testLoopbackSwitchPrivateAddressesAndActionLinks` |
| #756 | `RealLinksAIE2ETests.testRealPreviewOfAnInventedPageHasTheRightShape` |

